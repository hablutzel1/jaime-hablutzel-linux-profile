# Functions run as commands through bin/jhlp-run. Keep them compatible with bash 3.2 (macOS /bin/bash).

__jh_debug() {
    if [[ "${JHLP_DEBUG:-0}" == "1" ]]; then
        # TODO check if possible not to mess with STDERR but use an additional descriptor dedicated for this purpose. Just to avoid conflicts with other possible legit uses of STDERR
        echo "$1" >&2
    fi
}

__jh_temp_files=()
__jh_ossl_default_opts="-noout -text"

__jh_cleanup() {
    local temp_file
    __jh_debug "Cleaning up temporary files..."
    for temp_file in "${__jh_temp_files[@]}"; do
        __jh_debug "Cleaning up temporary file: $temp_file"
        [[ -n "$temp_file" && -f "$temp_file" ]] && rm -f "$temp_file"
    done
    __jh_temp_files=()
}

__jh_process_args() {
    local arg
    local -a opts=()
    local -a args=()

    for arg in "$@"; do
        if [[ "$arg" == --* ]]; then
            opts+=("$arg")
        else
            args+=("$arg")
        fi
    done

    __jh_process_args_result_opts=("${opts[@]}")
    __jh_process_args_result_args=("${args[@]}")
}

__jh_process_args_get_option() {
    local opt_name="$1"
    local opt_value
    opt_value="${2:-}"
    local item    
    for item in "${__jh_process_args_result_opts[@]}"; do
        if [[ "$item" == "$opt_name="* ]]; then
            # Option with value (e.g., --option=value)
            opt_value="${item#$opt_name=}"
            break
        elif [[ "$item" == "$opt_name" ]]; then
            opt_value="true"
            break
        fi
    done
    echo "$opt_value"
}

__jh_crt_sh_pem_url_from_fingerprint() {
    local html_fragment
    local query
    __jh_debug "About to download from https://crt.sh/?q=$1"
    html_fragment=$(curl -sf "https://crt.sh/?q=$1" | grep "Download Certificate: <A href=\"") || return 1
    __jh_debug "HTML fragment with PEM link: $html_fragment"
    query=$(echo "$html_fragment" | sed -n 's/.*href="\([^"]*\)".*/\1/p')
    __jh_debug "SHA-256 $1 -> https://crt.sh/$query"
    echo "https://crt.sh/$query"
}

# Creates a temporary file, adds it to __jh_temp_files so that __jh_cleanup
# removes it, and writes its path to __jh_create_temp_file_result. The path goes
# to a variable rather than to the standard output because a caller that read it
# with a command substitution would run this function in a subshell, where
# __jh_temp_files is a copy that is discarded when the subshell ends, so the file
# would never be removed.
__jh_create_temp_file() {
    local temp_file
    temp_file=$(mktemp)
    __jh_temp_files+=("$temp_file")
    __jh_create_temp_file_result="$temp_file"
}

__jh_download_to_temp() {
    local url=$1
    local temp_file
    __jh_create_temp_file
    temp_file="$__jh_create_temp_file_result"
    __jh_debug "About to download from $url to $temp_file"
    wget --quiet --content-disposition -O "$temp_file" "$url"
    __jh_download_to_temp_result="$temp_file"
}

