# Functions run as commands through bin/jhlp-run. Keep them compatible with bash 3.2 (macOS /bin/bash).

###########################
# pkimetal (https://github.com/pkimetal/pkimetal) in a local Docker container
###########################

# The host ports of the API (8080) and of the health checks (8081). Set them in
# the environment when a host already uses these.
PKIMETAL_PORT1="${PKIMETAL_PORT1:-9010}"
PKIMETAL_PORT2="${PKIMETAL_PORT2:-9011}"
PKIMETAL_CONTAINER_NAME="pkimetal"
# The severity levels the pkimetal API accepts, from the lowest to the highest.
# See https://github.com/pkimetal/pkimetal/blob/main/doc/REST_API.md
PKIMETAL_SEVERITIES="meta debug info notice warning error bug fatal"

# Succeeds if every command named in the arguments is installed, and otherwise
# names the missing ones. The caller passes its own name first.
__jh_pkimetal_require() {
  local caller="$1"
  shift
  local cmd missing=""
  for cmd in "$@"; do
    command -v "$cmd" >/dev/null 2>&1 || missing="$missing $cmd"
  done
  if [ -n "$missing" ]; then
    echo "$caller: not installed:$missing" >&2
    return 1
  fi
}

__jh_pkimetal_is_running() {
  docker ps --filter "name=$PKIMETAL_CONTAINER_NAME" --format "{{.Names}}" | grep -q "^$PKIMETAL_CONTAINER_NAME$"
}

jh_pkimetal_info() {
    __jh_pkimetal_require jh_pkimetal_info docker || return 1
    echo "Container: $PKIMETAL_CONTAINER_NAME"
    if __jh_pkimetal_is_running; then
      echo "Status: running"
      echo "Accessible from http://localhost:$PKIMETAL_PORT1"
    else
      echo "Status: not running"
    fi
}

jh_pkimetal_start() {
  __jh_pkimetal_require jh_pkimetal_start docker curl || return 1

  # Check if Docker is ready, if not start Docker.app and wait
  if ! docker info >/dev/null 2>&1; then
    # Only macOS has a Docker.app to start; elsewhere the daemon is a service.
    if [ "$(uname)" != Darwin ]; then
      echo "Error: Docker is not running" >&2
      return 1
    fi
    echo "Docker is not running. Starting Docker.app..."
    open -a Docker
    echo -n "Waiting for Docker to start"
    while ! docker info >/dev/null 2>&1; do
      echo -n "."
      sleep 1
    done
    echo " Docker is ready."
  fi

  # Check if container is already running
  if __jh_pkimetal_is_running; then
    jh_pkimetal_info
    return 0
  fi

  # TODO confirm it is always pulling the latest version of the image in GHCR
  # A failed pull (e.g. an expired ghcr.io login) is reported, and an image pulled earlier is used.
  docker pull -q ghcr.io/pkimetal/pkimetal:latest >/dev/null || echo "Warning: could not pull the latest pkimetal image" >&2
  # The container has to start for the wait below to end.
  docker run -q --pull never --rm -p "$PKIMETAL_PORT1":8080 -p "$PKIMETAL_PORT2":8081 --name "$PKIMETAL_CONTAINER_NAME" -d ghcr.io/pkimetal/pkimetal:latest >/dev/null || {
    echo "Error: could not start the pkimetal container" >&2
    return 1
  }

  # Wait for the container to be ready
  until curl -s -o /dev/null -w "%{http_code}" http://localhost:"$PKIMETAL_PORT2"/readyz | grep -q "200"; do
    sleep 1
  done

  jh_pkimetal_info
}

jh_pkimetal_stop() {
  __jh_pkimetal_require jh_pkimetal_stop docker || return 1
  docker rm -f "$PKIMETAL_CONTAINER_NAME" >/dev/null 2>&1
}

jh_pkimetal_check_updates() {
  __jh_pkimetal_require jh_pkimetal_check_updates docker curl || return 1
  echo "Checking for pkimetal image updates..."
  
  # Get current image digest
  local current_digest
  current_digest=$(docker images --format "{{.Repository}}:{{.Tag}} {{.ID}}" ghcr.io/pkimetal/pkimetal:latest | awk '{print $2}')
  
  # Pull latest to check for updates
  docker pull -q ghcr.io/pkimetal/pkimetal:latest >/dev/null || {
    echo "Warning: could not pull the latest pkimetal image" >&2
    return 1
  }
  
  # Get new image digest
  local new_digest
  new_digest=$(docker images --format "{{.Repository}}:{{.Tag}} {{.ID}}" ghcr.io/pkimetal/pkimetal:latest | awk '{print $2}')
  
  if [ "$current_digest" != "$new_digest" ]; then
    echo "Update available, recreating container..."
    jh_pkimetal_stop
    jh_pkimetal_start
    return 0
  else
    echo "Image is up to date"
    return 1
  fi
}

