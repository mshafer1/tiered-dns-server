#!/bin/bash
set -euo pipefail

script_dir=$(dirname "$0")

set -a
source "$script_dir/.env"
set +a

resolvers="${nebula_dns_resolvers:-127.0.0.11:53}"
if [[ "${resolvers}" == ,* ]] || [[ "${resolvers}" == *, ]] || [[ "${resolvers}" == *,,* ]]; then
    echo "nebula_dns_resolvers contains an empty resolver" >&2
    exit 1
fi

IFS=',' read -r -a resolver_list <<< "${resolvers}"
output="$(mktemp compose.override.yml.XXXXXX)"
trap 'rm -f "${output}"' EXIT

{
    echo "services:"
    echo "  nebula-sync:"
    echo "    dns:"
    for resolver in "${resolver_list[@]}"; do
        resolver="${resolver#"${resolver%%[![:space:]]*}"}"
        resolver="${resolver%"${resolver##*[![:space:]]}"}"
        if [ -z "${resolver}" ]; then
            echo "nebula_dns_resolvers contains an empty resolver" >&2
            exit 1
        fi
        if [[ ! "${resolver}" =~ ^[0-9A-Fa-f:.]+$ ]]; then
            echo "Invalid DNS resolver '${resolver}' in nebula_dns_resolvers" >&2
            exit 1
        fi
        printf "      - '%s'\n" "${resolver}"
    done
} > "${output}"

mv "${output}" compose.override.yml
trap - EXIT
