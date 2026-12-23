#!/bin/bash
# setup-ssl.sh — a Let's Encrypt certificate for <domain> and *.<domain>,
# through DNSimple (see spec/007-setup-ssl.md):
#   1. ask for the domain and the DNSimple API token
#   2. check that sudo works and that <domain> and *.<domain> resolve
#   3. install certbot and its DNSimple plugin
#   4. get one certificate for both names with the DNS-01 challenge
# Safe to run again. It does not touch the cluster: `sudo trulicense -s
# <domain>` installs the certificate and schedules its renewal.
#
# Usage: ./setup-ssl.sh [<domain>]
#   DNSIMPLE_TOKEN  skips the token question
#   EMAIL           address of the Let's Encrypt account (default: none)
set -euo pipefail

fail() { echo "ERROR: $*" >&2; exit 1; }

[ "$#" -le 1 ] || fail "usage: $0 [<domain>]"

DOMAIN="${1:-}"
[ -n "${DOMAIN}" ] || read -r -p "Domain: " DOMAIN
DOMAIN="$(printf '%s' "${DOMAIN}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
label='[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?'
[[ "${DOMAIN}" =~ ^${label}(\.${label})*\.[a-z]{2,63}$ ]] || fail "invalid domain: ${DOMAIN}"

TOKEN="${DNSIMPLE_TOKEN:-}"
if [ -z "${TOKEN}" ]; then
    read -r -s -p "DNSimple token: " TOKEN
    echo
fi
TOKEN="$(printf '%s' "${TOKEN}" | tr -d '[:space:]')"
[[ "${TOKEN}" =~ ^[A-Za-z0-9_-]+$ ]] || fail "invalid DNSimple token"

echo "=== check sudo ==="
sudo true || fail "sudo does not work for $(id -un)"

echo "=== check the DNS ==="
# A random name proves the wildcard, not a record that happens to exist.
for name in "${DOMAIN}" "ssl-check-${RANDOM}${RANDOM}.${DOMAIN}"; do
    addr="$(getent ahosts "${name}" | awk 'NR==1 {print $1}')" || true
    [ -n "${addr}" ] || fail "${name} does not resolve: create the DNS records ${DOMAIN} and *.${DOMAIN} first"
    echo "${name} -> ${addr}"
done

echo "=== install certbot ==="
PACKAGES=(certbot python3-certbot-dns-dnsimple)
if ! dpkg -s "${PACKAGES[@]}" >/dev/null 2>&1; then
    sudo apt-get update -q || fail "apt-get update failed"
    sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -q "${PACKAGES[@]}" \
        || fail "apt-get install failed"
fi

echo "=== get the certificate ==="
# certbot reads the token from here at every renewal. It goes through stdin,
# never the command line.
CREDENTIALS="/etc/letsencrypt/dnsimple/${DOMAIN}.ini"
printf 'dns_dnsimple_token = %s\n' "${TOKEN}" \
    | sudo sh -c 'umask 077; mkdir -p "$(dirname "$1")" && cat >"$1.tmp" && mv -f "$1.tmp" "$1"' sh "${CREDENTIALS}" \
    || fail "cannot write ${CREDENTIALS}"

if [ -n "${EMAIL:-}" ]; then
    ACCOUNT=(-m "${EMAIL}")
else
    ACCOUNT=(--register-unsafely-without-email)
fi
sudo certbot certonly --dns-dnsimple \
    --dns-dnsimple-credentials "${CREDENTIALS}" \
    --dns-dnsimple-propagation-seconds 60 \
    --cert-name "${DOMAIN}" -d "${DOMAIN}" -d "*.${DOMAIN}" \
    "${ACCOUNT[@]}" --agree-tos --non-interactive --keep-until-expiring \
    || fail "certbot could not get the certificate"

cat <<DONE

Certificate for ${DOMAIN} and *.${DOMAIN}:
  /etc/letsencrypt/live/${DOMAIN}/fullchain.pem
  /etc/letsencrypt/live/${DOMAIN}/privkey.pem

Install it in the cluster and schedule its renewal with:
  sudo trulicense -s ${DOMAIN}
DONE
