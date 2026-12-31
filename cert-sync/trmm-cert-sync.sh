#!/bin/bash
# Copies the current certificate for a domain from Traefik's acme.json into Tactical RMM.
# If nginx is running it is reloaded, and MeshCentral is restarted when the certificate changed.
#
# Usage: trmm-cert-sync yourdomain.com
#
# CERT_PUB_KEY and CERT_PRIV_KEY must stay blank in tactical-rmm/.env. When they are set,
# nginx writes them over these files every time it starts, which brings an old certificate back.
set -uo pipefail

DOMAIN="${1:-}"
ACME="${ACME:-/opt/traefik/acme.json}"
CERT_DIR="${CERT_DIR:-/opt/tactical-rmm/tactical_data/certs}"
OWNER="${OWNER:-1000:1000}"

log() { echo "$(date '+%F %T') $*"; }
fail() { log "ERROR $*"; exit 1; }
serial() { openssl x509 -noout -serial 2>/dev/null; }

served() {
    local ip
    ip=$(docker inspect trmm-nginx --format '{{range .NetworkSettings.Networks}}{{println .IPAddress}}{{end}}' 2>/dev/null | grep -m1 .)
    [ -n "$ip" ] || return 0
    echo | timeout 10 openssl s_client -connect "$ip:4443" -servername "rmm.$DOMAIN" 2>/dev/null | serial
}

[ -n "$DOMAIN" ] || fail "usage: $0 yourdomain.com"
[ -r "$ACME" ] || fail "cannot read $ACME"

umask 077
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Every certificate for the domain, whatever the certificate resolver is called.
python3 -I - "$ACME" "$DOMAIN" "$tmp" <<'PY' || fail "could not read certificates from $ACME"
import base64, json, os, sys
acme, domain, out = sys.argv[1:]
n = 0
with open(acme) as f:
    resolvers = json.load(f)
for resolver in resolvers.values():
    for cert in (resolver or {}).get("Certificates") or []:
        names = cert.get("domain") or {}
        # The wildcard is needed: the certificate has to cover rmm., api. and mesh.
        if names.get("main") != domain or "*." + domain not in (names.get("sans") or []):
            continue
        for kind, field in (("crt", "certificate"), ("key", "key")):
            with open(os.path.join(out, f"{n}.{kind}"), "wb") as f:
                f.write(base64.b64decode(cert[field]))
        n += 1
PY

# Use the valid one that lasts longest.
best="" best_end=0
for crt in "$tmp"/*.crt; do
    [ -e "$crt" ] || continue
    key="${crt%.crt}.key"
    pub=$(openssl x509 -noout -pubkey -in "$crt" 2>/dev/null)
    [ -n "$pub" ] && [ "$pub" = "$(openssl pkey -pubout -in "$key" 2>/dev/null)" ] || continue
    openssl x509 -noout -checkend 0 -in "$crt" >/dev/null 2>&1 || continue
    end=$(date -d "$(openssl x509 -noout -enddate -in "$crt" | cut -d= -f2)" +%s)
    if [ "$end" -gt "$best_end" ]; then best="${crt%.crt}" best_end=$end; fi
done
[ -n "$best" ] || fail "no valid certificate for $DOMAIN and *.$DOMAIN in $ACME, kept the current one"

if [ ! -d "$CERT_DIR" ]; then
    # First install: the containers run as this user and have to get into these folders.
    (umask 022; mkdir -p "$CERT_DIR") && chown "$OWNER" "$(dirname "$CERT_DIR")" "$CERT_DIR"
fi
install -m 644 "$best.crt" "$CERT_DIR/fullchain.pem.new" &&
    install -m 600 "$best.key" "$CERT_DIR/privkey.pem.new" &&
    chown "$OWNER" "$CERT_DIR/fullchain.pem.new" "$CERT_DIR/privkey.pem.new" &&
    mv -f "$CERT_DIR/privkey.pem.new" "$CERT_DIR/privkey.pem" &&
    mv -f "$CERT_DIR/fullchain.pem.new" "$CERT_DIR/fullchain.pem" || fail "could not write to $CERT_DIR"

new=$(serial < "$CERT_DIR/fullchain.pem")
until_date=$(openssl x509 -noout -enddate -in "$CERT_DIR/fullchain.pem" | cut -d= -f2)

if [ "$(docker inspect trmm-nginx --format '{{.State.Running}}' 2>/dev/null)" != "true" ]; then
    log "OK certificate saved, valid until $until_date (nginx is not running)"
    exit 0
fi
if [ "$(served)" = "$new" ]; then
    log "OK already current, valid until $until_date"
    exit 0
fi
docker exec trmm-nginx nginx -s reload >/dev/null 2>&1
sleep 3
[ "$(served)" = "$new" ] || fail "nginx is not using the new certificate"
docker restart trmm-meshcentral >/dev/null 2>&1
log "UPDATED nginx is using the new certificate, valid until $until_date"
