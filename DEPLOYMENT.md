# Deployment

This guide deploys two Ubuntu/Debian Pi-hole v6 servers:

- **Primary**: the source of DNS configuration, local records, block lists, domain lists,
  and group assignments.
- **Secondary**: the failover replica that receives the synchronization.

The primary connects to the secondary by private IP address. The examples use HTTP;
use HTTPS instead if the secondary's Pi-hole endpoint has a valid trusted certificate.
The stack installer must be run with root privileges and installs Docker.

## Prerequisites

On both hosts:

- A fresh Ubuntu/Debian installation
- A stable hostname and private IP address
- Root access through SSH
- Outbound access to GitHub, Docker Hub, and the Ubuntu package repositories
- A static IP or DHCP reservation

Decide these values before starting:

| Variable | Example | Purpose |
| --- | --- | --- |
| Primary IP | `192.168.10.11` | Identifies the source server |
| Secondary IP | `192.168.10.12` | `SYNC_TO_FAIL_OVER_SERVER` |
| Primary web password | A unique, strong password | Initial Pi-hole administration password |
| Secondary web password | A different strong password | Initial failover administration password |
| Pi-hole HTTP port | `80` or `1080` | Host port exposed for the secondary API |

Do not expose the secondary Pi-hole web interface to the public internet. Restrict access
with the firewall or a private network.

## 1. Clone the repository

Perform these commands on both the primary and secondary:

```bash
sudo apt-get update
sudo apt-get install -y git
sudo git clone https://github.com/mshafer1/tiered-dns-server.git /opt/tiered-dns-server
cd /opt/tiered-dns-server
```

If the repository already exists, use `git pull` instead of cloning it again.

## 2. Configure the primary

Create `/opt/tiered-dns-server/.env` on the primary:

```bash
sudo install -m 600 /dev/null /opt/tiered-dns-server/.env
sudoedit /opt/tiered-dns-server/.env
```

Add the initial primary settings. `ClientNames` is currently required by `setup.sh` and
may be empty. Leave synchronization disabled for this first run.

```dotenv
ClientNames=
PIHOLE_WEBPASSWORD='replace-with-a-long-unique-password'
TZ=UTC
UPSTREAM_DNS=cloudflare-family
FQDN=primary.example.lan
SYNC_TO_FAIL_OVER_SERVER=
SYNC_TO_FAIL_OVER_SERVER_PASS=
PIHOLE_API_PASS=
nebula_dns_resolvers=127.0.0.11:53
```

Protect and install:

```bash
sudo chmod 600 /opt/tiered-dns-server/.env
cd /opt/tiered-dns-server
sudo bash setup.sh
```

The setup script reads this root `.env`, installs Docker, and generates the operational
`src/.env` file. Confirm the primary is running:

```bash
cd /opt/tiered-dns-server/src
sudo docker compose ps
sudo docker logs pihole
```

## 3. Configure the secondary

Create `/opt/tiered-dns-server/.env` on the secondary:

```bash
sudo install -m 600 /dev/null /opt/tiered-dns-server/.env
sudoedit /opt/tiered-dns-server/.env
```

Add the initial settings. Keep synchronization disabled on the secondary so it does not
attempt to sync elsewhere.

```dotenv
ClientNames=
PIHOLE_WEBPASSWORD='replace-with-a-different-long-password'
TZ=UTC
UPSTREAM_DNS=cloudflare-family
FQDN=secondary.example.lan
SYNC_TO_FAIL_OVER_SERVER=
SYNC_TO_FAIL_OVER_SERVER_PASS=
PIHOLE_API_PASS=
nebula_dns_resolvers=127.0.0.11:53
```

The secondary API must be reachable from the primary. The default Compose mapping exposes
the web interface only on `127.0.0.1:80`, which is not reachable from another host. Choose
one of these approaches:

- Preferred for a private network: set `HTTP_PREFIX=10` so Docker publishes host port
  `1080` to Pi-hole. Restrict port 1080 to the primary IP with the firewall.
- Alternatively, use a reverse proxy with HTTPS and a valid certificate.

For the preferred port-prefix approach, add this to the secondary's `.env`:

```dotenv
HTTP_PREFIX=10
```

Then install and verify:

```bash
sudo chmod 600 /opt/tiered-dns-server/.env
cd /opt/tiered-dns-server
sudo bash setup.sh
sudo ufw allow from 192.168.10.11 to any port 1080 proto tcp comment 'nebula-sync from primary'

cd src
sudo docker compose ps
curl --fail http://127.0.0.1:1080/api/info/client
```

Replace `1080` with the port selected for your deployment. The `curl` command should return
Pi-hole API information rather than a connection error.

## 4. Create an app password on each Pi-hole

