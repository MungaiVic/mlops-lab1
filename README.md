# MLOps Lab 1: Self-Hosted MLflow with Tested Backup and Restore

A small on-prem-style MLflow stack built to prove one thing: **the platform can be broken and brought back, with evidence.** MLflow stores run metadata in PostgreSQL and model files on a Docker volume. Two scripts back the pair up consistently and restore it, and both have been tested, including a deliberate failure.

**Last tested:** 19 Dec 2026 | **Tested by:** Victor | **Environment:** Docker Compose on a MacBook (Apple silicon), toy data

## Architecture

| Component | Detail |
|---|---|
| Tracking server | MLflow (`ghcr.io/mlflow/mlflow`, pinned `-full` tag), started with `--serve-artifacts` so clients log artifacts over HTTP and never need storage credentials |
| Backend store | PostgreSQL (`postgres:18.7-alpine`) holding experiments, runs, parameters, metrics, and model registry metadata |
| Artifact store | Docker named volume `mlartifacts`, mounted at `/mlartifacts` |
| Python tooling | `uv` (`pyproject.toml` and `uv.lock`) for the client and seed script |

**What lives where.** The database knows *about* the models and the volume holds the model *files*. They are a pair: lose either one and the registry is broken. That is why backup and restore always handle both together.

## Repository layout

```text
.
├── backups/             # backup snapshots (gitignored, owner-only permissions)
├── docker-compose.yml   # PostgreSQL and MLflow services
├── .env.example         # template for local settings (real .env is gitignored)
├── pyproject.toml       # Python dependencies for the seed script
├── uv.lock              # locked dependency graph
├── scripts/
│   ├── seed.py          # creates sample experiments, runs, and a registered model
│   ├── backup.sh        # consistent backup of database and artifacts
│   └── restore.sh       # verified, confirmed, tested restore
└── src/
    └── mlops_lab1/      # package source
```

## Quickstart

1. Create `.env` from the template and set real values:
   ```bash
   cp .env.example .env
   openssl rand -hex 24      # use the output as POSTGRES_PASSWORD
   ```
   ```env
   POSTGRES_USER=mlflow
   POSTGRES_PASSWORD=<generated value>
   POSTGRES_DB=mlflow
   MLFLOW_VERSION=v3.17.2-full   # example: pin an explicit tag, never "latest"
   ```
   Keep the server tag and the client version in `uv.lock` on the same release.

2. Validate and start:
   ```bash
   docker compose config --quiet
   docker compose up -d
   docker compose ps
   ```
   The UI is at `http://localhost:5001`.

3. Seed some data:
   ```bash
   uv sync
   uv run python scripts/seed.py
   ```
   The script sets the tracking URI explicitly and stops if it is wrong, because MLflow otherwise falls back silently to a local SQLite file.

## Backup

```bash
./scripts/backup.sh
```

**What it does**
1. Checks that PostgreSQL is running and records whether MLflow was.
2. Stops MLflow so nothing writes during the copy.
3. Dumps the database to `mlflow.dump.partial`, then renames it to `mlflow.dump` only on success.
4. Archives the artifact volume (mounted read-only) into `mlartifacts.tgz`.
5. Validates both files (the dump is readable and the archive opens) and writes `SHA256SUMS`.
6. Restarts MLflow and waits for its health endpoint, even if an earlier step failed. If the run failed, the incomplete backup folder is deleted.

**Output:** `backups/<timestamp>/` containing exactly `mlflow.dump`, `mlartifacts.tgz`, and `SHA256SUMS`, all readable by the owner only.

## Restore

> **Warning:** this deletes the project's Docker volumes and replaces them with the backup. It asks for confirmation.

```bash
./scripts/restore.sh backups/<timestamp>
```

**What it does**
1. Verifies the checksums **before** touching anything. A bad backup stops the script with data intact.
2. Asks you to type `restore` (use `--yes` for automation).
3. Tears down the stack and volumes.
4. Starts a fresh PostgreSQL and waits for its health check.
5. Restores the database in a single transaction (all or nothing).
6. Restores artifacts into a fresh volume while MLflow is still stopped.
7. Starts the stack and runs smoke tests (MLflow health and the run count in the database).

## Verification checklist (after every restore)

- [ ] MLflow UI loads
- [ ] Expected experiments and run counts are present
- [ ] Expected registered model versions and the `champion` alias are present
- [ ] A model's artifact files open in the UI
- [ ] Anything created after the backup is absent, as expected

