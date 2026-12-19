#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

HELPER_IMAGE="${HELPER_IMAGE:-alpine:3.22}"
MLFLOW_URL="http://localhost:5001"
TS="$(date +%Y%m%d-%H%M%S)"
DEST="backups/$TS"
log() { printf '[%3ss] %s\n' "$SECONDS" "$*"; }

RUNNING="$(docker compose ps --status running --services)"

grep -qx postgres <<<"$RUNNING" \
  || { echo "postgres is not running" >&2; exit 1; }

MLFLOW_WAS_RUNNING=false
if grep -qx mlflow <<<"$RUNNING"; then
  MLFLOW_WAS_RUNNING=true
fi

cleanup() {
  local rc=$?
  if [[ $rc -ne 0 && -d "$DEST" ]]; then
    echo "backup failed, removing incomplete $DEST" >&2
    rm -rf "$DEST"
  fi
  if [[ "$MLFLOW_WAS_RUNNING" == true ]]; then
    log "restarting mlflow"
    docker compose start mlflow
    for _ in $(seq 1 30); do
      if curl -fsS "$MLFLOW_URL/health" >/dev/null 2>&1; then
        log "mlflow healthy"
        return 0
      fi
      sleep 1
    done
    echo "WARNING: mlflow not healthy after 30s" >&2
  fi
}
trap cleanup EXIT

umask 077
mkdir -p "$DEST"
chmod 700 backups

log "stopping mlflow so nothing writes during the backup"
docker compose stop mlflow

log "dumping database"
docker compose exec -T postgres sh -c \
  'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --format=custom' \
  > "$DEST/mlflow.dump.partial"
mv "$DEST/mlflow.dump.partial" "$DEST/mlflow.dump"

log "archiving artifacts"
VOL="$(docker volume ls -q --filter label=com.docker.compose.volume=mlartifacts)"
[[ "$(printf '%s\n' "$VOL" | grep -c .)" -eq 1 ]] \
  || { echo "expected exactly one mlartifacts volume, found: '$VOL'" >&2; exit 1; }

docker run --rm -v "$VOL":/data:ro -v "$PWD/$DEST":/backup "$HELPER_IMAGE" \
  sh -c 'umask 077 && tar czf /backup/mlartifacts.tgz -C /data .'

make_sums() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"
  else shasum -a 256 "$@"; fi
}

log "validating"
docker compose exec -T postgres pg_restore --list < "$DEST/mlflow.dump" >/dev/null
tar tzf "$DEST/mlartifacts.tgz" >/dev/null

log "writing checksums"
(cd "$DEST" && make_sums mlflow.dump mlartifacts.tgz > SHA256SUMS)

log "backup complete: $DEST"
ls -lh "$DEST"
