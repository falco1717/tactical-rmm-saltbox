#!/bin/bash
# Updates Tactical RMM to the newest release, or goes back to how it was before an update.
#
#   tactical_update            update to the newest release
#   tactical_update 1.6.1      update to this release
#   tactical_update --check    only test the sites and containers
#   tactical_update --undo     go back to before the last update, including the databases
#
# Nothing is stopped until the backup is saved, the new files fit together with
# compose.override.yaml and the new images are downloaded.
set -euo pipefail
umask 077

DIR="${TACTICAL_DIR:-/opt/tacticalrmm/tactical-rmm-saltbox/tactical-rmm}"
DATA="${TRMM_DATA:-/opt/tactical-rmm}"
BACKUPS="${TRMM_BACKUPS:-/opt/tactical-backup}"
TRAEFIK_IP="${TRAEFIK_IP:-127.0.0.1}"
WAIT="${TACTICAL_WAIT:-600}"
UPSTREAM="https://raw.githubusercontent.com/amidaware/tacticalrmm"
OURS="${TACTICAL_REPO:-https://raw.githubusercontent.com/falco1717/tactical-rmm-saltbox/main}"

say() { echo "== $*"; }
die() { echo "STOPPED: $*" >&2; exit 1; }
setting() { sed -n "s/^$1=//p" .env | tail -1 | tr -d "\r\"'"; }

[ "$(id -u)" = 0 ] || exec sudo -- "$0" "$@"
cd "$DIR" || die "$DIR does not exist"
[ -s .env ] || die "$DIR/.env is missing"
exec 9>"$DIR/.update.lock"
flock -n 9 || die "another update is running"

APP_HOST=$(setting APP_HOST) API_HOST=$(setting API_HOST) MESH_HOST=$(setting MESH_HOST)

running_version() {
    docker compose exec -T tactical-backend sed -n 's/^TRMM_VERSION = "\(.*\)"/\1/p' \
        /opt/tactical/api/tacticalrmm/settings.py 2>/dev/null </dev/null | tr -d '\r'
}

# Prints what is not ready yet, and nothing when everything works
problems() {
    local service id state code url
    for service in $(docker compose config --services 2>/dev/null); do
        id=$(docker compose ps -aq "$service" 2>/dev/null | head -1)
        state=$(docker inspect "$id" --format '{{.State.Status}} {{.State.ExitCode}}' 2>/dev/null || echo missing)
        case "$service:$state" in
            tactical-init:"exited 0") ;;
            tactical-init:*) echo "$service is $state" ;;
            *:running*) ;;
            *) echo "$service is $state" ;;
        esac
    done
    for url in "$APP_HOST/" "$API_HOST/" "$MESH_HOST/"; do
        code=$(curl -s -m 10 -o /dev/null -w '%{http_code}' --resolve "${url%%/*}:443:$TRAEFIK_IP" "https://$url" || true)
        [ "$code" = 200 ] || echo "https://$url answers $code"
    done
    # The connection the agents use
    code=$(curl -s -m 4 --http1.1 -o /dev/null -w '%{http_code}' --resolve "$API_HOST:443:$TRAEFIK_IP" \
        -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
        -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' "https://$API_HOST/natsws" || true)
    [ "$code" = 101 ] || echo "the agent connection answers $code"
}

wait_until_ready() {
    local end=$((SECONDS + WAIT)) left
    say "Waiting until everything works (up to $((WAIT / 60)) minutes)"
    while :; do
        left=$(problems)
        [ -n "$left" ] || return 0
        [ $SECONDS -lt $end ] || { echo "$left"; return 1; }
        sleep 5
    done
}

# Docker can fail to stop a container while the disk is busy, for example during a backup.
# The files are still the old ones here, so the same version can start again.
stop_everything() {
    local try
    for try in 1 2 3 4; do
        docker compose down && return 0
        say "Docker could not stop everything (attempt $try), trying again in 20 seconds"
        sleep 20
    done
    docker compose up -d || true
    die "Docker could not stop every container, so the old version was started again. Try later, when the disk is less busy"
}

