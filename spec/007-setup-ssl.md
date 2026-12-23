# setup-ssl.sh

HTTPS for a host already published by `trulicense`, with a Let's Encrypt
wildcard certificate obtained through DNSimple. Everything is in
`setup-ssl.sh`; `trulicense` only learns to remove it with `-reset`.

`./setup-ssl.sh [<domain>]`, run on the server as a sudoer.

1. ask for the domain (unless given as argument) and the DNSimple API token
   (hidden; `DNSIMPLE_TOKEN` skips the question);
2. check that `sudo` works, that `<domain>` and `*.<domain>` (a random name
   under it) resolve in the DNS, and that the `trulicense-proxy` HTTP ingress
   in `openserverless` (`sudo k3s kubectl`) publishes both: the licence is
   activated first;
3. install `certbot`, `python3-certbot-dns-dnsimple` and `cron` with apt when
   missing;
4. write the token to `/etc/letsencrypt/dnsimple/<domain>.ini` (root, 0600)
   and get one certificate for `<domain>` and `*.<domain>` with the DNS-01
   challenge (`--cert-name <domain>`, `--keep-until-expiring`); the account is
   registered with `EMAIL` when set, without email otherwise;
5. copy itself to `/usr/local/sbin/trustant-setup-ssl` and run it as root
   with `--install <domain>`, which applies in `openserverless`:
   - the `kubernetes.io/tls` secret `trulicense-proxy-ssl-<domain>`;
   - the ingress `trulicense-proxy-ssl-<domain>`: `<domain>` and `*.<domain>` to
     the `trulicense-proxy` service, entrypoint `websecure`, with that secret.
     The HTTP ingress is left as is, so `http://` keeps working and running
     `trulicense` again does not undo HTTPS;
6. write `/etc/cron.d/trulicense-proxy-ssl-<domain, dots as dashes>`: every day
   `certbot renew --quiet --cert-name <domain> && trustant-setup-ssl --install <domain>`.

Safe to run again.

## Convention and `trulicense -reset`

Secret and ingress are named `trulicense-proxy-ssl-<domain>` and carry the
proxy label `app.kubernetes.io/name=trulicense-proxy`; the cron file is
`/etc/cron.d/trulicense-proxy-ssl-<domain, dots as dashes>`.
`trulicense -reset` deletes every ingress and secret with that label and
every `/etc/cron.d/trulicense-proxy-ssl-*` file (cron would otherwise
install the certificate again).

## Tests

`bash -n`, `go test`; the YAML of the ingress is parsed. Not exercised on a real server.