# Writes each PEM certificate found in $1 as a separate file $2/cert-NNN.pem.
__jh_pkimetal_split_pem_chain() {
  awk -v outdir="$2" '
    /-----BEGIN CERTIFICATE-----/ { n++; out = sprintf("%s/cert-%03d.pem", outdir, n); inside = 1 }
    inside { print > out }
    /-----END CERTIFICATE-----/ { if (inside) { close(out); inside = 0 } }
  ' "$1"
}

# Lints one PEM certificate. $1 is the file, $2 the severity, $3 the profile
# ("autodetect" asks pkimetal which profile applies) and $4 the name to print
# for the certificate, which defaults to the file name.
__jh_pkimetal_lint_one() {
  local input_cert="$1"
  local severity="$2"
  local profile="$3"
  local label="${4:-$1}"

  local der_b64
  der_b64=$(openssl x509 -in "$input_cert" -outform DER | base64)
  if [ -z "$der_b64" ]; then
    echo "Error: could not read $label as a PEM certificate"
    return 1
  fi

  if [ "$profile" = "autodetect" ]; then
    profile=$(curl -s -X POST --data-urlencode "b64input=$der_b64" --data-urlencode "severity=meta" http://localhost:$PKIMETAL_PORT1/lintcert | jq -r '.[0].Finding' | sed 's/Profile: //; s/; Version: .*//')
    echo "Processing $label (auto-detected profile: $profile) >>>>>>>>>>>>>>>>>>>>>"
  else
    echo "Processing $label (profile: $profile) >>>>>>>>>>>>>>>>>>>>>"
  fi

  local pkimetal_output
  if ! pkimetal_output=$(curl -s -X POST --data-urlencode "b64input=$der_b64" --data-urlencode "severity=$severity" --data-urlencode "profile=$profile" http://localhost:$PKIMETAL_PORT1/lintcert); then
    echo "Error: cURL request to pkimetal API failed"
    return 1
  fi

  if [ "$pkimetal_output" = "[]" ]; then
    echo "No findings"
  else
    echo "$pkimetal_output" | jq
  fi
}

# Succeeds if $1 is one of the severity levels that the pkimetal API accepts.
__jh_pkimetal_is_known_severity() {
  local candidate
  for candidate in $PKIMETAL_SEVERITIES; do
    if [ "$1" = "$candidate" ]; then
      return 0
    fi
  done
  return 1
}

# Writes the certificates in the file $1 to the file $2 as PEM. The input may
# already be PEM, or it may be binary DER, or the Base64 of a DER certificate
# with or without line breaks. Returns 1 when it is none of those.
__jh_pkimetal_to_pem() {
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

# Lints every certificate in the PEM file $1, which came from the source named
# $2, at severity $3 and with profile $4. $5 tells whether the profile was given
# on the command line, which a chain does not accept. Returns 1 when the file
# holds no certificate.
__jh_pkimetal_lint_pem() {
  local pem_file="$1"
  local source_name="$2"
  local severity="$3"
  local profile="$4"
  local profile_given="$5"

  local detected_type
  detected_type=$(__jh_get_type_from_file "$pem_file")
  if [ "$detected_type" != "cert" ] && [ "$detected_type" != "certchain" ]; then
    echo "Error: $source_name is not a certificate (detected type: $detected_type)"
    return 1
  fi

  if [ "$detected_type" = "cert" ]; then
    __jh_pkimetal_lint_one "$pem_file" "$severity" "$profile" "$source_name"
    return 0
  fi

  local cert_count
  cert_count=$(grep -c -- "-----BEGIN CERTIFICATE-----" "$pem_file")

  # The certificates in a chain belong to different profiles (leaf, intermediate, root),
  # so each one is linted with the profile pkimetal detects for it and -p is rejected.
  if [ "$profile_given" = true ]; then
    echo "Error: $source_name contains a chain of $cert_count certificates; -p cannot be used with a chain, because every certificate in it is linted with its own auto-detected profile"
    return 1
  fi

  local chain_dir
  chain_dir=$(mktemp -d)
  __jh_pkimetal_split_pem_chain "$pem_file" "$chain_dir"

  local chain_cert
  local chain_index=0
  for chain_cert in "$chain_dir"/cert-*.pem; do
    chain_index=$((chain_index + 1))
    echo "Certificate $chain_index of $cert_count in $source_name: $(openssl x509 -in "$chain_cert" -noout -subject -nameopt RFC2253 | sed 's/^subject=[[:space:]]*//')"
    __jh_pkimetal_lint_one "$chain_cert" "$severity" "autodetect" "$source_name, certificate $chain_index of $cert_count"
  done

  rm -rf "$chain_dir"
}

__jh_pkimetal_lintcert_usage() {
  cat <<USAGE
Usage: jh_pkimetal_lintcert [-s SEVERITY] [-p PROFILE] [SOURCE]...

Lints certificates with the local pkimetal container, starting it if it is not
already running.

Sources:
  Whenever the standard input is redirected it is read as one source, before the
  arguments, and each argument is one more source. A source is resolved by
  __jh_source_to_file, from lib/crypto.bash, so it can be:
    - the path to a file;
    - the SHA-256 or SHA-1 fingerprint of a certificate known to crt.sh (64 or
      40 hex characters, with or without colons), which is downloaded;
    - an http:// or https:// URL, which is downloaded;
    - the certificate itself, written as one argument.
  The content of a source is read as PEM, as binary DER, or as the Base64 of a
  DER certificate without the PEM header and footer. A source that holds more
  than one PEM certificate is treated as a chain: every certificate in it is
  linted on its own, always with the auto-detected profile, so -p cannot be used
  with a chain.

Examples:
  jh_pkimetal_lintcert chain.pem
  jh_pkimetal_lintcert <cert.der
  pbpaste | jh_pkimetal_lintcert
  jh_pkimetal_lintcert 6153a96fd1a6ab7f4d438fc34932484299d0729d9140b3a126bb2f9c07b02200

Options:
  -s SEVERITY  Report only the findings of this severity or above. Default:
               warning. One of, from the lowest to the highest:
                 $PKIMETAL_SEVERITIES
               The "meta" level also includes the findings that pkimetal itself
               adds, rather than a linter.
  -p PROFILE   The profile the certificate is meant to match. Without this
               option the profile is auto-detected for each certificate. Run
               jh_pkimetal_profiles to list the profiles that the running
               container supports.
  -h, --help   Print this help and return.
USAGE
}

# The source handling reuses the helpers of lib/crypto.bash, which bin/jhlp-run
# loads together with this file.
jh_pkimetal_lintcert() {
  local arg
  for arg in "$@"; do
    if [ "$arg" = "-h" ] || [ "$arg" = "--help" ]; then
      __jh_pkimetal_lintcert_usage
      return 0
    fi
  done

  __jh_pkimetal_require jh_pkimetal_lintcert docker curl jq openssl || return 1

  local severity="warning"
  local profile="autodetect"
  local profile_given=false
  local OPTIND
  while getopts ":s:p:" opt; do
    # echo "pkimetal_lintcert opt: $opt"
    case $opt in
    s)
      if ! __jh_pkimetal_is_known_severity "$OPTARG"; then
        echo "Invalid severity: $OPTARG"
        echo "Valid severities, from the lowest to the highest: $PKIMETAL_SEVERITIES"
        return 1
      fi
      severity="$OPTARG"
      ;;
    p)
      profile="$OPTARG"
      profile_given=true
      ;;
    :)
      echo "Option -$OPTARG requires an argument"
      return 1
      ;;
    \?)
      echo "Invalid option: -$OPTARG"
      return 1
      ;;
    esac
  done
  shift $((OPTIND - 1))

  local -a sources=()
  # A redirected standard input is one more source, named "<STDIN>", the same
  # convention that jh_print_crypto uses.
  [ -t 0 ] || sources=("<STDIN>")
  sources+=("$@")

  if [ "${#sources[@]}" -eq 0 ]; then
    __jh_pkimetal_lintcert_usage
    return 1
  fi

  if ! __jh_pkimetal_is_running; then
    jh_pkimetal_start || return 1
  else
    # Check for updates if container is already running
    jh_pkimetal_check_updates
  fi

  local status=0
  local source
  for source in "${sources[@]}"; do

    # __jh_source_to_file recognises a fingerprint only when it carries no
    # separators, so the colons are removed first.
    if [[ "$source" =~ ^([A-Fa-f0-9]{2}:)+[A-Fa-f0-9]{2}$ ]]; then
      source="${source//:/}"
    fi

    __jh_source_to_file "$source" || {
      status=1
      continue
    }
    local source_file="$__jh_source_to_file_result"
    local source_name="$__jh_source_to_file_name"

    local pem_file
    __jh_create_temp_file
    pem_file="$__jh_create_temp_file_result"

    if [ ! -s "$source_file" ]; then
      # A redirected but empty standard input is skipped without a message, so
      # that running this from a script, where the standard input is often
      # /dev/null, reports only the sources that were actually given.
      if [ "$source_name" != "STDIN" ]; then
        echo "Error: $source_name is empty"
        status=1
      fi
    elif ! __jh_pkimetal_to_pem "$source_file" "$pem_file"; then
      echo "Error: $source_name is not a certificate in PEM, in DER, or in Base64"
      status=1
    elif ! __jh_pkimetal_lint_pem "$pem_file" "$source_name" "$severity" "$profile" "$profile_given"; then
      status=1
    fi

  done

  # Removes the files that __jh_create_temp_file made here and the ones that
  # __jh_source_to_file made for a source that is not a file, such as the
  # standard input or a download.
  __jh_cleanup

  return $status
}

jh_pkimetal_profiles() {
  __jh_pkimetal_require jh_pkimetal_profiles curl jq || return 1
  curl -s http://localhost:$PKIMETAL_PORT1/profiles | jq -r '.[] | [.Name, .Source, .Description] | @tsv' | column -t -s $'\t' | less -S
}
