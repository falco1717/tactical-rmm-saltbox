#!/bin/bash
# Exports the Tactical RMM, MeshCentral and RustDesk data to one small, dated archive.
#
# It runs shortly before the nightly Saltbox backup, which copies /opt and takes the
# archive along. The containers keep running. See the README for how to restore.
#
# Usage: trmm-backup [folder of this repository]
set -euo pipefail
umask 077

REPO="${1:-/opt/tacticalrmm/tactical-rmm-saltbox}"
DATA="${TRMM_DATA:-/opt/tactical-rmm}"
RUSTDESK="${TRMM_RUSTDESK:-/opt/rustdesk}"
DEST="${TRMM_BACKUPS:-/opt/tactical-backup}"
POSTGRES="${TRMM_POSTGRES:-trmm-postgres}"
MONGODB="${TRMM_MONGODB:-trmm-mongodb}"
KEEP=14

log() { echo "$(date '+%F %T') $*"; }

mkdir -p "$DEST"
exec 9>"$DEST/.lock"
flock -n 9 || { log "Another backup is still running"; exit 1; }

work=$(mktemp -d "$DEST/.work.XXXXXX")
trap 'code=$?; rm -rf "$work"; [ $code -eq 0 ] || log "FAILED, no backup was saved"' EXIT

# Tactical RMM database
docker exec "$POSTGRES" sh -c 'pg_dump -Fc -U "$POSTGRES_USER" "$POSTGRES_DB"' > "$work/tactical.pgdump"
docker exec -i "$POSTGRES" pg_restore -l < "$work/tactical.pgdump" > "$work/contents"
grep -q 'TABLE DATA public agents_agent ' "$work/contents" ||
    { log "The Tactical RMM export has no agents table"; exit 1; }

# MeshCentral database, with the login MeshCentral itself uses
MONGO_URI=$(python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))["settings"]
print(s.get("mongodb") or s.get("mongoDb") or "")' "$DATA/mesh_data/config.json")
export MONGO_URI
[ -n "$MONGO_URI" ] || { log "No database address in the MeshCentral config.json"; exit 1; }
docker exec -e MONGO_URI "$MONGODB" sh -c 'mongodump --quiet --archive --gzip --uri "$MONGO_URI"' > "$work/meshcentral.mongo.gz"
[ -s "$work/meshcentral.mongo.gz" ] && gzip -t "$work/meshcentral.mongo.gz" || { log "The MeshCentral export is damaged"; exit 1; }

# Keys, certificates and settings. Agent installers are left out, they are downloaded again.
paths=()
for p in "$DATA/mesh_data" "$DATA/tactical_data/certs" "$DATA/tactical_data/tmp/mesh_token" \
    "$DATA/tactical_data/reporting" "$DATA/tactical_data/api/tacticalrmm/local_settings.py" \
    "$RUSTDESK" "$REPO/tactical-rmm/.env" "$REPO/tactical-rmm/docker-compose.yml" \
    "$REPO/tactical-rmm/compose.yaml" "$REPO/tactical-rmm/compose.override.yaml" \
    "$REPO/rustdesk/.env" "$REPO/rustdesk/docker-compose.yml"; do
    [ -e "$p" ] && paths+=("${p#/}")
done
for p in "$DATA/mesh_data/config.json" "$RUSTDESK/id_ed25519" "$REPO/tactical-rmm/.env" "$REPO/rustdesk/.env"; do
    [ -s "$p" ] || { log "Missing file: $p"; exit 1; }
done
# tar returns 1 when a file changed while it was read, which is fine for a running server
tar -czf "$work/files.tar.gz" -C / --exclude='*/signedagents' --exclude='*/agentbuilds' "${paths[@]}" || [ $? -eq 1 ]

name="tactical-$(date +%Y%m%d-%H%M%S).tar"
tar -cf "$DEST/.$name" -C "$work" tactical.pgdump meshcentral.mongo.gz files.tar.gz
mv "$DEST/.$name" "$DEST/$name"

# Keep the newest archives
ls -1 "$DEST"/tactical-*.tar | sort -r | tail -n +$((KEEP + 1)) | xargs -r rm -f --

log "OK $DEST/$name ($(du -h "$DEST/$name" | cut -f1))"