undo() {
    local saved archive db_user
    saved=$(ls -1d previous/*/ 2>/dev/null | sort | tail -1)
    [ -n "$saved" ] || die "there is no earlier update to go back to"
    archive=$(cat "$saved/archive")
    [ -s "$archive" ] || die "the backup $archive is gone"
    echo "This goes back to $(cat "$saved/version") with the databases from $(basename "$archive")."
    echo "Everything that changed in Tactical RMM and MeshCentral since then is lost."
    if [ "${1:-}" != --yes ]; then
        read -r -p "Type yes to continue: " answer
        [ "$answer" = yes ] || die "nothing was changed"
    fi
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    tar -xf "$archive" -C "$work" tactical.pgdump meshcentral.mongo.gz
    stop_everything
    trap 'echo "STOPPED halfway. Run tactical_update --undo again" >&2' ERR
    rm -f compose.yaml compose.override.yaml docker-compose.yml
    cp -a "$saved/files/." .
    docker compose up -d tactical-postgres tactical-mongodb
    db_user=$(setting POSTGRES_USER)
    for _ in $(seq 60); do
        docker compose exec -T tactical-postgres pg_isready -q -h 127.0.0.1 </dev/null &&
            docker compose exec -T tactical-mongodb mongo --quiet --eval 'db.version()' >/dev/null 2>&1 </dev/null && break
        sleep 1
    done
    docker compose exec -T tactical-postgres dropdb -U "$db_user" --if-exists tacticalrmm </dev/null
    docker compose exec -T tactical-postgres createdb -U "$db_user" tacticalrmm </dev/null
    docker compose exec -T tactical-postgres pg_restore --exit-on-error -U "$db_user" -d tacticalrmm < "$work/tactical.pgdump"
    MONGO_URI=$(python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))["settings"]
print(s.get("mongodb") or s.get("mongoDb"))' "$DATA/mesh_data/config.json")
    export MONGO_URI
    docker compose exec -T -e MONGO_URI tactical-mongodb sh -c \
        'mongorestore --quiet --archive --gzip --drop --nsExclude "admin.*" --uri "$MONGO_URI"' < "$work/meshcentral.mongo.gz"
    docker compose up -d
    wait_until_ready || die "the old version is back, but not everything works yet. See the list above"
    trap - ERR
    mkdir -p undone && mv "${saved%/}" undone/
    say "Back on $(running_version)"
}

case "${1:-}" in
    --check)
        left=$(problems)
        [ -z "$left" ] || { echo "$left"; exit 1; }
        say "Everything works, version $(running_version)"
        exit 0 ;;
    --undo) undo "${2:-}"; exit 0 ;;
    -*) die "unknown option $1" ;;
esac

# Which version
new="${1:-}"
if [ -z "$new" ]; then
    new=$(curl -fsSL -m 20 https://api.github.com/repos/amidaware/tacticalrmm/releases/latest |
        python3 -I -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])') || die "could not look up the newest version"
fi
new="${new#v}"
[[ "$new" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "'$new' is not a version number"
old=$(running_version)
[ -n "$old" ] || die "Tactical RMM has to be running, so it can be backed up first"
[ "$(printf '%s\n' "$old" "$new" | sort -V | tail -1)" = "$new" ] ||
    die "$new is older than the running $old. Use --undo to go back"
say "Tactical RMM $old -> $new"

# Collect the new files in a separate folder and check them there
stage=$(mktemp -d "$DIR/.new.XXXXXX")
trap 'rm -rf "$stage"' EXIT
curl -fsSL -m 30 "$UPSTREAM/v$new/docker/docker-compose.yml" -o "$stage/compose.yaml" || die "could not download the official file for $new"
if [ -s compose.override.yaml ]; then
    cp compose.override.yaml "$stage/"
else
    curl -fsSL -m 30 "$OURS/tactical-rmm/compose.override.yaml" -o "$stage/compose.override.yaml" || die "could not download compose.override.yaml"
fi
sed "s/^VERSION=.*/VERSION=$new/" .env > "$stage/.env"
grep -q "^VERSION=$new\$" "$stage/.env" || printf '\nVERSION=%s\n' "$new" >> "$stage/.env"
project=$(docker compose config --format json 2>/dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["name"])')
staged() { docker compose -p "$project" --project-directory "$stage" -f "$stage/compose.yaml" -f "$stage/compose.override.yaml" --env-file "$stage/.env" "$@"; }

staged config --format json > "$stage/all.json" 2> "$stage/warnings" || { cat "$stage/warnings"; die "the new official file does not fit compose.override.yaml. Nothing was changed"; }
unset_names=$(sed -n 's/.*The \\*"\([A-Za-z0-9_]*\)\\*" variable is not set.*/\1/p' "$stage/warnings" | sort -u | tr '\n' ' ')
if [ -n "$unset_names" ]; then
    say "New settings, added to .env without a value so Tactical uses its defaults: $unset_names"
    [ -z "$(tail -c1 "$stage/.env")" ] || echo >> "$stage/.env"
    printf '%s=\n' $unset_names >> "$stage/.env"
fi
python3 -I - "$stage/all.json" <<'PY' || die "compose.override.yaml needs a change first. Nothing was changed"
import json, os, sys
c = json.load(open(sys.argv[1]))
bad = []
for name, s in c["services"].items():
    for p in s.get("ports") or []:
        bad.append(f"{name} would open port {p.get('published')} on this server")
    for v in s.get("volumes") or []:
        if v["type"] == "volume":
            device = ((c["volumes"].get(v.get("source")) or {}).get("driver_opts") or {}).get("device", "")
            if not device:
                bad.append(f"{name} has a data volume without a folder: {v.get('source')}")
            elif not os.path.isdir(device):
                bad.append(f"the folder {device} does not exist")
if "saltbox" not in c["services"]["tactical-nginx"]["networks"]:
    bad.append("nginx is not on the saltbox network")
print("\n".join(sorted(set(bad))))
sys.exit(bool(bad))
PY

# The MeshCentral container downloads its modules and agent files again each time it is created
for url in https://registry.npmjs.org/mongodb https://github.com; do
    curl -fsSL -m 20 -o /dev/null "$url" || die "$url does not answer, and MeshCentral needs it to start. Nothing was changed"
done

say "Downloading the images"
staged pull --quiet || die "could not download the images. Nothing was changed"

say "Saving a backup"
if ! command -v trmm-backup >/dev/null; then
    curl -fsSL -m 30 "$OURS/backup/trmm-backup.sh" -o "$stage/trmm-backup" && install -m 755 "$stage/trmm-backup" /usr/local/bin/trmm-backup || die "could not install trmm-backup"
fi
trmm-backup "$(dirname "$DIR")" || die "the backup failed. Nothing was changed"
saved="previous/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$saved/files"
ls -1 "$BACKUPS"/tactical-*.tar | sort | tail -1 > "$saved/archive"
echo "$old" > "$saved/version"
for f in compose.yaml compose.override.yaml docker-compose.yml .env; do [ ! -e "$f" ] || cp -a "$f" "$saved/files/"; done
# "latest" may be a newer image by the time somebody goes back
sed -i "s/^VERSION=.*/VERSION=$old/" "$saved/files/.env"

say "Switching over, Tactical RMM is down for a few minutes"
stop_everything
trap 'echo "STOPPED halfway. To go back: sudo tactical_update --undo" >&2' ERR
rm -f docker-compose.yml
owner=$(stat -c %u:%g .env)
install -m 644 "$stage/compose.yaml" "$stage/compose.override.yaml" .
cat "$stage/.env" > .env
chown "$owner" compose.yaml compose.override.yaml
docker compose up -d --remove-orphans || die "could not start $new. To go back: sudo tactical_update --undo"
wait_until_ready || die "$new is installed, but the above does not work. Logs: cd $DIR && sudo docker compose logs --tail 50. To go back: sudo tactical_update --undo"
[ "$(running_version)" = "$new" ] || die "the running version is $(running_version) instead of $new"

trap - ERR
# The newest 5 are enough
ls -1d previous/*/ | sort -r | tail -n +6 | xargs -r rm -rf --
say "Done, Tactical RMM $new works. To go back: sudo tactical_update --undo"
