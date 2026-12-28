#!/usr/bin/env bash
set -ueo pipefail

DESTRUCTIVE_STARTED=false
trap 'if [[ "$DESTRUCTIVE_STARTED" == true ]]; then
        echo "FAILED at line $LINENO. Stack may be partially restored." >&2
      else
        echo "FAILED at line $LINENO. Nothing was modified." >&2
      fi' ERR

usage() { echo "Usage: $0 [--yes] <backup-dir>" >&2; exit 2; }

ASSUME_YES=false
BACKUP_ARG=""
for arg in "$@"; do
  case "$arg" in
    --yes) ASSUME_YES=true ;;
    -*)    usage ;;
    *)     BACKUP_ARG="$arg" ;;
  esac
done
[[ -n "$BACKUP_ARG" ]] || usage

[[ -d "$BACKUP_ARG" ]] || { echo "No such directory: $BACKUP_ARG" >&2; exit 1; }
BACKUP="$(cd "$BACKUP_ARG" && pwd)"      # absolute path, resolved BEFORE we change directory

cd "$(dirname "$0")/.."                  # run from the repo root, wherever you launched it

COMPOSE=(docker compose -f docker-compose.yml)
if [[ -f docker-compose.observability.yaml ]]; then
  COMPOSE+=(-f docker-compose.observability.yaml)
fi

HELPER_IMAGE="alpine:3.22"               # pinned, never a floating tag
MLFLOW_URL="http://localhost:5001"
S3_BUCKET="${MLFLOW_S3_BUCKET:-mlflow-artifacts}"

log() { printf '[%3ss] %s\n' "$SECONDS" "$*"; }

verify_sums() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum -c SHA256SUMS
  else shasum -a 256 -c SHA256SUMS; fi
}

log "Phase 0: verifying backup integrity"
for f in mlflow.dump seaweedfs_data.tgz SHA256SUMS; do
  [[ -f "$BACKUP/$f" ]] || { echo "Missing $f in $BACKUP" >&2; exit 1; }
done
(cd "$BACKUP" && verify_sums)

if [[ "$ASSUME_YES" != true ]]; then
  echo "This will DELETE the Docker volumes of the project in: $PWD"
  echo "and restore from: $BACKUP"
  read -r -p "Type 'restore' to continue: " answer
  [[ "$answer" == "restore" ]] || { echo "Aborted."; exit 1; }
fi

DESTRUCTIVE_STARTED=true
log "Phase 1: tearing down the stack and its volumes"
"${COMPOSE[@]}" down -v

log "Phase 2: starting a fresh Postgres and waiting until healthy"
"${COMPOSE[@]}" up -d --wait postgres

log "Phase 3: restoring the database"
# shellcheck disable=SC2016 # Expanded inside the postgres container
"${COMPOSE[@]}" exec -T postgres sh -c \
  'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --no-owner --single-transaction' \
  < "$BACKUP/mlflow.dump"

log "Phase 4: restoring seaweedfs_data into a fresh volume"
"${COMPOSE[@]}" create seaweedfs
VOLS="$(docker volume ls -q --filter label=com.docker.compose.volume=seaweedfs_data)"
[[ "$(printf '%s\n' "$VOLS" | grep -c .)" -eq 1 ]] \
  || { echo "Expected exactly one seaweedfs_data volume, found: '$VOLS'" >&2; exit 1; }
docker run --rm -v "$VOLS":/data -v "$BACKUP":/backup:ro "$HELPER_IMAGE" \
  tar xzf /backup/seaweedfs_data.tgz -C /data

log "Phase 5: starting the full stack"
"${COMPOSE[@]}" up -d --wait

log "Phase 6: smoke tests"
for i in $(seq 1 30); do
  curl -fsS "$MLFLOW_URL/health" >/dev/null 2>&1 && break
  [[ "$i" -lt 30 ]] || { echo "MLflow never became healthy" >&2; exit 1; }
  sleep 1
done

BUCKETS="$("${COMPOSE[@]}" exec -T seaweedfs sh -c 'echo "s3.bucket.list" | weed shell')"
grep -qE "^[[:space:]]*${S3_BUCKET}([[:space:]]|$)" <<<"$BUCKETS" \
  || { echo "Bucket '$S3_BUCKET' not found in SeaweedFS after restore" >&2; exit 1; }
log "SeaweedFS bucket verified: $S3_BUCKET"

# shellcheck disable=SC2016 # Expanded inside the postgres container
RUNS="$("${COMPOSE[@]}" exec -T postgres sh -c \
  'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -tA -c "select count(*) from runs;"')"
log "Runs in database: $RUNS"
log "DONE in ${SECONDS}s"