## Measured results

Toy data on a local SSD. Real numbers scale with data size, disk speed, and (in production) the network.

| Measure | Result | Notes |
|---|---|---|
| Backup window (MLflow unavailable) | about 2 to 3 s | First run took 10 s because it pulled the helper image |
| Restore, end to end | 17 s | Includes about 4 s of human confirmation, so about 13 s of machine time |
| Slowest restore phase | about 6 s | A brand-new PostgreSQL becoming healthy |
| Recovery point (RPO) demonstrated | [-] | Marker run created after the backup, absent after restore |

## What was tested

| Test | Result |
|---|---|
| Normal backup, then restore from it | Passed |
| Backup fails mid-way (nonexistent helper image) | Passed: incomplete folder removed, MLflow restarted and healthy |
| Backup file permissions | Passed after fix: all files owner-only |
| Checksum verification on every stored backup | Passed |
| Restore verification checklist (UI, artifacts, marker) | [UI and artifacts passed] |

**Not yet tested:** corrupted backup refused before deletion, database-only restore (shows runs with missing files), `Ctrl+C` during a backup.

## Security notes

- MLflow is published on `127.0.0.1` only, and PostgreSQL publishes no port.
- Secrets live in `.env`, which is gitignored. Backups are gitignored and owner-only.
- Image tags are pinned, never `latest`.
- Models are saved in the skops format, and only the single type the safety audit named (`sklearn.tree._tree.Tree`) is trusted. This is a deliberate allowlist, and models from outside this pipeline would not get the same trust.
- **Finding:** the official MLflow image runs as root (`uid=0`). See the hardening backlog.
- **There is currently no authentication on MLflow.** It is safe only because it is bound to localhost.

## Known limitations

- Backups are stored on the same machine as the data, so this is not yet a real backup.
- The restore smoke test checks MLflow health and the database run count only. Artifact contents are verified by hand through the checklist above.
- MLflow is stopped during backup, which is simple and consistent but not zero-downtime.
- Nothing is scheduled, encrypted, or rotated.
- Results come from toy data and a laptop.

## Hardening backlog

| Priority | Item | Why |
|---|---|---|
| High | Off-host, encrypted backups (3-2-1) | Same-host backups do not survive host loss |
| High | Scheduled backups **and** scheduled restore tests | An untested backup is a hope |
| High | Authentication and TLS in front of MLflow | Currently unauthenticated |
| Medium | Run containers as non-root | The official image runs as root |
| Medium | Compose healthcheck for MLflow | Scripts currently poll from outside |
| Medium | Retention policy | Each backup holds a full copy of the data |
| Low | Lock to prevent concurrent backup or restore runs | |
| Low | Monitoring and alerting | |

## Roadmap

- [ ] Artifact storage on an S3-compatible store (SeaweedFS). MinIO was ruled out because its community edition is archived and ships source only, with no official images.
- [ ] Reverse proxy with authentication and TLS
- [ ] Telemetry pipeline (OpenTelemetry Collector, Prometheus, Grafana) with sensitive-field redaction

## Lessons learned (things that broke)

- **Silent fallback to local files.** Without a tracking URI, MLflow wrote to a local SQLite file and nothing failed. The seed script now sets the URI and stops if it is wrong.
- **Missing artifact flags.** Without `--artifacts-destination` and `--serve-artifacts`, uploads appear to succeed but the data lives inside the container and disappears when it is recreated.
- **Postgres 18 moved its data directory.** The named volume must be mounted at `/var/lib/postgresql` for 18 and later images.
- **A safety net that was never armed.** Fault injection showed a failed backup left MLflow stopped, because the exit trap had been dropped from the script. It is now registered before the first destructive step.
- **A racy check.** ShellCheck flagged `grep -q` in a pipeline under `pipefail` (SC2337). The command output is now captured first and matched afterwards.
- **A leaky umask.** The archive was created inside a container with its own umask and came out world-readable. It is now created with `umask 077` and the backup folders are `700`.
- **A security feature working as designed.** MLflow's skops audit refused to save a Random Forest until its one untrusted type was explicitly allowed.

## Decisions

- **Pinned `-full` image over a custom Dockerfile.** It removes a build step and a failure point. The trade-off is a larger image with more bundled dependencies, to be scanned and compared later.
- **Stop-the-app backups.** The simplest approach that guarantees the database and artifacts match.
- **Local volume now, object storage later.** The restore drill comes first, and the same runbook will be re-run against the new store.
