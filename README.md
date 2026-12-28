# MLOps Lab 1: Reproducible, Hardened MLflow & Observability Stack

A self-hosted, on-prem-style MLOps lab built to prove two things: **the platform can be rebuilt from scratch identically, and it can be broken and brought back with evidence.**

A Multipass VM (`platform-lab-01`) is provisioned by OpenTofu (with enforced client-side state encryption), hardened and configured by Ansible (with vaulted secrets), and runs MLflow alongside an observability stack (OpenTelemetry, Prometheus, Grafana) via Docker Compose. Backup and restore scripts handle the PostgreSQL database and artifact volume as a consistent pair.

**Last tested:** 28 Dec 2026 | **Tested by:** Victor | **Environment:** Multipass VM (`platform-lab-01`) via OpenTofu + Ansible on macOS (Apple silicon), toy data

## Architecture

| Layer / Component | Detail |
|---|---|
| Infrastructure (IaC) | OpenTofu (`>= 1.13.0`) provisioning a Multipass VM (`platform-lab-01`) with enforced native state & plan encryption (`pbkdf2` + `aes_gcm`) |
| Configuration Management | Ansible (`docker` and `mlops_stack` roles) with Ansible Vault secrets and idempotent deployment (`ok=19, changed=0`) |
| Tracking server | MLflow (`ghcr.io/mlflow/mlflow`, pinned `-full` tag, e.g. `v3.12.2-full`), started with `--serve-artifacts` so clients log artifacts over HTTP and never need storage credentials |
| Backend store | PostgreSQL (`postgres:18.7-alpine`) holding experiments, runs, parameters, metrics, and model registry metadata |
| Artifact store | Docker named volume `mlartifacts`, mounted at `/mlartifacts` |
| Observability | OpenTelemetry Collector, Prometheus (`:9090`), and Grafana (`:3000`) |
| Python tooling | `uv` (`pyproject.toml` and `uv.lock`) for the client, seed script, and Ansible toolchain |
| CI / Supply chain | GitHub Actions running `tofu fmt`/`validate`, `ansible-lint`, `shellcheck`, `gitleaks`, and pinned Git-based Ansible collections |

**What lives where.** The database knows *about* the models and the volume holds the model *files*. They are a pair: lose either one and the registry is broken. That is why backup and restore always handle both together.

## Repository layout

```text
.
├── .github/workflows/
│   └── ci.yaml              # OpenTofu, Ansible, ShellCheck, and gitleaks checks
├── backups/                 # backup snapshots (gitignored, owner-only permissions)
├── docker-compose.yml       # PostgreSQL, MLflow, and observability services
├── .env.example             # template for local settings (real .env is gitignored)
├── infra/
│   ├── tofu/
│   │   └── versions.tf      # OpenTofu providers and enforced state/plan encryption
│   └── ansible/
│       ├── ansible.cfg      # inventory, SSH key, and pipelining config
│       ├── requirements.yaml# pinned GitHub collection sources (bypasses Galaxy 503s)
│       ├── site.yaml        # main playbook (hardening, docker, mlops_stack)
│       └── roles/
            ├── base_hardening # Hardening of the VM
│           ├── docker/        # Docker installation and daemon config
│           └── mlops_stack/   # defaults/, templates/.env.j2, tasks/main.yaml
├── pyproject.toml           # Python dependencies for the seed script & tooling
├── uv.lock                  # locked dependency graph
├── scripts/
│   ├── seed.py              # creates sample experiments, runs, and a registered model
│   ├── backup.sh            # consistent backup of database and artifacts
│   ├── restore.sh           # verified, confirmed, tested restore
    ├── otel_load.py         # generates synthetic telemetry load for Prometheus/Grafana
    └── otel_demo.py         # emits sample telemetry to verify the OTel pipeline
└── src/
    └── mlops_lab1/          # package source
```

## Quickstart (Full VM Lifecycle)

### 1. Load the OpenTofu state passphrase (macOS Keychain)
The state encryption passphrase is stored in **macOS Keychain** (`mlops-lab1-tofu-state`) rather than committed files or `~/.zshrc`.

First-time setup:
```zsh
security add-generic-password -a "$USER" -s "mlops-lab1-tofu-state" -w "$(openssl rand -base64 32)"
```

Load it into your current shell session before running OpenTofu:
```zsh
export TF_VAR_state_passphrase="$(security find-generic-password -a "$USER" -s "mlops-lab1-tofu-state" -w)"
```

### 2. Provision the VM with OpenTofu
```zsh
cd infra/tofu
tofu init
tofu apply
```

### 3. Configure and deploy the stack with Ansible
```zsh
cd ../ansible
uv run ansible-galaxy collection install --no-deps -r requirements.yaml -p ./collections
uv run ansible-playbook site.yaml
```
Ansible installs Docker, renders `/opt/mlops-lab1/.env` from `defaults/main.yaml` and vaulted secrets, starts the Compose stack, and waits for health endpoints:
- **MLflow:** `[http://127.0.0.1:5001/health](http://127.0.0.1:5001/health)`
- **Grafana:** `[http://127.0.0.1:3000/api/health](http://127.0.0.1:3000/api/health)`
- **Prometheus:** `[http://127.0.0.1:9090/-/ready](http://127.0.0.1:9090/-/ready)`