Install `jq` on each host:

```bash
sudo apt-get install -y jq
```

The following commands authenticate with the web password, ask Pi-hole v6 to create an
app password, and activate its hash. Run them first on the primary, changing `PIHOLE_URL`
to the primary's local Pi-hole URL, and save the printed plaintext app password in a
password manager.

```bash
sudo -i
cd /opt/tiered-dns-server
chmod 600 .env
set -a
. ./.env
set +a

PIHOLE_URL=http://127.0.0.1:80
AUTH_RESPONSE="$(
  curl --fail-with-body --silent --show-error \
    -X POST "${PIHOLE_URL}/api/auth" \
    -H 'Content-Type: application/json' \
    --data-binary "{\"password\":\"${PIHOLE_WEBPASSWORD}\"}"
)"
SESSION_SID="$(printf '%s' "${AUTH_RESPONSE}" | jq -r '.session.sid // empty')"
test -n "${SESSION_SID}"

APP_RESPONSE="$(
  curl --fail-with-body --silent --show-error \
    -X GET "${PIHOLE_URL}/api/auth/app" \
    -H 'Content-Type: application/json' \
    -H "sid: ${SESSION_SID}"
)"
APP_PASSWORD="$(printf '%s' "${APP_RESPONSE}" | jq -r '.app.password // empty')"
APP_PASSWORD_HASH="$(printf '%s' "${APP_RESPONSE}" | jq -r '.app.hash // empty')"
test -n "${APP_PASSWORD}"
test -n "${APP_PASSWORD_HASH}"

curl --fail-with-body --silent --show-error \
  -X PATCH "${PIHOLE_URL}/api/config/webserver/api/app_pwhash" \
  -H 'Content-Type: application/json' \
  -H "sid: ${SESSION_SID}" \
  --data-binary "{\"config\":{\"webserver\":{\"api\":{\"app_pwhash\":\"${APP_PASSWORD_HASH}\"}}}}"

printf '\nSave this app password now:\n%s\n' "${APP_PASSWORD}"
unset AUTH_RESPONSE APP_RESPONSE APP_PASSWORD_HASH
```

For the primary, store this plaintext value as `PIHOLE_API_PASS` in the primary's
`src/.env` later. It authenticates nebula-sync to the source Pi-hole.

Pi-hole returns a new plaintext app password only when it is created. If it is lost,
generate a new one and activate its new hash.

Repeat the same commands on the secondary, using its local URL. If `HTTP_PREFIX=10` was
used, set `PIHOLE_URL=http://127.0.0.1:1080` instead of port 80. Save the printed secondary
app password for the next step.

### Allow the secondary app password to change configuration

Nebula-sync must write synchronized records and lists to the replica. While still on the
secondary and while `PIHOLE_URL` and `SESSION_SID` from the commands above are available,
enable `app_sudo`:

```bash
curl --fail-with-body --silent --show-error \
  -X PATCH "${PIHOLE_URL}/api/config/webserver/api/app_sudo" \
  -H 'Content-Type: application/json' \
  -H "sid: ${SESSION_SID}" \
  --data-binary '{"config":{"webserver":{"api":{"app_sudo":true}}}}'
```

If the authenticated session has expired, repeat the `/api/auth` command to obtain a new
`SESSION_SID`. Do not enable `app_sudo` on a Pi-hole app password exposed to untrusted
networks.

When finished, clear the generated plaintext from the shell:

```bash
unset APP_PASSWORD SESSION_SID
```

## 5. Store the app passwords and enable sync on the primary

Return to the primary and open its operational environment:

```bash
sudo -i
${EDITOR:-nano} /opt/tiered-dns-server/src/.env
chmod 600 /opt/tiered-dns-server/src/.env
```

Set or replace these lines:

```dotenv
SYNC_TO_FAIL_OVER_SERVER=http://192.168.10.12:1080
SYNC_TO_FAIL_OVER_SERVER_PASS='secondary-app-password'
PIHOLE_API_PASS='primary-app-password'
nebula_dns_resolvers=127.0.0.11:53
COMPOSE_PROFILES=nebula-sync
```

Use the secondary's IP address and exposed host port. A bare IP is accepted and defaults
to `http://` port 80. For HTTPS, provide the complete URL, for example
`https://192.168.10.12`; the certificate must be valid for the IP or hostname. This stack
does not currently enable nebula-sync's insecure TLS verification option.

`nebula_dns_resolvers` sets the nebula-sync container's DNS resolver. The default is
`127.0.0.11:53`. Supply a comma-separated list such as `192.168.10.1,1.1.1.1` to provide
multiple reachable resolvers if the hostname in `SYNC_TO_FAIL_OVER_SERVER` does not
resolve from the container.

