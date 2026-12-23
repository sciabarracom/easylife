#!/bin/bash
# setup-ssl.sh — HTTPS for a host already published by trulicense, with a
# Let's Encrypt certificate obtained through DNSimple (spec/007-setup-ssl.md):
#   1. ask for the domain and the DNSimple API token
#   2. check that sudo works, that <domain> and *.<domain> resolve and that
#      the trulicense-proxy HTTP ingress publishes <domain>
#   3. install certbot and its DNSimple plugin
#   4. get one certificate for <domain> and *.<domain> (DNS-01 challenge)
#   5. install it in the cluster: a TLS secret and an HTTPS ingress
#   6. schedule with cron the renewal and the reinstall
# Safe to run again.
#
# Usage: ./setup-ssl.sh [<domain>]
#          DNSIMPLE_TOKEN  skips the token question
#          EMAIL           address of the Let's Encrypt account (default: none)
#        setup-ssl.sh --install <domain>
#          as root, steps 5 only: what cron runs after a renewal
set -euo pipefail

NAMESPACE=openserverless
PROXY=trulicense-proxy
# Convention shared with trulicense, whose -reset removes all of it: the secret
# and the ingress are named ${PROXY}-ssl-<domain> and carry the proxy label,
# the cron file is /etc/cron.d/${PROXY}-ssl-<domain, dots as dashes>.
LABEL="app.kubernetes.io/name=${PROXY}"
# The copy of this script that cron runs.
INSTALLED=/usr/local/sbin/trustant-setup-ssl

fail() { echo "ERROR: $*" >&2; exit 1; }

check_domain() {
    local label='[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?'
    [[ "$1" =~ ^${label}(\.${label})*\.[a-z]{2,63}$ ]] || fail "invalid domain: $1"
}

# install_cert <domain>: store the certbot certificate in a TLS secret and
# publish <domain> and *.<domain> over HTTPS. It is a separate ingress, on the
# websecure entrypoint only: the HTTP ingress of trulicense is left as is, so
# http:// keeps working and running trulicense again does not undo this.
install_cert() {
    local domain="$1" live="/etc/letsencrypt/live/$1" name="${PROXY}-ssl-$1"
    [ "$(id -u)" = 0 ] || fail "--install must run as root"
    [ -s "${live}/fullchain.pem" ] && [ -s "${live}/privkey.pem" ] || fail "no certificate in ${live}"

    k3s kubectl -n "${NAMESPACE}" create secret tls "${name}" \
        --cert="${live}/fullchain.pem" --key="${live}/privkey.pem" \
        --dry-run=client -o yaml | k3s kubectl apply -f - \
        || fail "cannot install the certificate"
    k3s kubectl -n "${NAMESPACE}" label --overwrite secret "${name}" "${LABEL}" >/dev/null \
        || fail "cannot label the certificate"

    k3s kubectl apply -f - <<INGRESS || fail "cannot apply the HTTPS ingress"
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: ${name}
  namespace: ${NAMESPACE}
  labels:
    ${LABEL/=/: }
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: websecure
    traefik.ingress.kubernetes.io/router.tls: "true"
    traefik.ingress.kubernetes.io/transport.respondingTimeouts.idleTimeout: "600"
    traefik.ingress.kubernetes.io/transport.respondingTimeouts.readTimeout: "600"
    traefik.ingress.kubernetes.io/transport.respondingTimeouts.writeTimeout: "600"
spec:
  ingressClassName: traefik
  tls:
  - hosts: ["${domain}", "*.${domain}"]
    secretName: ${name}
  rules:
  - host: "${domain}"
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: ${PROXY}
            port:
              number: 80
  - host: "*.${domain}"
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: ${PROXY}
            port:
              number: 80
INGRESS
}

if [ "${1:-}" = "--install" ]; then
    [ "$#" -eq 2 ] || fail "usage: $0 --install <domain>"
    check_domain "$2"
    install_cert "$2"
    exit 0
fi

[ "$#" -le 1 ] || fail "usage: $0 [<domain>]"
SELF="${BASH_SOURCE[0]}"
[ -f "${SELF}" ] || fail "run setup-ssl.sh from a file: cron needs a copy of it"

DOMAIN="${1:-}"
[ -n "${DOMAIN}" ] || read -r -p "Domain: " DOMAIN
DOMAIN="$(printf '%s' "${DOMAIN}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
check_domain "${DOMAIN}"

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

echo "=== check the HTTP ingress ==="
HOSTS="$(sudo k3s kubectl -n "${NAMESPACE}" get ingress "${PROXY}" -o 'jsonpath={.spec.rules[*].host}')" \
    || fail "no ${PROXY} ingress in ${NAMESPACE}: activate the licence with trulicense first"
for name in "${DOMAIN}" "*.${DOMAIN}"; do
    tr ' ' '\n' <<<"${HOSTS}" | grep -qxF -- "${name}" \
        || fail "the ${PROXY} ingress does not publish ${name} (it has: ${HOSTS}): activate its licence with trulicense first"
done
echo "${PROXY} publishes ${DOMAIN} and *.${DOMAIN}"

echo "=== install certbot ==="
PACKAGES=(certbot python3-certbot-dns-dnsimple cron)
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

echo "=== install the certificate in the cluster ==="
sudo install -o root -g root -m 0755 "${SELF}" "${INSTALLED}" || fail "cannot write ${INSTALLED}"
sudo "${INSTALLED}" --install "${DOMAIN}"

echo "=== schedule the renewal ==="
# One file per domain, without dots: cron ignores such names in /etc/cron.d.
# k3s lives in /usr/local/bin, outside cron's default PATH.
CRON="/etc/cron.d/${PROXY}-ssl-${DOMAIN//./-}"
sudo sh -c 'cat >"$1.tmp" && chmod 0644 "$1.tmp" && mv -f "$1.tmp" "$1"' sh "${CRON}" <<CRONTAB || fail "cannot write ${CRON}"
# Generated by setup-ssl.sh: renew the certificate and install it again.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
17 3 * * * root certbot renew --quiet --cert-name ${DOMAIN} && ${INSTALLED} --install ${DOMAIN} >/dev/null
CRONTAB

cat <<DONE

https://${DOMAIN} and https://<app>.${DOMAIN} are served with the certificate in
  /etc/letsencrypt/live/${DOMAIN}
Renewed and installed again every day at 03:17 by ${CRON}
DONE