### 4. Seed sample data
```zsh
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
| Ansible idempotency check | `ok=19 changed=0` | Re-run of `site.yaml` produced zero drift |

## What was tested

| Test | Result |
|---|---|
| Full VM lifecycle (provision → deploy → seed → destroy → rebuild) | Passed |
| Ansible idempotency (`uv run ansible-playbook site.yaml` second run) | Passed (`ok=19, changed=0, failed=0`) |
| OpenTofu native state encryption (`pbkdf2` + `aes_gcm`, `enforced = true`) | Passed (`encrypted_data` verified in `terraform.tfstate`) |
| Normal backup, then restore from it (on `platform-lab-01`) | Passed |
| Backup fails mid-way (nonexistent helper image) | Passed: incomplete folder removed, MLflow restarted and healthy |
| Backup file permissions | Passed after fix: all files owner-only |
| Checksum verification on every stored backup | Passed |
| Restore verification checklist (UI, artifacts, marker) | UI and artifacts passed |

**Not yet tested:** corrupted backup refused before deletion, database-only restore (shows runs with missing files), `Ctrl+C` during a backup.

## Security notes

- **OpenTofu state encryption:** `terraform.tfstate` and plan files are encrypted client-side with `pbkdf2` (SHA-512) + `aes_gcm` (AES-256-GCM) with `enforced = true` (temporary unencrypted migration fallback removed). The passphrase lives in macOS Keychain.
- **CI hygiene:** `tofu validate` uses a scoped non-secret placeholder (`TF_VAR_state_passphrase: "ci-validate-placeholder-not-a-secret"`), third-party actions are pinned, and `community.docker` (`5.4.2`) is installed directly from GitHub with `--no-deps`.
- **Network binding:** Services are published on `127.0.0.1` only, and PostgreSQL publishes no port.
- **Secrets:** Managed via Ansible Vault and rendered to `/opt/mlops-lab1/.env`. Backups are gitignored and owner-only.
- **Image pinning:** Image tags are pinned, never `latest`.
- **Model safety:** Models are saved in the skops format, and only the single type the safety audit named (`sklearn.tree._tree.Tree`) is trusted.
- **Finding:** the official MLflow image runs as root (`uid=0`). See the hardening backlog.
- **There is currently no authentication or TLS on MLflow.** It is safe only because it is bound to localhost.

## Known limitations

- Backups are stored on the same machine as the data, so this is not yet a real backup.
- OpenTofu state is still local (encrypted, but single-machine); remote state with locking is deferred until moving off Multipass.
- The restore smoke test checks MLflow health and the database run count only. Artifact contents are verified by hand through the checklist above.
- MLflow is stopped during backup, which is simple and consistent but not zero-downtime.
- Nothing is scheduled or rotated.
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
| Low | Environment-specific OpenTofu overrides (`dev`/`prod` `.tfvars`) | Separate tuning without duplicating IaC |

## Roadmap

- [x] Provision VM with OpenTofu and configure stack with Ansible
- [x] OpenTofu native state encryption (`pbkdf2` + `aes_gcm`)
- [x] Telemetry pipeline (OpenTelemetry Collector, Prometheus, Grafana)
- [ ] Environment-specific variable split (`envs/dev.tfvars` and `envs/prod.tfvars`)
- [ ] Artifact storage on an S3-compatible store (SeaweedFS). MinIO was ruled out because its community edition is archived and ships source only, with no official images.
- [ ] Reverse proxy with authentication and TLS

## Lessons learned (things that broke)

- **Ansible Galaxy 503 flakiness in CI.** Galaxy API outages broke `ansible-galaxy collection install`. Fixed by removing the Galaxy name from `requirements.yaml`, pinning `community.docker` directly to its GitHub tag (`type: git`), and passing `--no-deps`.
- **Silent fallback to local files.** Without a tracking URI, MLflow wrote to a local SQLite file and nothing failed. The seed script now sets the URI and stops if it is wrong.
- **Missing artifact flags.** Without `--artifacts-destination` and `--serve-artifacts`, uploads appear to succeed but the data lives inside the container and disappears when it is recreated.
- **Postgres 18 moved its data directory.** The named volume must be mounted at `/var/lib/postgresql` for 18 and later images.
- **A safety net that was never armed.** Fault injection showed a failed backup left MLflow stopped, because the exit trap had been dropped from the script. It is now registered before the first destructive step.
- **A racy check.** ShellCheck flagged `grep -q` in a pipeline under `pipefail` (SC2337). The command output is now captured first and matched afterwards.
- **A leaky umask.** The archive was created inside a container with its own umask and came out world-readable. It is now created with `umask 077` and the backup folders are `700`.
- **A security feature working as designed.** MLflow's skops audit refused to save a Random Forest until its one untrusted type was explicitly allowed.

## Decisions

- **Pinned `-full` image over a custom Dockerfile.** It removes a build step and a failure point. The trade-off is a larger image with more bundled dependencies, to be scanned and compared later.
- **OpenTofu native state encryption over plaintext local state.** Uses `pbkdf2` + `aes_gcm` (post-quantum safe symmetric encryption at rest) with the passphrase kept in macOS Keychain.
- **GitHub-pinned Ansible collections over Galaxy.** Removes an unreliable external dependency from CI.
- **Stop-the-app backups.** The simplest approach that guarantees the database and artifacts match.
- **Local volume now, object storage later.** The restore drill comes first, and the same runbook will be re-run against the new store.
