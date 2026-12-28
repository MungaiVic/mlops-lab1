#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

COMPOSE=(docker compose -f docker-compose.yml)
if [[ -f docker-compose.observability.yaml ]]; then
  COMPOSE+=(-f docker-compose.observability.yaml)
fi

HELPER_IMAGE="${HELPER_IMAGE:-alpine:3.22}"
MLFLOW_URL="http://localhost:5001"
TS="$(date +%Y%m%d-%H%M%S)"
DEST="backups/$TS"
log() { printf '[%3ss] %s\n' "$SECONDS" "$*"; }

RUNNING="$("${COMPOSE[@]}" ps --status running --services)"

grep -qx postgres <<<"$RUNNING" \
  || { echo "postgres is not running" >&2; exit 1; }

MLFLOW_WAS_RUNNING=false
if grep -qx mlflow <<<"$RUNNING"; then
  MLFLOW_WAS_RUNNING=true
fi

SEAWEEDFS_WAS_RUNNING=false
if grep -qx seaweedfs <<<"$RUNNING"; then
  SEAWEEDFS_WAS_RUNNING=true
fi

cleanup() {
  local rc=$?
  if [[ $rc -ne 0 && -d "$DEST" ]]; then
    echo "backup failed, removing incomplete $DEST" >&2
    rm -rf "$DEST"
  fi
  if [[ "$SEAWEEDFS_WAS_RUNNING" == true ]]; then
    log "restarting seaweedfs"
    "${COMPOSE[@]}" start seaweedfs
  fi
  if [[ "$MLFLOW_WAS_RUNNING" == true ]]; then
    log "restarting mlflow"
    "${COMPOSE[@]}" start mlflow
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

log "stopping mlflow and seaweedfs so nothing writes during the backup"
"${COMPOSE[@]}" stop mlflow seaweedfs

log "dumping database"
# shellcheck disable=SC2016 # Expanded inside the postgres container
"${COMPOSE[@]}" exec -T postgres sh -c \
  'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --format=custom' \
  > "$DEST/mlflow.dump.partial"
mv "$DEST/mlflow.dump.partial" "$DEST/mlflow.dump"

log "archiving seaweedfs_data volume"
VOL="$(docker volume ls -q --filter label=com.docker.compose.volume=seaweedfs_data)"
[[ "$(printf '%s\n' "$VOL" | grep -c .)" -eq 1 ]] \
  || { echo "expected exactly one seaweedfs_data volume, found: '$VOL'" >&2; exit 1; }

docker run --rm -v "$VOL":/data:ro -v "$PWD/$DEST":/backup "$HELPER_IMAGE" \
  sh -c 'umask 077 && tar czf /backup/seaweedfs_data.tgz -C /data .'

make_sums() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"
  else shasum -a 256 "$@"; fi
}

log "validating"
"${COMPOSE[@]}" exec -T postgres pg_restore --list < "$DEST/mlflow.dump" >/dev/null
tar tzf "$DEST/seaweedfs_data.tgz" >/dev/null

log "writing checksums"
(cd "$DEST" && make_sums mlflow.dump seaweedfs_data.tgz > SHA256SUMS)

log "backup complete: $DEST"
ls -lh "$DEST"