__jh_source_to_file() {
    local arg=$1
    __jh_source_to_file_result=""
    __jh_source_to_file_name="$arg"
    if [[ "$arg" == "<STDIN>" ]]; then
        local temp_file_from_stdin
        __jh_create_temp_file
        temp_file_from_stdin="$__jh_create_temp_file_result"
        cat > "$temp_file_from_stdin"
        __jh_source_to_file_result="$temp_file_from_stdin"
        __jh_source_to_file_name="STDIN"
    elif [[ "$arg" =~ ^[0-9A-Fa-f]{64}$ ]] || [[ "$arg" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        local url
        if ! url=$(__jh_crt_sh_pem_url_from_fingerprint "$arg"); then
            echo "Warning: Could not find certificate for fingerprint in crt.sh: $arg" >&2
            echo
            return 1
        fi
        # TODO if crt.sh is not available or the fingerprint is not found there, try to use an alternative site like Censys, Cert Spotter, or others. It's been observed that https://www.certkit.io/tools/ct-logs/certificate?sha256=1b49cf742e964deb1896532945f187cb89c07e0cfc9f4820dd3fb46ab9d32110 works, but it returns a different certificate in some cases, e.g. https://www.certkit.io/tools/ct-logs/certificate?sha256=b4d237c74d2e852e75bd74bbfe8e143ebbcb2130419a8282c089dfb2ab8a518c
        __jh_download_to_temp "$url"
        __jh_source_to_file_result="$__jh_download_to_temp_result"
        local hash_type="SHA-256"
        [[ ${#arg} -eq 40 ]] && hash_type="SHA-1"
        __jh_source_to_file_name="$hash_type (https://crt.sh/?q=$arg)"
    elif [[ "$arg" =~ ^https?:// ]]; then
        __jh_download_to_temp "$arg"
        # TODO for https:// URLs, if they don't download a crypto object, evaluate to get the certificates from the SSL connection
        __jh_source_to_file_result="$__jh_download_to_temp_result"
    elif [[ -f "$arg" ]]; then
        __jh_source_to_file_result="$arg"
    else
        # Store the raw argument in a temp file; __jh_process_crypto will
        # attempt Base64 decoding if type detection returns "unknown".
        local temp_file_from_raw
        __jh_create_temp_file
        temp_file_from_raw="$__jh_create_temp_file_result"
        echo "$arg" > "$temp_file_from_raw"
        __jh_source_to_file_result="$temp_file_from_raw"
        __jh_source_to_file_name="argument"
    fi
}

__jh_get_type_from_file() {
    # TODO identify 'ocspreq', etc. Default to 'asn1' or to 'unknown'.
    local num_certs
    # FIXME if more than one certificate is found, it is marked as 'certchain' and any keys are ignored...
    num_certs=$(grep -c -- "-----BEGIN CERTIFICATE-----" "$1")
    if [ "$num_certs" -gt 1 ]; then
        echo "certchain"
    elif openssl x509 -in "$1" -noout >/dev/null 2>&1 || openssl x509 -in "$1" -inform DER -noout >/dev/null 2>&1; then
        echo "cert"
    elif openssl req -in "$1" -noout >/dev/null 2>&1 || openssl req -in "$1" -inform DER -noout >/dev/null 2>&1; then
        echo "csr"
    elif openssl crl -in "$1" -noout >/dev/null 2>&1 || openssl crl -in "$1" -inform DER -noout >/dev/null 2>&1; then
        echo "crl"
    else
        echo "unknown"
    fi
}

__jh_get_encoding_from_file() {
    # TODO check if OpenSSL could be used to guarantee valid PEM encoding. I mean, this could be just a text file with some PEM-like headers...
    if grep -q -- "-----BEGIN.*-----" "$1"; then
        echo "PEM"
    else
        if openssl asn1parse -inform DER -in "$1" >/dev/null 2>&1; then
            # TODO check if DER is guaranteed here. Or could it be BER or other?
            echo "binary ASN.1"
        else
            echo "other"
        fi
    fi
}

# Writes each PEM certificate found in $1 as a separate file $2/cert-NNN.pem.
__jh_split_pem_chain() {
    awk -v outdir="$2" '
        /-----BEGIN CERTIFICATE-----/ { n++; out = sprintf("%s/cert-%03d.pem", outdir, n); inside = 1 }
        inside { print > out }
        /-----END CERTIFICATE-----/ { if (inside) { close(out); inside = 0 } }
    ' "$1"
}

# Writes the certificates in the file $1 to the file $2 as PEM. The input may
# already be PEM, or it may be binary DER, or the Base64 of a DER certificate
# with or without line breaks. Returns 1 when it is none of those.
__jh_certs_to_pem() {
    case "$(__jh_get_encoding_from_file "$1")" in
    PEM)
        cat "$1" >"$2"
        ;;
    "binary ASN.1")
        openssl x509 -in "$1" -inform DER -outform PEM -out "$2" 2>/dev/null
        ;;
    *)
        # The whitespace is removed because base64(1) rejects a blob that was
        # pasted with indentation.
        tr -d '[:space:]' <"$1" | base64 -d 2>/dev/null |
            openssl x509 -inform DER -outform PEM -out "$2" 2>/dev/null
        ;;
    esac
}

__jh_get_identity_from_cert() {
    # TODO if there is no CN, get the identity from the first SAN.
    # When called with no arg, stdin is DER (from base64 -d); with a file arg the file is PEM.
    local -a inform_opt=()
    [ -z "${1:-}" ] && inform_opt=(-inform DER)
    openssl x509 ${1:+-in "$1"} "${inform_opt[@]}" -noout -subject -nameopt RFC2253 | sed -n 's/^subject=.*CN=\([^,]*\).*/\1/p'
}

__jh_get_identity_from_csr() {
    openssl req -in "$1" -noout -subject -nameopt RFC2253 | sed -n 's/^subject=.*CN=\([^,]*\).*/\1/p'
}

__jh_cert_to_pem_for_saving() {
    openssl x509 "$@" -issuer -subject
}

__jh_get_friendly_filename_base() {
    local identity=$1
    echo "$identity" | sed 's/[^[:alnum:]]/_/g'
}

__jh_unique_filename() {
    local base=$1
    local ext=$2
    local filename="${base}.${ext}"
    local counter=1
    while [[ -f "$filename" ]]; do
        filename="${base}_${counter}.${ext}"
        counter=$((counter + 1))
    done
    echo "$filename"
}

__jh_process_certificates_in_pem_file() {
    local action=$1
    local pem_file=$2
    shift 2
    local -a ossl_opts=("$@")
    local IFS
    local identities
    local count
    local b64
    identities=()
    while IFS=$'\t' read -r count b64; do
        if [ "$action" = "identities" ]; then
            identities+=("$(echo "$b64" | base64 -d | __jh_get_identity_from_cert)")
        elif [ "$action" = "print" ]; then
            echo "  - $count: $(echo "$b64" | base64 -d | __jh_get_identity_from_cert)"
            echo "$b64" | base64 -d | openssl x509 -inform DER "${ossl_opts[@]}" | sed 's/^/    /'
        elif [ "$action" = "save" ]; then
            local friendly_filename_base
            # TODO try to remove the redundancy with __jh_process_crypto
            friendly_filename_base="$(__jh_get_friendly_filename_base "$(echo "$b64" | base64 -d | __jh_get_identity_from_cert)")"
            local filename
            filename=$(__jh_unique_filename "${count}_${friendly_filename_base}" "crt")
            echo "$b64" | base64 -d | __jh_cert_to_pem_for_saving -inform DER > "$filename"
            echo "  - Saved to ${filename}"
        fi
    done < <(awk '
  /-----BEGIN CERTIFICATE-----/ { in_cert=1; cert=""; next }
  /-----END CERTIFICATE-----/ {
    in_cert=0
    count++
    printf "%d\t%s\n", count, cert
    next
  }
  in_cert {
    gsub(/[[:space:]]/, "", $0)   # remove whitespace/newlines
    cert = cert $0
  }
' "$pem_file")
    if [ "$action" = "identities" ]; then
        local result
        local i
        for i in "${!identities[@]}"; do
            result="$result${identities[i]}, "
        done
        echo "${result%, }"    
    fi
}

# Writes to __jh_build_pem_following_aia_issuers_result the path of a temporary
# PEM file holding the certificate in $1 followed by every issuer reached through
# the CA Issuers URI of its Authority Information Access extension. The path goes
# to a variable for the reason given above __jh_create_temp_file: this function
# creates temporary files, so it must not run in a subshell.
__jh_build_pem_following_aia_issuers() {
    local initial_file=$1
    local temp_pem_chain
    __jh_create_temp_file
    temp_pem_chain="$__jh_create_temp_file_result"
    local cur_file="$initial_file"
    local cur_aia_ext
    local cur_aia_url
    while true; do
        openssl x509 -in "$cur_file" >>"$temp_pem_chain"
        cur_aia_ext=$(openssl x509 -in "$cur_file" -noout -ext authorityInfoAccess 2>&1)
        if [ "$cur_aia_ext" = "No extensions in certificate" ]; then
            break
        fi
        cur_aia_url=$(echo "$cur_aia_ext" | sed -n 's/^[[:space:]]*CA Issuers - URI://p')
        __jh_download_to_temp "$cur_aia_url"
        cur_file="$__jh_download_to_temp_result"
    done
    __jh_build_pem_following_aia_issuers_result="$temp_pem_chain"
}

__jh_get_objects_in_file() {
    local arg=$1
    local detected_type
    detected_type=$(__jh_get_type_from_file "$arg")
    if [ "$detected_type" = "certchain" ]; then
        __jh_process_certificates_in_pem_file identities "$arg"
    elif [ "$detected_type" = "cert" ]; then
        __jh_get_identity_from_cert "$arg"
    elif [ "$detected_type" = "csr" ]; then
        __jh_get_identity_from_csr "$arg"
    elif [ "$detected_type" = "crl" ]; then
        openssl crl -in "$arg" -noout -issuer -nameopt RFC2253 | sed -n 's/^issuer=.*CN=\([^,]*\).*/\1/p'
    else
        echo "unknown"
    fi
}

__jh_process_crypto_help() {
    cat << 'EOF'
Usage: <command> <action> [options] [sources...]

COMMANDS:
    jh_print_crypto    Display crypto information
    jh_crypto_to_file  Save crypto objects to files

OPTIONS:
    --help                      Show this help message
    --ossl-opts=<options>       OpenSSL options (default: "-noout -text")
    --override-type=<type>      Force processing as specific type (cert, certchain, csr, crl)
    --follow-aia-issuers        Follow AIA issuers to build certificate chains

SOURCES:
    File paths to crypto files (certificates, CSRs, CRLs, etc.)
    SHA-256 or SHA-1 hashes (64 or 40 hex chars) - downloads from crt.sh
    URLs - downloads from web
    Base64 strings - decoded and auto-detected (e.g. DER-encoded objects without PEM headers)
    STDIN - reads from standard input if available

SUPPORTED TYPES:
    cert        Single X.509 certificate
    certchain   Certificate chain (multiple certificates)
    csr         Certificate Signing Request (PKCS #10)
    crl         Certificate Revocation List

EXAMPLES:
    jh_print_crypto certificate.pem
    jh_crypto_to_file --ossl-opts="-fingerprint -sha256" cert.pem
    jh_print_crypto --follow-aia-issuers --override-type=cert <sha256>
    jh_print_crypto "MIIBkTCB+wIBADBSMQ..."
    echo "-----BEGIN CERTIFICATE-----..." | jh_print_crypto

EOF
}

# TODO evaluate to support to download certification chains based on CCADB data.
__jh_process_crypto() {
    local action=$1
    shift    
    __jh_process_args "$@"
    local help
    help="$(__jh_process_args_get_option "--help")"
    if [ -n "$help" ]; then
        __jh_process_crypto_help
        return 0
    fi
    
    local -a ossl_opts
    local ossl_opts_str
    ossl_opts_str="$(__jh_process_args_get_option "--ossl-opts" "-noout -text")"
    IFS=$' \t\n' read -ra ossl_opts <<< "$ossl_opts_str"

    local override_type
    override_type="$(__jh_process_args_get_option "--override-type")"

    local sources
    # Add a source from STDIN, only if available
    if [ ! -t 0 ]; then
        # Note "STDIN" is just a label!
        sources=("<STDIN>")
    fi
    # Add sources from positional arguments
    sources+=("${__jh_process_args_result_args[@]}")    

    local source
    for source in "${sources[@]}"; do

        __jh_source_to_file "$source" || continue

        local detected_type
        detected_type=$(__jh_get_type_from_file "$__jh_source_to_file_result")
        # If type is unknown, try Base64-decoding the content
        if [ "$detected_type" = "unknown" ]; then
            local temp_file_from_b64
            __jh_create_temp_file
            temp_file_from_b64="$__jh_create_temp_file_result"
            if base64 -d < "$__jh_source_to_file_result" > "$temp_file_from_b64" 2>/dev/null && [[ -s "$temp_file_from_b64" ]]; then
                local decoded_type
                decoded_type=$(__jh_get_type_from_file "$temp_file_from_b64")
                if [ "$decoded_type" != "unknown" ]; then
                    __jh_source_to_file_result="$temp_file_from_b64"
                    detected_type="$decoded_type"
                    __jh_source_to_file_name="$__jh_source_to_file_name (Base64-decoded)"
                fi
            fi
        fi
        local effective_type
        effective_type="$detected_type"
        local overriden_type_str
        overriden_type_str=""
        if [[ -n "$override_type" ]]; then
            effective_type="$override_type"
            overriden_type_str=" (overriden type: ${override_type})"
        fi

        local encoding
        encoding=$(__jh_get_encoding_from_file "$__jh_source_to_file_result")

        local objects_in_file
        objects_in_file=$(__jh_get_objects_in_file "$__jh_source_to_file_result")        
        
        echo "- Source: $__jh_source_to_file_name, type: $detected_type$overriden_type_str, encoding: $encoding, objects: $objects_in_file"

        local friendly_filename_base
        if [ "$effective_type" = "certchain" ]; then
            if [ "$action" = "print" ]; then
                __jh_process_certificates_in_pem_file print "$__jh_source_to_file_result" "${ossl_opts[@]}"
            elif [ "$action" = "save" ]; then
                __jh_process_certificates_in_pem_file save "$__jh_source_to_file_result"
            fi
        elif [ "$effective_type" = "cert" ]; then
            local follow_aia_issuers
            follow_aia_issuers=$(__jh_process_args_get_option "--follow-aia-issuers")
            if [ "$follow_aia_issuers" = true ]; then
                __jh_build_pem_following_aia_issuers "$__jh_source_to_file_result"
                __jh_process_certificates_in_pem_file "$action" "$__jh_build_pem_following_aia_issuers_result" "${ossl_opts[@]}"
            else
                if [ "$action" = "print" ]; then
                    openssl x509 -in "$__jh_source_to_file_result" "${ossl_opts[@]}" | sed 's/^/  /'
                elif [ "$action" = "save" ]; then
                    friendly_filename_base=$(__jh_get_friendly_filename_base "$objects_in_file")
                    local cert_target_file
                    cert_target_file=$(__jh_unique_filename "$friendly_filename_base" "crt")
                    openssl x509 -in "$__jh_source_to_file_result" | __jh_cert_to_pem_for_saving >"$cert_target_file"
                    echo "  Saved to $cert_target_file"
                fi
            fi
        elif [ "$effective_type" = "csr" ]; then
            if [ "$action" = "print" ]; then
                openssl req -in "$__jh_source_to_file_result" "${ossl_opts[@]}" | sed 's/^/  /'
            elif [ "$action" = "save" ]; then
                friendly_filename_base=$(__jh_get_friendly_filename_base "$objects_in_file")
                local csr_target_file
                csr_target_file=$(__jh_unique_filename "$friendly_filename_base" "csr")
                openssl req -in "$__jh_source_to_file_result" -subject >"$csr_target_file"
                echo "  Saved to $csr_target_file"
            fi
        elif [ "$effective_type" = "crl" ]; then
            if [ "$action" = "print" ]; then
                openssl crl -in "$__jh_source_to_file_result" "${ossl_opts[@]}" | sed 's/^/  /'
            elif [ "$action" = "save" ]; then
                friendly_filename_base=$(__jh_get_friendly_filename_base "$objects_in_file")
                local crl_target_file
                crl_target_file=$(__jh_unique_filename "$friendly_filename_base" "crl")
                openssl crl -in "$__jh_source_to_file_result" -issuer >"$crl_target_file"
                echo "  Saved to $crl_target_file"
            fi
        fi
    done
    __jh_cleanup
}

jh_print_crypto() {
    __jh_process_crypto "print" "$@"
}

jh_crypto_to_file() {
    __jh_process_crypto "save" "$@"
}

# Usage: jh_asn1_text [asn1parse options...] [files...]
# Runs `openssl asn1parse -i` on each file, or on standard input when no file is given. The options
# before the first file are passed to asn1parse. A file that is not PEM is read as DER, unless an
# -inform option is given. With several files, each one's output comes under a "- Source:" header,
# indented, as jh_print_crypto shows it.
jh_asn1_text() {
  local -a opts=() files=()
  local valued has_inform=false f rc=0
  # The options that take a value, read from asn1parse's own help, where a single space separates
  # the option from its value and several spaces separate it from its description.
  valued=" $(openssl asn1parse -help 2>&1 | sed -n 's/^ \(-[A-Za-z0-9-]*\) [^ ].*/\1/p' | tr '\n' ' ') "
  while [ $# -gt 0 ]; do
    case $1 in
      --) shift; break ;;
      -*)
        [ "$1" = -inform ] && has_inform=true
        opts+=("$1")
        case $valued in
          *" $1 "*)
            if [ $# -lt 2 ]; then
              echo "jh_asn1_text: $1 needs a value." >&2
              return 2
            fi
            opts+=("$2")
            shift
            ;;
        esac
        shift
        ;;
      *) break ;;
    esac
  done
  files=("$@")

  if [ ${#files[@]} -eq 0 ]; then
    openssl asn1parse -i "${opts[@]}"
    return
  fi
  for f in "${files[@]}"; do
    local -a args=(-i -in "$f")
    if ! $has_inform && [ -f "$f" ] && ! grep -q -- '-----BEGIN' "$f"; then
      args+=(-inform DER)
    fi
    if [ ${#files[@]} -eq 1 ]; then
      openssl asn1parse "${args[@]}" "${opts[@]}" || rc=1
    else
      echo "- Source: $f"
      openssl asn1parse "${args[@]}" "${opts[@]}" 2>&1 | sed 's/^/  /'
      [ "${PIPESTATUS[0]}" -eq 0 ] || rc=1
    fi
  done
  return $rc
}

###########################
# Older crypto functions, moved from general.bash
###########################

# TODO revise the following functions and consolidate them with the __jh_* helpers above (e.g. __jh_source_to_file, __jh_process_crypto). Maybe keep some of them as shortcuts to the newer functions.

jh_osslpemcerts() {
    if [ "$#" -eq 0 ]; then
        openssl crl2pkcs7 -nocrl -certfile /dev/stdin | openssl pkcs7 -print_certs -text;
    else
        openssl crl2pkcs7 -nocrl -certfile "$1" | openssl pkcs7 -print_certs -text;
    fi
}

jh_crt_sh_pem_url_from_sha256() {
  html_fragment=$(curl -sf https://crt.sh/?q=$1 | grep "Download Certificate: <A href=\"") || return 1
  query=$(echo "$html_fragment" | sed -n 's/.*href="\([^"]*\)".*/\1/p')
  echo "https://crt.sh/$query"
}

# Since OpenSSL 3.0, the input encoding is detected automatically, so the -inform flag is not required anymore. See https://www.openssl.org/docs/man3.0/man1/openssl-format-options.html.
jh_osslcert() {
  local filenames=()
  local temp_files=()
  local default_options=(-noout -text)
  local extra_options=()
  local option_match_found=false

  # TODO ensure it plays nice with filenames that contain spaces or the '-' character, so the match for '-' below should always search for a preceding space. Should it look for the start of a word as well?
  for arg in "$@"; do
    if [[ "$arg" == -* ]]; then
      option_match_found=true
    fi
    if ! $option_match_found; then
      if [[ "$arg" =~ ^[0-9A-Fa-f]{64}$ ]]; then
        sha256=$arg
        url=$(jh_crt_sh_pem_url_from_sha256 "$sha256")
        if [ $? -ne 0 ]; then
          echo "Warning: Could not find certificate for SHA-256 in crt.sh: $sha256" >&2
          echo
          continue
        fi
        temp_file=$(mktemp)
        temp_files+=("$temp_file")
        wget --quiet --content-disposition -O "$temp_file" "$url"
        arg="$temp_file"
      # TODO support 'https://'' in jh_osslcertordered and maybe other places.
      elif [[ "$arg" =~ ^https?:// ]]; then
        temp_file=$(mktemp)
        temp_files+=("$temp_file")
        wget --quiet --content-disposition -O "$temp_file" "$arg"
        arg="$temp_file"
      fi
      filenames+=("$arg")
    else
      extra_options+=("$arg")
    fi
  done

  if [ ${#filenames[@]} -eq 0 ]; then
    openssl x509 "${default_options[@]}" "${extra_options[@]}"
  elif [ ${#filenames[@]} -eq 1 ]; then
    openssl x509 -in "${filenames[0]}" "${default_options[@]}" "${extra_options[@]}"
  else
    for cert in "${filenames[@]}"; do
      echo "> $cert:"
      openssl x509 -in "$cert" "${default_options[@]}" "${extra_options[@]}"
      echo
    done
  fi

  for temp_file in "${temp_files[@]}"; do
    rm "$temp_file"
  done
}

# Encoding enforcing versions.
jh_osslpemcert() {
    jh_osslcert "$@" -inform PEM
}
jh_ossldercert() {
  jh_osslcert "$@" -inform DER
}

# TODO check if the variables inside, e.g. `cert` or `IFS` affect the outer scope.
# TODO check if I have written something similar in the past. Try to locate the script or program I made for ordering certificates and comparing them.
# TODO write some automated tests for this method because there is compliance risk involved if it malfuctions.
# TODO ensure it works with certificates without extensions at all (test OpenSSL 1.x and 3.x).
# TODO try to reuse `jh_osslcert` instead of invoking `openssl` directly.
jh_osslcertordered() {
  local filenames=()
  local default_options=(-noout -text)
  local extra_options=()
  local option_match_found=false

  # TODO ensure it plays nice with filenames that contain spaces or the '-' character, so the match for '-' below should always search for a preceding space. Should it look for the start of a word as well?
  for arg in "$@"; do
    if [[ "$arg" == -* ]]; then
      option_match_found=true
    fi
    if ! $option_match_found; then
      filenames+=("$arg")
    else
      extra_options+=("$arg")
    fi
  done

  if [ ${#filenames[@]} -eq 0 ]; then
    cert=$(openssl x509 "${default_options[@]}" "${extra_options[@]}")
  else
    if [[ "${filenames[0]}" =~ ^https?:// ]]; then
      temp_file=$(mktemp)
      wget --no-check-certificate --quiet --content-disposition -O "$temp_file" "${filenames[0]}"
      cert=$(openssl x509 -in "$temp_file" "${default_options[@]}" "${extra_options[@]}")
      rm "$temp_file"
    else
      cert=$(openssl x509 -in "${filenames[0]}" "${default_options[@]}" "${extra_options[@]}")
    fi
  fi
  before_extensions=$(echo "$cert" | sed -n '/X509v3 extensions:/q;p')
  original_extensions=$(echo "$cert" | sed -n -e '/X509v3 extensions:/,/Signature Algorithm:/p')
  after_extensions=$(echo "$cert" | awk '/Signature Algorithm/{a=""} {a=a$0"\n"} END{print a}')

  local IFS=$'\n'
  ext_name_start_chars='[a-zA-Z0-9]'
  # Parallel arrays instead of an associative array, which bash 3.2 lacks. A repeated name replaces the earlier content.
  local ext_names=() ext_contents=() ext_key i found
  for ext in $(echo "$original_extensions" | grep -E "^ {12}$ext_name_start_chars"); do
    ext_content=$(echo "$original_extensions" | sed -n "/$ext/,/^            $ext_name_start_chars/p")
    IFS= read -rd '' ext_content < <(echo "$ext_content" | sed '$d')
    ext_key="$(echo "$ext" | sed -e 's/[[:space:]]//g')"
    found=false
    for i in "${!ext_names[@]}"; do
      if [ "${ext_names[$i]}" = "$ext_key" ]; then
        ext_contents[$i]="$ext_content"
        found=true
      fi
    done
    if ! $found; then
      ext_names+=("$ext_key")
      ext_contents+=("$ext_content")
    fi
  done
  sorted_extensions=""
  for ext in $(printf '%s\n' "${ext_names[@]}" | sort -V); do
    for i in "${!ext_names[@]}"; do
      if [ "${ext_names[$i]}" = "$ext" ]; then
        sorted_extensions="$sorted_extensions${ext_contents[$i]}"
      fi
    done
  done

  echo "$before_extensions"
  echo "        X509v3 extensions:"
  echo -n "$sorted_extensions"
  echo "$after_extensions"
}

###########################
# Revocation checking
###########################

# Results of the last OCSP or CRL check, which jh_check_revocation compares:
# the status (good, revoked or unknown) and, for a revoked certificate, its
# revocation time and reason as OpenSSL prints them. __jh_revocation_verified
# is "yes" when the signature of the response or of every CRL checked was
# verified, and "no" when it was not, e.g. because the issuer certificate is
# not available.
__jh_revocation_status=""
__jh_revocation_time=""
__jh_revocation_reason=""
__jh_revocation_verified=""

__jh_revocation_reset() {
    __jh_revocation_status=""
    __jh_revocation_time=""
    __jh_revocation_reason=""
    __jh_revocation_verified=""
}

# Writes to __jh_revocation_cert_file_result the certificate to check: $1 when it
# is a file, otherwise the leaf certificate that a TLS server presents, saved to
# a temporary file that the caller removes. The server is $1 as a host name on
# port $2 (default 443), or a URL such as https://example.org:8443/path, whose
# port, when it has one, takes precedence over $2.
__jh_revocation_cert_file() {
    __jh_revocation_cert_file_result=""
    if [ -f "$1" ]; then
        __jh_revocation_cert_file_result="$1"
        return 0
    fi
    if [ -z "$1" ]; then
        echo "Error: give a certificate file, a host name and optionally a port, or a URL" >&2
        return 1
    fi
    local host="$1" port="${2:-443}"
    case "$host" in
    *://*)
        # Strip the scheme, then the path, query or fragment, then any user info.
        host="${host#*://}"
        host="${host%%[/?#]*}"
        host="${host##*@}"
        case "$host" in
        \[*\]:*)
            port="${host##*]:}"
            host="${host%:*}"
            ;;
        \[*\]) ;;
        *:*)
            port="${host##*:}"
            host="${host%:*}"
            ;;
        esac
        # An IPv6 literal is written in brackets in a URL but not in -servername.
        host="${host#\[}"
        host="${host%\]}"
        ;;
    esac
    if [ -z "$host" ] || ! [[ "$port" =~ ^[0-9]+$ ]]; then
        echo "Error: could not get a host name and port from \"$1\"" >&2
        return 1
    fi
    local connect="$host:$port"
    case "$host" in
    *:*) connect="[$host]:$port" ;;
    esac
    echo "Getting the certificate presented by $connect"
    local temp_file
    temp_file=$(mktemp)
    if ! openssl s_client -connect "$connect" -servername "$host" </dev/null 2>/dev/null |
        openssl x509 -outform PEM >"$temp_file" 2>/dev/null; then
        echo "Error: could not get a certificate from $connect" >&2
        rm -f "${temp_file:?}"
        return 1
    fi
    __jh_revocation_cert_file_result="$temp_file"
}

# Prints the AIA CA Issuers URL of the certificate in the file $1, if any.
__jh_revocation_issuer_url() {
    openssl x509 -in "$1" -noout -ext authorityInfoAccess 2>/dev/null | grep "CA Issuers" | head -1 | awk -F 'URI:' '{print $2}'
}

# Prints, as lowercase hex, the key identifier of the Authority Key Identifier
# found in the output of "openssl x509 -text" or "openssl crl -text" given on
# stdin, or nothing when there is none.
__jh_revocation_aki_from_text() {
    awk '/X509v3 Authority Key Identifier:/ {
        getline
        sub(/^[[:space:]]+/, ""); sub(/^keyid:/, ""); sub(/[[:space:]]+$/, ""); gsub(":", "")
        if ($0 ~ /^[0-9A-Fa-f]+$/) print tolower($0)
        exit
    }'
}

# Prints, as lowercase hex, the SHA-1 hash of the DER encoding of the issuer
# field of the certificate in the file $1, which is the issuerNameHash of an
# OCSP CertID (RFC 6960 4.1.1).
__jh_revocation_issuer_name_sha1() {
    local der_file
    der_file=$(mktemp)
    if ! openssl x509 -in "$1" -outform DER -out "$der_file" 2>/dev/null; then
        rm -f "${der_file:?}"
        return 1
    fi
    # The offset and total length of the issuer: the third field of
    # tbsCertificate, or the fourth when the explicit version [0] comes first.
    local location
    location=$(openssl asn1parse -inform DER -in "$der_file" 2>/dev/null | awk '
        {
            offset = $0; sub(/:.*/, "", offset)
            depth = $0; sub(/^[^d]*d=/, "", depth); sub(/[^0-9].*/, "", depth)
        }
        depth == 1 { level1++; next }
        depth == 2 && level1 == 1 {
            fields++
            if (fields == 1 && $0 ~ /cont \[ 0 \]/) skip = 1
            if (fields == 3 + skip) {
                header = $0; sub(/.*hl= */, "", header); sub(/[^0-9].*/, "", header)
                length_ = $0; sub(/.* l= */, "", length_); sub(/[^0-9].*/, "", length_)
                print offset + 0, header + length_
                exit
            }
        }')
    local offset="${location% *}" total="${location#* }"
    if [ -z "$location" ]; then
        rm -f "${der_file:?}"
        return 1
    fi
    tail -c +"$((offset + 1))" "$der_file" | head -c "$total" | openssl sha1 -r | cut -d' ' -f1
    rm -f "${der_file:?}"
}

# Writes to the file $2 a DER OCSP request for the certificate in the file $1,
# built without its issuer certificate: the SHA-1 issuerKeyHash is taken from
# the certificate's Authority Key Identifier, which equals it when the issuer
# derived its key identifier with RFC 5280 4.2.1.2 method (1). When it used
# another method, the responder does not recognize the certificate.
__jh_ocsp_request_from_aki() {
    local key_hash name_hash serial
    key_hash=$(openssl x509 -in "$1" -noout -text 2>/dev/null | __jh_revocation_aki_from_text)
    if [ "${#key_hash}" -ne 40 ]; then
        echo "Error: the certificate has no 160-bit Authority Key Identifier to use as the issuer key hash" >&2
        return 1
    fi
    if ! name_hash=$(__jh_revocation_issuer_name_sha1 "$1") || [ -z "$name_hash" ]; then
        echo "Error: could not get the issuer name of the certificate" >&2
        return 1
    fi
    serial=$(openssl x509 -in "$1" -noout -serial | sed 's/^serial=//')
    local conf_file
    conf_file=$(mktemp)
    cat >"$conf_file" <<EOF
asn1=SEQUENCE:ocsp_request
[ocsp_request]
tbs_request=SEQUENCE:tbs_request
[tbs_request]
request_list=SEQUENCE:request_list
[request_list]
request=SEQUENCE:request
[request]
cert_id=SEQUENCE:cert_id
[cert_id]
hash_algorithm=SEQUENCE:hash_algorithm
issuer_name_hash=FORMAT:HEX,OCTETSTRING:$name_hash
issuer_key_hash=FORMAT:HEX,OCTETSTRING:$key_hash
serial_number=INTEGER:0x$serial
[hash_algorithm]
algorithm=OID:sha1
parameters=NULL
EOF
    local status=0
    openssl asn1parse -genconf "$conf_file" -noout -out "$2" >/dev/null 2>&1 || status=1
    rm -f "${conf_file:?}"
    if [ "$status" -ne 0 ]; then
        echo "Error: could not build the OCSP request" >&2
    fi
    return "$status"
}

# Writes to the file $2, as PEM, the issuer of the certificate in the file $1,
# downloaded from its AIA CA Issuers URL.
# TODO if the certificate doesn't have an AIA CA Issuers URL, look into other sources like the CCADB or even even invoke an agent to search in the CA repository website.
__jh_revocation_issuer_file() {
    local issuer_url
    issuer_url=$(__jh_revocation_issuer_url "$1")
    if [ -z "$issuer_url" ]; then
        echo "Error: the certificate has no AIA CA Issuers URL, which is needed to get its issuer" >&2
        return 1
    fi
    local raw_file
    raw_file=$(mktemp)
    local status=1
    # Served as DER most of the time, but some CAs serve PEM.
    if curl -sf --retry 2 -o "$raw_file" "$issuer_url"; then
        openssl x509 -in "$raw_file" -inform DER -out "$2" 2>/dev/null ||
            openssl x509 -in "$raw_file" -inform PEM -out "$2" 2>/dev/null
        status=$?
    fi
    rm -f "${raw_file:?}"
    if [ "$status" -ne 0 ]; then
        echo "Error: could not download the issuer certificate from $issuer_url" >&2
    fi
    return "$status"
}

# Prints the subject and SHA-256 fingerprint of each certificate in the PEM
# file $1, indented.
__jh_revocation_print_certs() {
    local dir cert
    dir=$(mktemp -d)
    awk -v d="$dir" '/-----BEGIN CERTIFICATE-----/ { n++; p = 1 } p { print > (d "/" n ".pem") } /-----END CERTIFICATE-----/ { p = 0; close(d "/" n ".pem") }' "$1"
    for cert in "$dir"/*.pem; do
        [ -f "$cert" ] || continue
        echo "  $(openssl x509 -in "$cert" -noout -subject -nameopt oneline,-esc_msb | sed 's/^subject=//')"
        echo "    SHA-256: $(openssl x509 -in "$cert" -noout -fingerprint -sha256 | cut -d= -f2)"
    done
    rm -rf "${dir:?}"
}

# Prints where OpenSSL's default trust store is: its file and its directory,
# which the SSL_CERT_FILE and SSL_CERT_DIR environment variables override.
__jh_openssl_default_store() {
    local dir
    dir=$(openssl version -d | sed -E 's/^OPENSSLDIR: "(.*)"$/\1/')
    echo "${SSL_CERT_FILE:-$dir/cert.pem} and ${SSL_CERT_DIR:-$dir/certs}"
}

# Parses the options of jh_check_ocsp and jh_check_revocation, which come
# before their other arguments, into __jh_ocsp_url, __jh_ocsp_trust (aia,
# store, file or none) and __jh_ocsp_ca_file, and the number of arguments they
# took into __jh_ocsp_consumed. Returns 1 on an invalid option.
__jh_ocsp_options() {
    __jh_ocsp_url=""
    __jh_ocsp_trust=aia
    __jh_ocsp_ca_file=""
    __jh_ocsp_consumed=0
    local trust_options=0
    while [ $# -gt 0 ]; do
        case "$1" in
        --ocsp-url)
            if [ -z "$2" ]; then
                echo "Error: --ocsp-url needs a URL" >&2
                return 1
            fi
            __jh_ocsp_url="$2"
            shift 2
            __jh_ocsp_consumed=$((__jh_ocsp_consumed + 2))
            ;;
        --trust-store)
            __jh_ocsp_trust=store
            trust_options=$((trust_options + 1))
            shift
            __jh_ocsp_consumed=$((__jh_ocsp_consumed + 1))
            ;;
        --ca-file)
            if [ ! -f "$2" ] || ! grep -q -- '-----BEGIN CERTIFICATE-----' "$2"; then
                echo "Error: --ca-file needs a file with one or more PEM certificates" >&2
                return 1
            fi
            __jh_ocsp_trust="file"
            __jh_ocsp_ca_file="$2"
            trust_options=$((trust_options + 1))
            shift 2
            __jh_ocsp_consumed=$((__jh_ocsp_consumed + 2))
            ;;
        --no-verify)
            __jh_ocsp_trust=none
            trust_options=$((trust_options + 1))
            shift
            __jh_ocsp_consumed=$((__jh_ocsp_consumed + 1))
            ;;
        --)
            __jh_ocsp_consumed=$((__jh_ocsp_consumed + 1))
            break
            ;;
        -*)
            echo "Error: unknown option $1" >&2
            return 1
            ;;
        *)
            break
            ;;
        esac
    done
    if [ "$trust_options" -gt 1 ]; then
        echo "Error: give only one of --trust-store, --ca-file and --no-verify" >&2
        return 1
    fi
}

# Checks the certificate in the file $1 with its OCSP responder: the URL $2
# when given, otherwise the AIA OCSP URL. $3 says what the signature of the
# response is verified with, as __jh_ocsp_options parses it:
# - aia (the default): the issuer from the certificate's AIA CA Issuers URL is
#   the only trust anchor, as a partial chain, so its root does not need to be
#   trusted. Without that URL the response is NOT verified.
# - store: OpenSSL's default trust store, with that issuer as an untrusted
#   intermediate.
# - file: the PEM certificates in the file $4 are the only trust anchors, as a
#   partial chain.
# - none: the response is NOT verified.
# Returns 0 when good, 2 when revoked, 3 when unknown and 1 on error.
__jh_check_ocsp_file() {
    local cert_file="$1" trust="${3:-aia}" ca_file="$4"
    __jh_revocation_reset
    local aia_ocsp_url ocsp_url
    aia_ocsp_url=$(openssl x509 -in "$cert_file" -noout -ocsp_uri | head -1)
    ocsp_url="${2:-$aia_ocsp_url}"
    if [ -z "$ocsp_url" ]; then
        echo "Error: the certificate has no AIA OCSP URL; give one with --ocsp-url" >&2
        return 1
    fi
    if [ -n "$2" ]; then
        echo "Using the OCSP URL given, instead of the certificate's AIA OCSP URL (${aia_ocsp_url:-none})."
    fi
    local issuer_url
    issuer_url=$(__jh_revocation_issuer_url "$cert_file")
    local issuer_file="" request_file=""
    # How OpenSSL identifies the certificate, and how it verifies the response.
    local request_args=() verify_args=()
    if [ -n "$issuer_url" ]; then
        issuer_file=$(mktemp)
        if ! __jh_revocation_issuer_file "$cert_file" "$issuer_file"; then
            rm -f "${issuer_file:?}"
            return 1
        fi
        request_args=(-issuer "$issuer_file" -cert "$cert_file")
    else
        echo "The certificate has no AIA CA Issuers URL, so the request is built from its Authority Key Identifier."
        request_file=$(mktemp)
        if ! __jh_ocsp_request_from_aki "$cert_file" "$request_file"; then
            rm -f "${request_file:?}"
            return 1
        fi
        request_args=(-reqin "$request_file")
    fi

    echo "OCSP responder: $ocsp_url"
    case "$trust" in
    aia)
        if [ -n "$issuer_file" ]; then
            echo "Verifying the response with the issuer from $issuer_url as the only trust anchor:"
            __jh_revocation_print_certs "$issuer_file"
            verify_args=(-CAfile "$issuer_file" -no-CApath -no-CAstore -partial_chain)
        else
            echo "The signature of the response will NOT be verified: there is no issuer to verify it with."
            verify_args=(-noverify)
        fi
        ;;
    store)
        echo "Verifying the response with OpenSSL's default trust store ($(__jh_openssl_default_store))."
        if [ -n "$issuer_file" ]; then
            echo "The issuer from $issuer_url is an untrusted intermediate:"
            __jh_revocation_print_certs "$issuer_file"
        fi
        ;;
    file)
        echo "Verifying the response with the certificates in $ca_file as the only trust anchors:"
        __jh_revocation_print_certs "$ca_file"
        # Also as -verify_other, where OpenSSL looks for the signer when the
        # response does not include it, as when the CA signs it directly.
        verify_args=(-CAfile "$ca_file" -verify_other "$ca_file" -no-CApath -no-CAstore -partial_chain)
        ;;
    none)
        echo "The signature of the response will NOT be verified (--no-verify)."
        verify_args=(-noverify)
        ;;
    *)
        echo "Error: unknown verification mode \"$trust\"" >&2
        [ -n "$issuer_file" ] && rm -f "${issuer_file:?}"
        [ -n "$request_file" ] && rm -f "${request_file:?}"
        return 1
        ;;
    esac

    local output
    output=$(openssl ocsp "${request_args[@]}" "${verify_args[@]}" -no_nonce -url "$ocsp_url" -resp_text 2>&1)
    [ -n "$issuer_file" ] && rm -f "${issuer_file:?}"
    [ -n "$request_file" ] && rm -f "${request_file:?}"
    echo "$output"
    if [ -n "$issuer_file" ]; then
        # The status is on the line "<cert_file>: <status>", followed by the
        # revocation time and reason of a revoked certificate.
        __jh_revocation_status=$(echo "$output" | awk -v p="$cert_file: " 'index($0, p) == 1 { print substr($0, length(p) + 1) }' | head -1)
        __jh_revocation_reason=$(echo "$output" | sed -n 's/^[[:space:]]*Reason: //p' | head -1)
    else
        # Without -cert, OpenSSL prints the status only in the response text.
        __jh_revocation_status=$(echo "$output" | sed -n 's/^[[:space:]]*Cert Status: //p' | head -1)
        __jh_revocation_reason=$(echo "$output" | sed -n 's/^[[:space:]]*Revocation Reason: \(.*\) (0x[0-9a-fA-F]*)$/\1/p' | head -1)
    fi
    if echo "$output" | grep -q '^Response verify OK'; then
        __jh_revocation_verified=yes
    else
        __jh_revocation_verified=no
        if [ "${verify_args[0]}" != -noverify ]; then
            echo "Warning: the signature of the OCSP response could not be verified"
        fi
    fi

    case "$__jh_revocation_status" in
    good)
        __jh_revocation_reason=""
        return 0
        ;;
    revoked)
        __jh_revocation_time=$(echo "$output" | sed -n 's/^[[:space:]]*Revocation Time: //p' | head -1)
        return 2
        ;;
    unknown)
        __jh_revocation_reason=""
        return 3
        ;;
    *)
        __jh_revocation_status=""
        __jh_revocation_reason=""
        echo "Error: the OCSP response gives no status for the certificate" >&2
        return 1
        ;;
    esac
}

# Checks the certificate in the file $1 against every CRL at an HTTP URL of its
# CRL distribution points. Each CRL must verify with the certificate's issuer.
# When the certificate has no AIA CA Issuers URL, so its issuer is not
# available, each CRL must instead have the certificate's issuer name and, when
# both have one, its Authority Key Identifier, and its signature is NOT verified.
# Returns 0 when good, 2 when revoked and 1 on error, including when a CRL
# could not be checked and none lists the certificate.
# TODO support delta CRLs (Freshest CRL extension).
__jh_check_crls_file() {
    local cert_file="$1"
    __jh_revocation_reset
    local crl_urls
    crl_urls=$(openssl x509 -in "$cert_file" -noout -ext crlDistributionPoints 2>/dev/null | sed -n 's/^[[:space:]]*URI:\(https\{0,1\}:[^[:space:]]*\).*/\1/p')
    if [ -z "$crl_urls" ]; then
        echo "Error: the certificate has no CRL distribution point with an HTTP URL" >&2
        return 1
    fi
    local issuer_file
    issuer_file=$(mktemp)
    local cert_issuer="" cert_aki=""
    if [ -n "$(__jh_revocation_issuer_url "$cert_file")" ]; then
        if ! __jh_revocation_issuer_file "$cert_file" "$issuer_file"; then
            rm -f "${issuer_file:?}"
            return 1
        fi
        __jh_revocation_verified=yes
    else
        echo "The certificate has no AIA CA Issuers URL, so each CRL is matched by issuer name and Authority Key Identifier"
        echo "and its signature is NOT verified."
        __jh_revocation_verified=no
        cert_issuer=$(openssl x509 -in "$cert_file" -noout -issuer -nameopt RFC2253 | sed 's/^issuer=//')
        cert_aki=$(openssl x509 -in "$cert_file" -noout -text | __jh_revocation_aki_from_text)
    fi
    local serial
    serial=$(openssl x509 -in "$cert_file" -noout -serial | sed 's/^serial=//')
    echo "Serial number: $serial"

    local crl_file
    crl_file=$(mktemp)
    local url inform crl_text entry crl_issuer crl_aki
    local failed=false
    for url in $crl_urls; do
        echo "CRL: $url"
        if ! curl -sf --retry 2 -o "$crl_file" "$url"; then
            echo "  Error: could not download it"
            failed=true
            continue
        fi
        # Served as DER most of the time, but some CAs serve PEM.
        inform=DER
        openssl crl -in "$crl_file" -inform DER -noout 2>/dev/null || inform=PEM
        if [ "$__jh_revocation_verified" = yes ]; then
            if ! openssl crl -in "$crl_file" -inform "$inform" -CAfile "$issuer_file" -noout >/dev/null 2>&1; then
                echo "  Error: it is not a CRL, or its signature does not verify with the issuer of the certificate"
                failed=true
                continue
            fi
        else
            if ! openssl crl -in "$crl_file" -inform "$inform" -noout 2>/dev/null; then
                echo "  Error: it is not a CRL"
                failed=true
                continue
            fi
            crl_issuer=$(openssl crl -in "$crl_file" -inform "$inform" -noout -issuer -nameopt RFC2253 | sed 's/^issuer=//')
            if [ "$crl_issuer" != "$cert_issuer" ]; then
                echo "  Error: it is issued by \"$crl_issuer\", not by the certificate's issuer"
                failed=true
                continue
            fi
            crl_aki=$(openssl crl -in "$crl_file" -inform "$inform" -noout -text | __jh_revocation_aki_from_text)
            if [ -n "$crl_aki" ] && [ -n "$cert_aki" ]; then
                if [ "$crl_aki" != "$cert_aki" ]; then
                    echo "  Error: its Authority Key Identifier $crl_aki differs from the certificate's, $cert_aki"
                    failed=true
                    continue
                fi
                echo "  Issuer name and Authority Key Identifier match; signature NOT verified"
            else
                echo "  Issuer name matches (no Authority Key Identifier to compare); signature NOT verified"
            fi
        fi
        crl_text=$(openssl crl -in "$crl_file" -inform "$inform" -noout -text)
        echo "$crl_text" | sed -n 's/^[[:space:]]*\(Last Update: .*\)/  \1/p; s/^[[:space:]]*\(Next Update: .*\)/  \1/p'
        # The lines of the entry for the serial number, up to the next entry.
        entry=$(echo "$crl_text" | awk -v s="$serial" '
            /^[[:space:]]*Serial Number: / { if (found) exit; found = ($3 == s); next }
            /^[[:space:]]*Signature Algorithm:/ { if (found) exit }
            found { print }
        ')
        if [ -z "$entry" ]; then
            echo "  Not listed"
            continue
        fi
        __jh_revocation_status=revoked
        __jh_revocation_time=$(echo "$entry" | sed -n 's/^[[:space:]]*Revocation Date: //p' | head -1)
        __jh_revocation_reason=$(echo "$entry" | awk 'r { sub(/^[[:space:]]+/, ""); print; exit } /CRL Reason Code:/ { r = 1 }')
        echo "  Revoked on $__jh_revocation_time${__jh_revocation_reason:+, reason: $__jh_revocation_reason}"
        break
    done
    rm -f "${crl_file:?}" "${issuer_file:?}"

    if [ "$__jh_revocation_status" = revoked ]; then
        return 2
    fi
    if $failed; then
        echo "Error: not every CRL could be checked" >&2
        return 1
    fi
    __jh_revocation_status=good
    return 0
}

# Checks the revocation status of a certificate with its OCSP responder. $1 is
# the certificate file, or a TLS server whose certificate is checked: a host
# name on port $2 (default 443), or a URL such as https://example.org:8443.
# Options, before the other arguments:
#   --ocsp-url <URL>  send the request to that URL instead of the certificate's
#                     AIA OCSP URL, or when it has none.
#   --trust-store     verify the response with OpenSSL's default trust store,
#                     with the issuer from the AIA CA Issuers URL as an
#                     untrusted intermediate, instead of with that issuer as
#                     the only trust anchor (the default).
#   --ca-file <file>  verify the response with the PEM certificates in <file>
#                     as the only trust anchors, also when the certificate has
#                     no AIA CA Issuers URL.
#   --no-verify       do not verify the response.
# Without --trust-store or --ca-file, a certificate with no AIA CA Issuers URL
# gets its response NOT verified.
# Returns 0 when good, 2 when revoked, 3 when unknown and 1 on error.
jh_check_ocsp() {
    __jh_ocsp_options "$@" || return 1
    shift "$__jh_ocsp_consumed"
    __jh_revocation_cert_file "$1" "$2" || return 1
    local cert_file="$__jh_revocation_cert_file_result"
    __jh_check_ocsp_file "$cert_file" "$__jh_ocsp_url" "$__jh_ocsp_trust" "$__jh_ocsp_ca_file"
    local status=$?
    if [ "$cert_file" != "$1" ]; then
        rm -f "${cert_file:?}"
    fi
    return "$status"
}

# Checks the revocation status of a certificate with its CRLs. Takes the same
# arguments as jh_check_ocsp. Returns 0 when good, 2 when revoked and 1 on error.
jh_check_crls() {
    __jh_revocation_cert_file "$1" "$2" || return 1
    local cert_file="$__jh_revocation_cert_file_result"
    __jh_check_crls_file "$cert_file"
    local status=$?
    if [ "$cert_file" != "$1" ]; then
        rm -f "${cert_file:?}"
    fi
    return "$status"
}

# Checks the revocation status of a certificate with both its OCSP responder and
# its CRLs, then reports whether they agree on the status and, for a revoked
# certificate, on the revocation time and reason. Takes the same arguments as
# jh_check_ocsp, including its options, which apply to the OCSP check only.
# Returns 0 when they agree, and 1 when they do not or when either check fails.
jh_check_revocation() {
    __jh_ocsp_options "$@" || return 1
    shift "$__jh_ocsp_consumed"
    __jh_revocation_cert_file "$1" "$2" || return 1
    local cert_file="$__jh_revocation_cert_file_result"

    echo "=== OCSP"
    __jh_check_ocsp_file "$cert_file" "$__jh_ocsp_url" "$__jh_ocsp_trust" "$__jh_ocsp_ca_file"
    local ocsp_status="${__jh_revocation_status:-error}"
    local ocsp_time="$__jh_revocation_time"
    local ocsp_reason="$__jh_revocation_reason"
    local ocsp_verified="${__jh_revocation_verified:--}"

    echo
    echo "=== CRLs"
    __jh_check_crls_file "$cert_file"
    local crl_status="${__jh_revocation_status:-error}"
    local crl_time="$__jh_revocation_time"
    local crl_reason="$__jh_revocation_reason"
    local crl_verified="${__jh_revocation_verified:--}"

    if [ "$cert_file" != "$1" ]; then
        rm -f "${cert_file:?}"
    fi

    echo
    echo "=== Comparison"
    printf '%-6s %-8s %-9s %-26s %s\n' "" "Status" "Verified" "Revocation time" "Reason"
    printf '%-6s %-8s %-9s %-26s %s\n' "OCSP" "$ocsp_status" "$ocsp_verified" "${ocsp_time:--}" "${ocsp_reason:--}"
    printf '%-6s %-8s %-9s %-26s %s\n' "CRLs" "$crl_status" "$crl_verified" "${crl_time:--}" "${crl_reason:--}"
    if [ "$ocsp_verified" = no ] || [ "$crl_verified" = no ]; then
        echo "Warning: a signature was NOT verified, so that result may not come from the CA."
    fi

    if [ "$ocsp_status" = error ] || [ "$crl_status" = error ]; then
        echo "Cannot compare: a check failed."
        return 1
    fi
    # OCSP names a reason as "keyCompromise" and a CRL as "Key Compromise".
    local ocsp_reason_key crl_reason_key
    ocsp_reason_key=$(echo "$ocsp_reason" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')
    crl_reason_key=$(echo "$crl_reason" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')
    if [ "$ocsp_status" = "$crl_status" ] && [ "$ocsp_time" = "$crl_time" ] && [ "$ocsp_reason_key" = "$crl_reason_key" ]; then
        echo "OCSP and CRLs agree."
        return 0
    fi
    echo "OCSP and CRLs DISAGREE."
    return 1
}

function jh_osslreq(){
  # TODO try to remove the redundancy with the `jh_osslcert` function.
  local filenames=()
  local default_options=(-noout -text)
  local extra_options=()
  local match_found=false

  for arg in "$@"; do
    if [[ "$arg" == -* ]]; then
      match_found=true
    fi
    if ! $match_found; then
      filenames+=("$arg")
    else
      extra_options+=("$arg")
    fi
  done

  if [ ${#filenames[@]} -eq 0 ]; then
    openssl req "${default_options[@]}" "${extra_options[@]}"
  elif [ ${#filenames[@]} -eq 1 ]; then
    openssl req -in "${filenames[0]}" "${default_options[@]}" "${extra_options[@]}"
  else
    for csr in "${filenames[@]}"; do
      echo "> $csr:"
      openssl req -in "$csr" "${default_options[@]}" "${extra_options[@]}"
      echo
    done
  fi
}

jh_osslretrievesslchain() {
  local url="$1"
  local domain port
  url="${url#*://}"
  if [[ $url =~ : ]]; then
    domain="${url%:*}"
    port="${url##*:}"
  else
    domain="$url"
    port=443
  fi
  domain="${domain%%/*}"
  openssl s_client -showcerts -connect "$domain:$port" < /dev/null | jh_osslpemcerts
}
