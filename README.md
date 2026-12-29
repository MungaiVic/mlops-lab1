# MLOps Lab 1: A Hardened, Rebuildable MLflow and Observability Stack

A self-hosted, on-prem-style MLOps lab built to show two things with evidence: that the platform can be **rebuilt from code**, and that it can be **broken and brought back**.

A Multipass VM (`platform-lab-01`) is provisioned by OpenTofu (with client-side state encryption), hardened and configured by Ansible (with vaulted secrets), and runs MLflow, SeaweedFS, and an observability stack (OpenTelemetry Collector, Prometheus, Grafana) through Docker Compose. Backup and restore scripts treat the PostgreSQL database and the SeaweedFS artifact store (`seaweedfs_data`) as one consistent pair.

**Last tested:** 29 Dec 2026 | **Tested by:** Victor | **Environment:** macOS (Apple silicon), Multipass VM, toy data

> Items shown as `[fill in]` have not been measured or confirmed yet. Nothing in this README claims more than has been tested.

## Architecture

| Layer | Detail |
|---|---|
| Infrastructure as code | OpenTofu provisions the VM from a cloud-init template (key-only SSH, no password login). State and plan files are encrypted client-side (`pbkdf2` key derivation, `aes_gcm`, `enforced = true`). The passphrase is kept in the macOS Keychain |
| Configuration management | Ansible roles `base_hardening`, `docker`, and `mlops_stack`. Secrets are in Ansible Vault. `mlops_stack` templates `config/s3.json` (`0644`, `no_log: true`), runs an idempotent `mlflow-artifacts` bucket check/create via `weed shell`, and uses a `Recreate SeaweedFS` handler flushed before bucket checks. A second run of the playbook reports `changed=0` |
| Tracking server | MLflow (`ghcr.io/mlflow/mlflow`, pinned `-full` tag), started with `--serve-artifacts` so clients upload artifacts over HTTP and never hold storage credentials |
| Backend store | PostgreSQL (`postgres:18.7-alpine`): experiments, runs, parameters, metrics, registry metadata |
| Artifact store | SeaweedFS S3-compatible object store backed by the `seaweedfs_data` Docker named volume, with `config/s3.json` rendered from Ansible Vault (`0644` mode) and an idempotent `mlflow-artifacts` bucket |
| Observability | OpenTelemetry Collector (OTLP in, Prometheus endpoint out, OTTL redaction on traces), Prometheus with alert rules and `promtool` unit tests, Grafana with a provisioned data source |
| Python tooling | `uv` (`pyproject.toml`, `uv.lock`) for the client, scripts, and the Ansible toolchain |
| CI | GitHub Actions, every action pinned to a full commit SHA. Jobs: ShellCheck, Compose validation, gitleaks, Prometheus rule checks and tests, OpenTofu (`fmt`, `validate`, TFLint, Trivy config scan), and `ansible-lint` |

**What lives where.** The database knows *about* the models, and SeaweedFS holds the model *files*. They are a pair: lose either one and the registry is broken. That is why backup and restore always handle both together.

## Tested versions

| Component | Version |
|---|---|
| OpenTofu | 1.13.13 |
| Multipass provider | `todoroff/multipass` `~> 2.0` (exact build recorded in `.terraform.lock.hcl`) |
| Multipass | `[fill in]` |
| VM image | Ubuntu 24.04 LTS (arm64) |
| ansible-core | 2.22.1 (as seen in CI) |
| `community.docker` | 5.4.2, installed from Git with `--no-deps` |
| Docker Engine / Compose | `[fill in]` / v5.8.1 |
| PostgreSQL | 18.7 |
| MLflow image | `[fill in: pinned -full tag]` |
| SeaweedFS | `[fill in: pinned image tag]` |
| OTel Collector (contrib) | 0.167.0 |
| Prometheus | v3.17.0 |
| Grafana | `[fill in]` |

## Repository layout

```text
.
├── .github/workflows/ci.yaml
├── docker-compose.yml                  # PostgreSQL, MLflow, and SeaweedFS
├── docker-compose.observability.yaml   # Collector, Prometheus, Grafana
├── .env.example                        # template; the real .env is gitignored
├── config/                             # SeaweedFS s3.json (rendered by Ansible)
├── observability/
│   ├── otel-collector.yaml
│   ├── prometheus.yaml
│   ├── rules/platform.yaml             # alert rules
│   ├── tests/platform_test.yaml        # promtool unit tests
│   └── grafana/provisioning/datasources/
├── infra/
│   ├── tofu/                           # VM, cloud-init template, state encryption
│   └── ansible/
│       ├── ansible.cfg
│       ├── requirements.yaml           # pinned Git source for the collection
│       ├── site.yaml
│       ├── group_vars/platform/        # plain vars plus an encrypted vault file
│       ├── inventory/                  # generated from OpenTofu output, gitignored
│       └── roles/{base_hardening,docker,mlops_stack}/  # includes handlers/main.yaml
├── scripts/                            # seed.py, backup.sh, restore.sh, otel_demo.py, otel_load.py
├── pyproject.toml / uv.lock
└── src/mlops_lab1/
```
(Regenerate with `tree -L 3 -I '.venv|collections|.terraform|backups|.git'` if it drifts.)

