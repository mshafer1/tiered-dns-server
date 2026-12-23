#!/bin/bash -v
set -euo pipefail

on_error() {
    local exit_code=$?
    local file="${BASH_SOURCE[1]:-${BASH_SOURCE[0]}}"
    local line="${BASH_LINENO[0]}"
    local cmd="$BASH_COMMAND"

    echo "Error in ${file}:${line} — '${cmd}' exited with status ${exit_code}" >&2
}

trap 'on_error' ERR

if [ -f .env ]; then
    set -a
    # shellcheck disable=SC1091
    source .env
    set +a
fi

if [[ ! "$ClientNames" =~ ^[A-Za-z0-9_,-]*$ ]]; then
    echo "Invalid client name in '$ClientNames' (allowed: A-Za-z0-9_-,)" >&2
    exit 1
fi

handleError() {
    echo "An error occurred on line $1"
    exit 1
}
trap 'handleError $LINENO' ERR

apt-get update && apt-get install -y curl nano ca-certificates gettext-base

# this needs to be early so that the rest of the setup can use it
bash src/setup_rsnapshot.sh

bash src/install_docker.sh
bash src/setup_ufw.sh
bash src/setup_updates.sh

if [ "${BACKUP_TO_RESTORE:-}" != "" ]; then
    # not quoting because it should be two args, the backup name and the snapshot index, separated by a space
    bash /usr/local/bin/restore-backup ${BACKUP_TO_RESTORE}  || exit $?
fi

OS_NAME=$(cat /etc/os-release | grep ^NAME=)
if [ "$OS_NAME" == "NAME=\"Ubuntu\"" ]; then
    bash src/ubuntu__configure_system_dns.sh  || exit $?
fi

SYNC_TO_FAIL_OVER_SERVER="${SYNC_TO_FAIL_OVER_SERVER:-}"
SYNC_TO_FAIL_OVER_SERVER_PASS="${SYNC_TO_FAIL_OVER_SERVER_PASS:-}"
PIHOLE_API_PASS="${PIHOLE_API_PASS:-}"
NEBULA_SYNC_PRIMARY_URL="http://pihole"
NEBULA_SYNC_REPLICA_URL=""
COMPOSE_PROFILES=""

if [ -n "${SYNC_TO_FAIL_OVER_SERVER}" ]; then
    if [[ "${SYNC_TO_FAIL_OVER_SERVER}" == http://* ]] || [[ "${SYNC_TO_FAIL_OVER_SERVER}" == https://* ]]; then
        NEBULA_SYNC_REPLICA_URL="${SYNC_TO_FAIL_OVER_SERVER}"
    else
        NEBULA_SYNC_REPLICA_URL="http://${SYNC_TO_FAIL_OVER_SERVER}"
    fi
    NEBULA_SYNC_REPLICA_URL="${NEBULA_SYNC_REPLICA_URL%/}"

    if [ -z "${PIHOLE_API_PASS}" ] || [ -z "${SYNC_TO_FAIL_OVER_SERVER_PASS}" ]; then
        echo "SYNC_TO_FAIL_OVER_SERVER is set, but PIHOLE_API_PASS or SYNC_TO_FAIL_OVER_SERVER_PASS is missing; skipping nebula-sync" >&2
    else
        COMPOSE_PROFILES="nebula-sync"
    fi
fi

export PIHOLE_API_PASS
export SYNC_TO_FAIL_OVER_SERVER_PASS
export NEBULA_SYNC_PRIMARY_URL
export NEBULA_SYNC_REPLICA_URL

pushd src
cat > .env <<EOF
EXTERNAL_NETWORK_INTERFACE=${EXTERNAL_NETWORK_INTERFACE:-}
HTTP_PREFIX=${HTTP_PREFIX:-}
BIND_IP=${BIND_IP:-127.0.0.1}
BIND_PORT=${BIND_PORT:-53}
PIHOLE_WEBPASSWORD=${PIHOLE_WEBPASSWORD}
TZ=${TZ:-UTC}
UPSTREAM_DNS=${UPSTREAM_DNS:-cloudflare-family}
FQDN=${FQDN:-router.lan}
SYNC_TO_FAIL_OVER_SERVER=${SYNC_TO_FAIL_OVER_SERVER}
SYNC_TO_FAIL_OVER_SERVER_PASS=${SYNC_TO_FAIL_OVER_SERVER_PASS}
PIHOLE_API_PASS=${PIHOLE_API_PASS}
nebula_dns_resolvers=${nebula_dns_resolvers:-127.0.0.11:53}
COMPOSE_PROFILES=${COMPOSE_PROFILES}
EOF
mkdir -p rendered_config
envsubst '${NEBULA_SYNC_PRIMARY_URL} ${PIHOLE_API_PASS} ${NEBULA_SYNC_REPLICA_URL} ${SYNC_TO_FAIL_OVER_SERVER_PASS}' \
    < templates/nebula-sync.env \
    > rendered_config/nebula-sync.env
bash render_nebula_dns_override.sh
docker compose pull
(docker compose up -d || true)
echo "got to line after docker compose up"
popd

FQDN="${FQDN:-}" # Default to empty string if FQDN is not set

echo "FQDN is set to '${FQDN}'"

if [ -z "${FQDN}" ] || [[ "${FQDN}" != *.* ]]; then
    # no dot in FQDN
    echo "FQDN is not set (or not set to a domain), skipping TLS setup"
elif [[ "${FQDN}" == *.lan ]]; then
    echo "FQDN is a local domain (*.lan), skipping TLS setup"
else
    bash src/setup_tls_termination.sh  || exit $?
fi
