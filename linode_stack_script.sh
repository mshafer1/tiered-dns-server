#!/bin/bash
#
# <UDF name="hostname" label="Hostname" example="Enter the hostname for your Linode (e.g., bluesky)">
# <UDF name="ClientNames" label="Client Names" example="laptop,phone,tablet" description="Comma-separated list of client names to provision." />
# <UDF name="WIREGUARD_PORT" label="Server Port" example="51820" description="Port for the WireGuard server to listen on." />
# <UDF name="BackupLocation" label="Backup Location" default="/mnt/long-term" example="/mnt/long-term" description="Location to store WireGuard backup files." />
# <UDF name="HTTP_PREFIX" label="HTTP Prefix" default="" example="10" description="HTTP port prefix for the web server. (e.g., 10 for ports 1080 and 10443)" />
# <UDF name="PIHOLE_WEBPASSWORD" label="Pi-hole Web Password" example="your-actually-long-password" description="Password for the Pi-hole web interface." />
# <UDF name="UPSTREAM_DNS" label="Upstream DNS" default="cloudflare-family" example="cloudflare-family" description="Upstream DNS server for Pi-hole. Options: see dnscrypt-proxy list: https://github.com/DNSCrypt/dnscrypt-resolvers/blob/master/v3/public-resolvers.md" />
# <UDF name="SYNC_TO_FAIL_OVER_SERVER" label="Failover Pi-hole host" default="" example="pihole-backup.example.com" description="Optional hostname, IP, or URL to receive this instance's Pi-hole configuration." />
# <UDF name="SYNC_TO_FAIL_OVER_SERVER_PASS" label="Failover Pi-hole API password" default="" example="failover-app-password" description="API password for the failover Pi-hole. Required when SYNC_TO_FAIL_OVER_SERVER is set." />
# <UDF name="PIHOLE_API_PASS" label="Local Pi-hole API password" default="" example="local-app-password" description="API password for this instance. Required when SYNC_TO_FAIL_OVER_SERVER is set." />
# <UDF name="nebula_dns_resolvers" label="Nebula DNS resolvers" default="127.0.0.11:53" example="192.168.10.1,1.1.1.1" description="Comma-separated DNS resolver IPs used by the nebula-sync container." />
# <UDF name="TZ" label="Timezone" default="UTC" example="America/New_York" description="Timezone for the server." />
# <UDF name="TLS_RESETUP_FORCE" label="Force TLS Setup" default="" example="true" description="Force re-setup of TLS config and certificates." />
# <UDF name="ACME_DNS_USE_MTLS" label="Use mTLS for acme-dns" default="true" example="true" description="Use mutual TLS for acme-dns authentication." />

# Exit on error, and log output to /var/log/stackscript.log
set -euo pipefail
trap 'echo "Error occurred on line $LINENO"; exit 1' ERR
exec > >(tee -i /var/log/stackscript.log) 2>&1

_server_public_ip=$(curl -s https://api.ipify.org/)
server_public_ip=${IP_ADDR:-$_server_public_ip}


packages_to_install="apt-transport-https ca-certificates curl figlet git"
. <ssinclude StackScriptID="1">
system_update
system_install_package ${packages_to_install}
ufw_install

# region, do it by hand??
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get upgrade -y
apt-get install --no-install-recommends -y ${packages_to_install}
# endregion

# region setup networking
hostnamectl set-hostname "$hostname"
figlet "Welcome to $hostname !"
FQDN="${FQDN:-$hostname}"
echo "$server_public_ip $FQDN $hostname" >> /etc/hosts
# endregion

# region generate SSH key
ssh-keygen -t ed25519 -C root@$hostname -q -N "" -f /root/.ssh/id_ed25519
echo "SSH pub key is"
cat /root/.ssh/id_ed25519.pub
eval "$(ssh-agent -s)"
ssh-add /root/.ssh/id_ed25519
# endregion


# ================================================================
# Download and install app
# ================================================================
mkdir -p /app/tiered-dns-server
pushd /app/tiered-dns-server
git clone https://github.com/mshafer1/tiered-dns-server.git .
git checkout ${GIT_BRANCH:-main}



cat <<EOF > .env
PIHOLE_WEBPASSWORD='${PIHOLE_WEBPASSWORD}'
WIREGUARD_PORT=${WIREGUARD_PORT}
HTTP_PREFIX=${HTTP_PREFIX}
UPSTREAM_DNS=${UPSTREAM_DNS:-cloudflare-family}
SYNC_TO_FAIL_OVER_SERVER=${SYNC_TO_FAIL_OVER_SERVER:-}
SYNC_TO_FAIL_OVER_SERVER_PASS=${SYNC_TO_FAIL_OVER_SERVER_PASS:-}
PIHOLE_API_PASS=${PIHOLE_API_PASS:-}
nebula_dns_resolvers=${nebula_dns_resolvers:-127.0.0.11:53}
TZ=${TZ:-UTC}
EOF


bash setup.sh

figlet success