Keep secrets out of shell history, screenshots, tickets, and Git. `/opt/tiered-dns-server/.env`
and `/opt/tiered-dns-server/src/.env` should both be owned by root and mode `600`.

Render the nebula-sync environment and start the profiled service:

```bash
cd /opt/tiered-dns-server/src
set -a
. ./.env
set +a

export NEBULA_SYNC_PRIMARY_URL=http://pihole
if [[ "${SYNC_TO_FAIL_OVER_SERVER}" == http://* ]] \
  || [[ "${SYNC_TO_FAIL_OVER_SERVER}" == https://* ]]; then
  export NEBULA_SYNC_REPLICA_URL="${SYNC_TO_FAIL_OVER_SERVER%/}"
else
  export NEBULA_SYNC_REPLICA_URL="http://${SYNC_TO_FAIL_OVER_SERVER%/}"
fi

mkdir -p rendered_config
envsubst \
  '${NEBULA_SYNC_PRIMARY_URL} ${PIHOLE_API_PASS} ${NEBULA_SYNC_REPLICA_URL} ${SYNC_TO_FAIL_OVER_SERVER_PASS}' \
  < templates/nebula-sync.env \
  > rendered_config/nebula-sync.env
chmod 600 rendered_config/nebula-sync.env
bash render_nebula_dns_override.sh

docker compose pull nebula-sync
docker compose up -d nebula-sync
```

These commands modify the operational `src/.env`. If `setup.sh` is run again, it regenerates
that file from the repository-root `.env`; add the same `SYNC_TO_FAIL_OVER_SERVER`,
`SYNC_TO_FAIL_OVER_SERVER_PASS`, and `PIHOLE_API_PASS` values to the root `.env` before
rerunning setup. Preserve `nebula_dns_resolvers` there as well when a non-default resolver
is required.

## 6. Verify synchronization

Check the service and logs:

```bash
cd /opt/tiered-dns-server/src
sudo docker compose ps nebula-sync
sudo docker logs --tail 100 nebula-sync
```

A successful run should authenticate to both Pi-holes and selectively synchronize:

- DNS configuration
- Local DNS records
- Block lists
- Block-list group assignments
- Domain lists
- Domain-list group assignments

It does not perform a full Teleporter sync, run gravity, or synchronize DHCP, NTP,
resolver, database, miscellaneous/debug settings, clients, leases, or general groups.
The configured schedule runs at minute 15 of every hour.

To trigger an immediate restart after changing the configuration:

```bash
sudo docker compose restart nebula-sync
```

## Troubleshooting

### The primary cannot reach the secondary

From the primary, test the private-IP endpoint:

```bash
curl --verbose --fail \
  http://192.168.10.12:1080/api/info/client
```

Check routing, host firewalls, Docker port publishing, and the secondary's `HTTP_PREFIX`.
Also verify that only the intended primary IP is allowed through the firewall.

### Authentication fails

Confirm that `PIHOLE_API_PASS` contains the primary app password and
`SYNC_TO_FAIL_OVER_SERVER_PASS` contains the secondary app password. Do not swap them.
App passwords are different from their hashed values; use the plaintext value printed
when the app password was created.

If a password was lost or regenerated, update both the active app hash on the corresponding
Pi-hole and the relevant value on the primary, then render the template and recreate
nebula-sync:

```bash
sudo -i
cd /opt/tiered-dns-server/src
set -a
. ./.env
set +a
export NEBULA_SYNC_PRIMARY_URL=http://pihole
if [[ "${SYNC_TO_FAIL_OVER_SERVER}" == http://* ]] \
  || [[ "${SYNC_TO_FAIL_OVER_SERVER}" == https://* ]]; then
  export NEBULA_SYNC_REPLICA_URL="${SYNC_TO_FAIL_OVER_SERVER%/}"
else
  export NEBULA_SYNC_REPLICA_URL="http://${SYNC_TO_FAIL_OVER_SERVER%/}"
fi

envsubst \
  '${NEBULA_SYNC_PRIMARY_URL} ${PIHOLE_API_PASS} ${NEBULA_SYNC_REPLICA_URL} ${SYNC_TO_FAIL_OVER_SERVER_PASS}' \
  < templates/nebula-sync.env \
  > rendered_config/nebula-sync.env
chmod 600 rendered_config/nebula-sync.env
  bash render_nebula_dns_override.sh
docker compose up -d --force-recreate nebula-sync
```

### HTTPS fails

Use `SYNC_TO_FAIL_OVER_SERVER=https://hostname-or-ip` only when the replica presents a
certificate trusted by the nebula-sync container and valid for that exact hostname or IP.
Otherwise, use HTTP over an isolated private network.
