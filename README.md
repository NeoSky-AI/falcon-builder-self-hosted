# Falcon Builder — self-hosted

[![Smoke test](https://github.com/NeoSky-AI/falcon-builder-self-hosted/actions/workflows/smoke.yml/badge.svg)](https://github.com/NeoSky-AI/falcon-builder-self-hosted/actions/workflows/smoke.yml)
[![Release](https://img.shields.io/badge/release-v0.11.0-blue)](UPGRADING.md#release-notes)

Run [Falcon Builder](https://falconbuilder.dev), the AI workflow and agent
builder, on your own server with Docker Compose. This repository holds the
deployment stack for the **Community edition**: prebuilt images, a Compose
file, a setup script that generates every secret, an upgrade script that moves
you between releases, and the guides for the services you connect (email,
storage, sign-in).

The Community edition is the full builder — workflows, agents, knowledge
bases, hosted interfaces, integrations, scheduled and event triggers — with
one workspace per instance and unlimited members. Billing, affiliates and the
marketing site do not exist in it. Everything it talks to is yours: your
Postgres, your object storage, your SMTP server, your AI provider keys.

## Quick start

Requirements: Linux or macOS with Docker Engine 24+ and Compose v2.20+
(Docker Desktop on a Mac; on Windows use WSL 2), 2 vCPU and 4 GB RAM, and for
a public server a DNS name pointing at it with ports 80, 443 and 9000 open.

```bash
curl -fsSL https://falconbuilder.dev/install.sh | sh
```

The installer checks Docker, asks for the address people will use (press
Enter for `http://localhost:3000`), downloads this repository, generates every
secret, optionally takes your SMTP server and OpenAI key, starts the stack,
waits until it is healthy, and installs the `falcon` command. Open the URL it
prints: **the first account to sign up owns the instance's workspace**;
everyone after joins through an invitation from Settings → Team.

Non-interactive (servers, scripts):

```bash
curl -fsSL https://falconbuilder.dev/install.sh | sh -s -- --yes --url https://falcon.example.com
```

`--dir` (default `/opt/falcon-builder` as root, `~/falcon-builder` otherwise),
`--version v0.11.0`, `--install-docker` (Linux: installs Docker first if it is
missing) and `--no-start` are also available; `install.sh --help` lists them.
The script is [`install.sh`](install.sh) in this repository — read it before
piping it into a shell if you prefer.

### The `falcon` command

| Command | What it does |
|---|---|
| `falcon status` | Services and their health, the release, the URL |
| `falcon logs [service…]` | Follow the logs (`web`, `worker`, `migrate`, `caddy`, …) |
| `falcon start` · `stop` · `restart` | Start, stop (data kept), recreate the containers |
| `falcon upgrade [version]` | Move to the newest release, or a given one (runs `upgrade.sh`) |
| `falcon backup [file]` | Database, stored files and `.env` in one archive under `backups/` |
| `falcon restore <file>` | Put a backup back — on this server or a new one (asks first) |
| `falcon config` | Edit `.env`, then apply the changes |
| `falcon uninstall` | Remove the containers and the command; keeps your data |

A backup contains `.env`, so it holds every secret including
`CREDENTIAL_ENCRYPTION_KEY`: store it somewhere safe. Restoring onto a new
server brings the old `.env` back (the new one is kept as
`.env.before-restore`); check `APP_URL` if the address changed.

### By hand

```bash
git clone https://github.com/NeoSky-AI/falcon-builder-self-hosted
cd falcon-builder-self-hosted
./setup.sh          # asks for your public URL, generates every secret into .env
```

Open `.env` and set your SMTP server (`SMTP_HOST`, `SMTP_FROM`, and the
login it needs). Invitations and password resets go out through it; without
it the app tells you which variable is missing when you try. Add
`OPENAI_API_KEY` if you want knowledge bases (documents are embedded with
OpenAI). Then:

```bash
docker compose up -d
```

The `migrate` service creates the database schema, then web, worker and the
scheduler start. `./falcon` works from the checkout too.

On a laptop, `./setup.sh` with the default URL gives you
`http://localhost:3000` with nothing else to configure; file storage answers
on `http://localhost:9000`.

## What runs

| Service | Image | Role |
|---|---|---|
| `caddy` | `caddy:2-alpine` | TLS (automatic certificates) and reverse proxy. The only service that publishes ports. |
| `web` | `ghcr.io/neosky-ai/falcon-builder-web` | The application |
| `worker` | `ghcr.io/neosky-ai/falcon-builder-worker` | Runs workflows, processes documents, sends email. Reports its health (queues, Redis, database) so `docker compose ps` shows the real state |
| `scheduler` | `alpine` + curl | The scheduled jobs (triggers, timeouts, retention), see `crontab.template` |
| `migrate` | worker image | One-shot: pgvector extension + schema. Runs on every `up`; idempotent |
| `postgres` | `pgvector/pgvector:pg16` | The database |
| `redis` | `redis:7-alpine` | Job queues |
| `storage` | `chrislusf/seaweedfs` | S3-compatible file storage (profile `storage`, on by default). Replaced MinIO in September 2026, when MinIO archived its community edition and withdrew its public images |

Data lives in named volumes: `postgres-data`, `redis-data`, `storage-data`,
`caddy-data`. `falcon backup` saves the database, the stored files and `.env`
together; keep `.env` safe in any case — `CREDENTIAL_ENCRYPTION_KEY` in it
encrypts every stored integration credential and cannot be recovered.

## Configuring

Everything is in `.env`; `.env.example` documents each variable. The guides:

- [Email](docs/email.md) — SMTP for transactional mail; inbound email triggers
- [File storage](docs/storage.md) — the bundled SeaweedFS, or your own S3, R2, …
- [Sign-in](docs/auth.md) — accounts, invitations, password reset, Google and Microsoft sign-in with your own OAuth apps

Using your own reverse proxy: point it at the `web` container on port 3000,
set `HTTP_PORT`/`HTTPS_PORT`/`STORAGE_PORT` in `.env` to ports Caddy may
keep, or remove the `caddy` service from your copy of the Compose file.

## Updating

```bash
falcon upgrade  # or, in the checkout: git pull && ./upgrade.sh
```

`upgrade.sh` moves `FALCON_VERSION` in `.env`, pulls the images and rolls the
services (`migrate` applies schema changes first), then prints what ended up
running. It pulls the repository again itself, so the `git pull` is only needed
the first time — on a checkout from before the script existed, `./upgrade.sh`
would not be there yet. Pass a version to go somewhere else:
`./upgrade.sh v0.9.0`, or `./upgrade.sh latest` to follow every release.

That `.env` step is the one people miss doing it by hand: `setup.sh` writes the
file once and never overwrites it, so `git pull` moves `.env.example` and
leaves the release you actually run exactly where it was — pull and restart
without editing it and you re-fetch the version you were already on, with
everything reporting success. `docker compose images | grep falcon-builder`
shows which release is really running.

Read [UPGRADING.md](UPGRADING.md) before moving between versions — it lists the
changes that need a step from you.

## Getting help

- Something failing: `docker compose logs web worker migrate` — the app
  names the variable it is missing.
- Bugs and questions about this stack: open an issue in this repository.
- Security reports: see [SECURITY.md](SECURITY.md).

## License

The files in this repository (the Compose stack, scripts and documentation)
are licensed under [Apache-2.0](LICENSE). The Falcon Builder container images
this stack pulls are licensed separately under the Falcon Builder end-user
license, which governs their use.