## Prerequisites

- macOS with Homebrew: `brew install multipass opentofu`, plus `uv`.
- A dedicated SSH key, loaded into the agent (Ansible cannot type a passphrase):
  ```zsh
  ssh-keygen -t ed25519 -f ~/.ssh/platform_lab -C platform-lab
  ssh-add --apple-use-keychain ~/.ssh/platform_lab
  ```
- macOS **Local Network** permission for the terminal app, or the VM cannot be reached.
- An Ansible Vault password file outside the repo, referenced through `ANSIBLE_VAULT_PASSWORD_FILE`. Without it the encrypted variables cannot be read.
- The OpenTofu state passphrase in the Keychain (step 1 below).

## Quickstart

**1. State passphrase (macOS Keychain)**
```zsh
# first time only
security add-generic-password -a "$USER" -s "mlops-lab1-tofu-state" -w "$(openssl rand -base64 32)"
# every new shell
export TF_VAR_state_passphrase="$(security find-generic-password -a "$USER" -s "mlops-lab1-tofu-state" -w)"
```

**2. Provision the VM**
```zsh
cd infra/tofu
tofu init
tofu plan -out=plan.tfplan     # read it
tofu apply plan.tfplan
tofu output -raw ansible_inventory > ../ansible/inventory/hosts.ini
```

**3. Configure and deploy**
```zsh
cd ../ansible
uv run ansible-galaxy collection install --no-deps -r requirements.yaml -p ./collections
uv run ansible-playbook site.yaml
uv run ansible-playbook site.yaml     # expect changed=0
```
Ansible hardens the host, installs Docker, writes `/opt/mlops-lab1/.env` (mode 0600) and `/opt/mlops-lab1/config/s3.json` (mode 0644) from vaulted secrets, starts the stack, ensures the `mlflow-artifacts` bucket exists in SeaweedFS, and waits for the health endpoints on the VM's loopback.

