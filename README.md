# MLOps Lab 1: Self-Hosted MLflow Tracking Server

A containerized MLflow tracking setup backed by PostgreSQL for experiment metadata and local persistent volume storage for model artifacts.

## Architecture (Phase 1)

* **Tracking Server:** MLflow (`ghcr.io/mlflow/mlflow`) running with `--serve-artifacts` enabled so clients log artifacts over HTTP without direct storage credentials.
* **Backend Store:** PostgreSQL (`postgres:18.7-alpine`) persisting experiments, runs, parameters, metrics, and model registry metadata.
* **Artifact Store:** Docker named volume (`mlartifacts`) mounted at `/mlartifacts` (pre-S3 migration baseline).
* **Python Tooling:** Managed with `uv` (`pyproject.toml` and `uv.lock`).

## Project Structure

```text
.
├── backups/            # Local database/volume backup snapshots (gitignored)
├── docker-compose.yml  # PostgreSQL and MLflow service definitions
├── pyproject.toml      # Python dependencies for seeding and client scripts
├── scripts/
│   └── seed.py         # Test script to generate sample experiments and artifacts
├── src/
│   └── mlops_lab1/     # Package source
└── uv.lock             # Locked dependency graph
```

## Quickstart

### 1. Configure Environment Variables
Create a `.env` file in the project root:

```env
POSTGRES_USER=mlflow
POSTGRES_PASSWORD=change_me_strong_password
POSTGRES_DB=mlflow
MLFLOW_VERSION=v3.12.2-full
```

### 2. Start the Stack
```bash
docker compose up -d
```
Access the MLflow UI at `http://localhost:5001`.

### 3. Seed Test Runs
```bash
export MLFLOW_TRACKING_URI=http://localhost:5001
uv run python scripts/seed.py
```

## Verified Operations
* [x] Pinned container image versions via `.env`
* [x] Health-checked PostgreSQL startup ordering (`pg_isready`)
* [x] Localhost-only port binding (`127.0.0.1:5001:5000`)
* [x] End-to-end experiment seeding via `scripts/seed.py`
* [x] Destructive delete and full backup recovery (< 3s RTO)

## Backup & Recovery

### Create a Point-in-Time Backup
Stops the MLflow server briefly to ensure a consistent snapshot across PostgreSQL metadata and local artifact files:

```bash
TS=\$(date +%Y%m%d-%H%M%S)
mkdir -p backups/\$TS

docker compose stop mlflow

docker compose exec -T postgres sh -c 'pg_dump -U "\$POSTGRES_USER" -d "\(POSTGRES_DB" --format=custom' > backups/\)TS/mlflow.dump

VOL=\$(docker volume ls -q | grep mlartifacts)
docker run --rm -v "\$VOL":/data:ro -v "PWD/backups/TS":/backup alpine \
  tar czf /backup/mlartifacts.tgz -C /data .

docker compose start mlflow
```

### Restore from Backup
Replace `<TIMESTAMP>` with the target folder name inside `backups/`:

```bash
TS=<TIMESTAMP>

docker compose stop mlflow

cat backups/\$TS/mlflow.dump | docker compose exec -T postgres sh -c \
  'pg_restore -U "\(POSTGRES_USER" -d "\)POSTGRES_DB" --clean --if-exists'

VOL=\$(docker volume ls -q | grep mlartifacts)
docker run --rm -v "\$VOL":/data -v "PWD/backups/TS":/backup alpine \
  sh -c 'rm -rf /data/* && tar xzf /backup/mlartifacts.tgz -C /data'

docker compose start mlflow
```

## Roadmap
* [ ] Migrate artifact storage from local Docker volume to S3-compatible object storage (SeaweedFS)
* [ ] Add reverse proxy (Traefik) and authentication middleware
