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

function jh_osslcheckocsp() {
  if [ -f "$1" ]; then
    cert_file="$1"
  else
    cert_file=$(mktemp)
    local domain="$1"
    local port="${2:-443}"
    openssl s_client -showcerts -connect "${domain}:${port}" 2>/dev/null </dev/null | openssl x509 -outform PEM >"$cert_file"
  fi
  # TODO manage the case where the AIA CA Issuers is not present. Is it mandatory for the CABF?
  local issuer_file=$(mktemp)
  local issuer_url=$(openssl x509 -in "$cert_file" -noout -ext authorityInfoAccess | grep "CA Issuers" | awk -F 'URI:' '{print $2}')
  curl -s -o - "$issuer_url" | openssl x509 -inform DER >"$issuer_file"
  # TODO manage the case where the OCSP URl is not present. Ensure to display a clear error.
  local ocsp_url=$(openssl x509 -in "$cert_file" -noout -ocsp_uri)
  openssl ocsp -issuer "$issuer_file" -cert "$cert_file" -no_nonce -url "$ocsp_url" -resp_text
  rm "$issuer_file"
  # Remove the cert_file only if it was a temporary file.
  if [ "$1" != "$cert_file" ]; then
    rm "$cert_file"
  fi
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