**4. Reach the services (they listen on the VM's loopback only)**
```zsh
# stop any local copy of the stack first, then:
ssh -N -L 5001:127.0.0.1:5001 -L 3000:127.0.0.1:3000 -L 9090:127.0.0.1:9090 platform@<vm-ip>
```

**5. Seed sample data**
```zsh
uv sync
uv run python scripts/seed.py
```
The script sets the tracking URI and stops if it is wrong, because MLflow otherwise falls back silently to a local SQLite file.

## Backup and restore (run on the VM)

```bash
cd /opt/mlops-lab1
sudo ./scripts/backup.sh
sudo ./scripts/restore.sh backups/<timestamp>        # asks you to type "restore"
sudo ./scripts/restore.sh --yes backups/<timestamp>  # non-interactive
```

Both scripts use a `COMPOSE` array to automatically include `docker-compose.observability.yaml` alongside `docker-compose.yml` when present, avoiding orphan container warnings.

**Backup.** Records whether MLflow and SeaweedFS are running, stops both (to keep LevelDB2 metadata in `/data/filerldb2` consistent), dumps the database to a `.partial` file that is renamed only on success, archives the `seaweedfs_data` volume read-only, validates both files, writes `SHA256SUMS`, then restarts SeaweedFS and MLflow and waits for MLflow's health endpoint. A trap restarts both services even if a step fails, and a failed run deletes its incomplete folder. Output is `backups/<timestamp>/` with exactly `mlflow.dump`, `seaweedfs_data.tgz`, and `SHA256SUMS`, all owner-only.

**Restore.** Warning: this deletes the project's Docker volumes. It verifies checksums before touching anything, asks for confirmation, tears the stack down, starts a fresh PostgreSQL, restores the database in a single transaction, restores `seaweedfs_data` into a fresh volume while SeaweedFS is down, then starts the full stack and runs smoke tests (MLflow health, `mlflow-artifacts` bucket existence via `weed shell`, and the run count).

**Verification checklist after every restore**
- [ ] MLflow UI loads
- [ ] Expected experiments and run counts are present
- [ ] Expected model versions and the `champion` alias are present
- [ ] A model's artifact files open
- [ ] Anything created after the backup is absent, as expected

## Measured results

| Measure | Result | Where measured |
|---|---|---|
| Backup window (MLflow unavailable) | about 2 to 3 s (10 s on the first run, which pulled a helper image) | Docker Desktop on the laptop |
| Restore, end to end | 17 s, of which about 4 s was typing the confirmation | Docker Desktop on the laptop |
| Slowest restore phase | about 6 s, a fresh PostgreSQL becoming healthy | Docker Desktop on the laptop |
| VM first provision | 3 min 12 s, including the wait for cloud-init | Multipass |
| VM memory resize (4G to 6G) | 19 s, in place, with a VM restart | Multipass |
| Backup and restore on the VM | `[fill in]` | VM |
| Full rebuild from nothing | `[fill in]` | VM |
| Recovery point (RPO) demonstrated | `[fill in]` marker created after a backup and absent after restore | VM |

All figures use toy data. Real numbers scale with data size, disk speed, and the network.

## What was tested

| Test | Result |
|---|---|
| Normal backup, then restore (laptop) | Passed |
| Normal backup, then restore on the VM | Passed (UI and artifacts checked) |
| SeaweedFS S3 backup & restore on the VM | Passed (`seaweedfs_data` archived/restored, `mlflow-artifacts` verified via `weed shell`) |
| Backup fails mid-way (nonexistent helper image) | Passed: incomplete folder removed, MLflow restarted and healthy |
| Restore given a damaged dump | Passed: refused in Phase 0, exit 1, nothing deleted |
| Restore given a missing checksum file | Passed: refused with a clear message, nothing deleted |
| Backup file permissions | Passed after a fix: all files owner-only |
| Checksums on every stored backup | Passed |
| Ansible idempotency, second run | Passed: `ok=19 changed=0 failed=0` |
| OpenTofu state encryption | Passed: encrypted data verified in the state file |
| Collector redaction | Passed: a known phone attribute and a number inside free text were both masked in Collector output |
| Alert rule unit tests (`promtool test rules`) | Passing locally and in CI. A mutation check showed the "short blip" test still passed with the `for:` clause removed, so it does not yet guard that behaviour `[update when fixed]` |
| Reboot test: services return on their own | `[fill in]` |

**Not yet tested:** database-only restore (expected to show runs with missing files), `Ctrl+C` during a backup.

## Security notes

- **State encryption:** `pbkdf2` plus `aes_gcm` with `enforced = true`. The strength depends on the passphrase. The passphrase and the vault password are outside the repo and must be backed up elsewhere, because losing either makes the encrypted data unrecoverable.
- **Access:** SSH is key-only, root login and password authentication are disabled, and `MaxAuthTries` is 3. The `platform` user has passwordless sudo so Ansible can run unattended, which is a deliberate trade-off.
- **Network:** all services are published on `127.0.0.1` on the VM, PostgreSQL publishes no port, and reaching a UI needs an SSH tunnel.
- **Secrets:** Ansible Vault, rendered to `/opt/mlops-lab1/.env` with mode 0600 and `/opt/mlops-lab1/config/s3.json` with mode 0644 (so the non-root container process can read it); tasks that touch them run with `no_log`. Backups are gitignored and owner-only.
- **Supply chain:** image tags are pinned, never `latest`. GitHub Actions are pinned to full commit SHAs. The `community.docker` collection is installed from a pinned Git reference with `--no-deps`, because Ansible Galaxy was down. Collections have no lock file, so every collection is listed and pinned explicitly.
- **Telemetry:** the Collector masks a known phone attribute and a Kenyan mobile-number pattern in the traces pipeline.
- **Model safety:** models are saved in the skops format and only the one type the safety audit named (`sklearn.tree._tree.Tree`) is trusted.
- **Open findings:** the official MLflow image runs as root. MLflow has no authentication or TLS and is safe only because it is bound to loopback.

## Known limitations

- Backups sit on the same machine as the data, so this is not yet a real backup.
- OpenTofu state is local. It is encrypted but lives on one machine, so CI can validate the code but cannot plan or apply, and a hosted runner cannot reach the Multipass VM.
- Alerts have no Alertmanager, so nothing is paged.
- Redaction covers the traces pipeline only, and it is a denylist. Metrics and any future logs are not covered, and the pattern matches Kenyan mobile formats only.
- The restore smoke test checks MLflow health, `mlflow-artifacts` bucket existence in SeaweedFS via `weed shell`, and the database run count. Individual artifact contents are verified by hand.
- MLflow and SeaweedFS are stopped during backup, which is simple and consistent but not zero-downtime.
- Nothing is scheduled or rotated.
- The VM's address is assigned by DHCP and changes when the VM is rebuilt, so the inventory is regenerated from OpenTofu output each time.
- All results come from toy data on a laptop.

## Hardening backlog

| Priority | Item | Why |
|---|---|---|
| High | Off-host, encrypted backups (3-2-1) | Same-host backups do not survive host loss |
| High | Scheduled backups and scheduled restore tests | An untested backup is a hope |
| High | Authentication and TLS in front of MLflow | Currently unauthenticated |
| High | Alertmanager with an inhibition rule | Alerts currently page no one, and one root cause fires several alerts |
| Medium | Run containers as non-root | The official image runs as root |
| Medium | Compose healthcheck for MLflow | The scripts poll from outside |
| Medium | Decide a patching policy for Docker packages | They come from Docker's own apt repository, so confirm they are not covered by the default unattended-upgrade origins |
| Medium | Retention policy for backups | Each one holds a full copy of the data |
| Medium | Fix the "short blip" alert test | A mutation check showed it cannot fail |
| Low | Lock against concurrent backup or restore runs | |
| Low | Environment-specific variable files for OpenTofu | Separate tuning without duplicating code |

## Roadmap

- [x] Provision the VM with OpenTofu and configure the stack with Ansible
- [x] OpenTofu native state encryption
- [x] Telemetry pipeline with alerts and redaction
- [x] Artifact storage on an S3-compatible store (SeaweedFS). MinIO was ruled out because its community edition is archived and ships source only, with no official images
- [ ] Reboot test and rebuild timing recorded in this README
- [ ] Reverse proxy with authentication and TLS
- [ ] Install Ansible collections in CI without depending on a public registry (cache, vendored tarball, or an internal mirror)

## Lessons learned (things that broke)

- **Silent fallback to local files.** With no tracking URI, MLflow wrote to a local SQLite file and nothing failed. The seed script now sets the URI and stops if it is wrong.
- **Missing artifact flags.** Without `--artifacts-destination` and `--serve-artifacts`, uploads appear to succeed but the data lives inside the container and disappears when it is recreated.
- **`s3.json` file permissions.** SeaweedFS came up unhealthy until `config/s3.json` was set to `0644` so the non-root container process could read it.
- **`meta: flush_handlers` ordering.** A `notify:` handler runs at the end of the play, so `flush_handlers` is required before the bucket check/create tasks to ensure SeaweedFS is recreated with the new config first.
- **Postgres 18 moved its data directory.** The volume must be mounted at `/var/lib/postgresql` for 18 and later.
- **A safety net that was never armed.** Fault injection showed a failed backup left MLflow stopped, because the exit trap had been dropped. It is now registered before the first destructive step.
- **A racy check.** ShellCheck flagged `grep -q` in a pipeline under `pipefail`. The output is now captured first and matched afterwards.
- **A leaky umask.** The archive was created inside a container with its own umask and came out world-readable. It is now created with `umask 077`.
- **A test that could not fail.** A mutation check (removing `for:` from an alert) left a unit test passing, which showed it was decoration.
- **Test files in the rules folder.** Prometheus loads every YAML in its rules folder, so unit tests belong in a separate folder.
- **A running process does not re-read its config.** The Collector and Grafana needed a recreate after config changes, and I learned to verify that the running process picked them up.
- **YAML is strict about spaces around colons.** `batch:{}` became a string, and `- pgdata: /path` became a mapping.
- **Names must match exactly.** `.yml` versus `.yaml`, `base-hardening` versus `base_hardening`, and a mount path versus a filename each failed without a helpful hint.
- **Ansible templates every argument.** Docker's `{{.Server.Version}}` collided with Jinja, and needs `{% raw %}`.
- **macOS Local Network permission.** A terminal without it could not reach the VM, and the first apply timed out and left the resource tainted.
- **Ansible cannot answer a key passphrase.** The key must be loaded into the SSH agent.
- **The VM's address list changed.** Docker added bridge addresses and DHCP moved the main one, so the inventory selects the primary address explicitly instead of taking the first.
- **Pinning does not cover transitive dependencies.** Ansible Galaxy was down for days. Pinning the collection to Git still left its dependencies to resolve from Galaxy, hence `--no-deps`.

## Decisions

- **Pinned `-full` MLflow image over a custom Dockerfile.** It removes a build step and a failure point. The trade-off is a larger image with more bundled dependencies, to be scanned and compared later.
- **OpenTofu with native state encryption.** Local state is encrypted, and the passphrase stays out of the repo.
- **Provider health check before adoption.** The Multipass provider and MinIO were both judged on project health and maintenance, and MinIO was rejected.
- **Collector-side redaction as a safety net.** The stronger fix is not to emit sensitive data at the source.
- **Stop-the-app backups.** The simplest approach that guarantees the database and artifacts match.
- **Services on loopback, reached by SSH tunnel.** Secure by default, with TLS and authentication on the backlog.
- **SeaweedFS over MinIO for S3-compatible artifact storage.** MinIO's community edition is archived and ships source only; SeaweedFS provides official images and keeps the same backup/restore runbook.
