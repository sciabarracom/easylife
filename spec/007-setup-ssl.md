# setup-ssl.sh and `trulicense -s <host>`

HTTPS for a licensed host, with a Let's Encrypt wildcard certificate obtained
through DNSimple and installed in the `trulicense-proxy` ingress.

## setup-ssl.sh

`./setup-ssl.sh [<domain>]`, run on the server as a sudoer.

1. ask for the domain (unless given as argument) and the DNSimple API token
   (hidden; `DNSIMPLE_TOKEN` skips the question);
2. check that `sudo` works and that `<domain>` and `*.<domain>` (a random
   name under it) resolve in the DNS;
3. install `certbot` and `python3-certbot-dns-dnsimple` with apt when missing;
4. write the token to `/etc/letsencrypt/dnsimple/<domain>.ini` (root, 0600);
5. get one certificate for `<domain>` and `*.<domain>` with the DNS-01
   challenge (`--cert-name <domain>`, `--keep-until-expiring`); the account is
   registered with `EMAIL` when set, without email otherwise;
6. print the next step: `sudo trulicense -s <domain>`.

Safe to run again. It does not touch the cluster.

## trulicense -s <host>

Non-interactive, so cron can run it.

1. root and cluster checks as for the other modes;
2. `<host>` (a bare name or a URL) must be one of the hosts in the
   `trulicense-proxy` configmap: the licence is activated first;
3. read `/etc/letsencrypt/live/<host>/{fullchain,privkey}.pem`; fail when the
   pair is invalid, expired, or does not cover `<host>` and `*.<host>`;
4. apply the `kubernetes.io/tls` secret `trulicense-tls-<host>`;
5. record the host in the configmap key `tls` and apply the proxy again, now
   with the ingress `trulicense-proxy-tls` (entrypoint `websecure`,
   `spec.tls` with `<host>` and `*.<host>` for every TLS host). The plain
   HTTP ingress is unchanged, so `http://` keeps working. Activating another
   licence keeps the TLS hosts;
6. write `/etc/cron.d/trulicense-ssl`, one line per TLS host, every day:
   `certbot renew --quiet --cert-name <host> && /usr/bin/trulicense -s <host>`.

`-reset` also removes the TLS ingress, the TLS secrets and the cron file.

## Tests

Go unit tests for the manifests with TLS hosts, the certificate check and the
cron file content. `shellcheck` / `bash -n` for the script.
