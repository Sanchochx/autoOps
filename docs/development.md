# Development and operations

Local set-up, tests, host deployment and project workflow. Back to the [README](../README.md).

## Prerequisites

**AutoOps runs on Linux only**, with Docker Compose (tested on Ubuntu Server, on bare metal or in a VM).

- Docker Engine with the Compose plugin
- `git`, `openssl`, `curl` and `sudo` (the TLS script needs root)
- An LLM API key (`OPENAI_API_KEY`; the AI engine uses `ChatOpenAI`, optionally against another OpenAI-compatible
  endpoint through `OPENAI_BASE_URL`)
- To run the tests from the host: Python 3.11+ and Node.js 22 (see `apps/frontend/.nvmrc`)

> **Windows and macOS are not supported.** The provisioning and operations scripts are Bash, and the TLS script
> needs root on Linux.

## Quickstart (Docker Compose behind Traefik, HTTPS)

```bash
# 1. Get the code and the configuration
git clone https://github.com/Sanchochx/autoOps.git autoops && cd autoops
cp .env.example .env
```

```bash
# 2. Edit .env. At least: DB_PASSWORD, JWT_SECRET (openssl rand -hex 32), OPENAI_API_KEY, AI_MODEL_NAME (e.g. gpt-4o-mini),
#    DOMAIN (default autoops.local), TLS_MODE=selfsigned, PUBLIC_SCHEME=https
#    DATABASE_URL in .env.example is only for host-side tools; Compose builds its own from DB_*.
```

```bash
# 3. Local certificate authority + server certificate (TLS_MODE=selfsigned). Writes ./tls
sudo APP_DIR="$PWD" TLS_DIR="$PWD/tls" ./scripts/provision/65_tls.sh
```

```bash
# 4. Start the stack and apply the database migrations (`up` does NOT migrate)
docker compose up -d --build --wait
docker compose --profile tools run --rm migrate
```

```bash
# 4b. Create the first dashboard user. Username and password are typed at a prompt (no echo);
#     they are never read from .env, the environment or the command line.
scripts/ops/create_user.sh
```

```bash
# 5. Make the domain resolve and trust the local CA (on the machine that runs the browser)
echo "127.0.0.1 autoops.local" | sudo tee -a /etc/hosts        # use the VM's IP if the browser is elsewhere
sudo cp tls/ca/ca.crt /usr/local/share/ca-certificates/autoops-local-ca.crt && sudo update-ca-certificates
# Firefox keeps its own store; see infra/traefik/README.md ("Trusting the local CA").
```

Open `https://autoops.local`, sign in with the user from step 4b, create a ticket and watch the agents in the console. It goes **Open → Investigating →
Escalated**, with the Investigator's analysis in the table (persisted in the database, so it survives a reload).
If the AI call fails, the ticket returns to **Open** and the console shows the error; check
`docker compose logs api-gateway`.

## Running the tests

```bash
# Backend (Python 3.11): no network and no database needed
python3 -m venv venv && source venv/bin/activate
pip install -r apps/api_gateway/requirements-dev.txt -r services/ai-engine/requirements.txt -r services/mcp-servers/logs_server/requirements.txt
pytest tests -v

# Frontend (Node version in apps/frontend/.nvmrc)
cd apps/frontend && npm ci && npm test && npm run lint && npm run typecheck && npm run build && cd ../..

# Deploy tooling and CI guards: standalone Bash tests that use fake docker/curl, nothing touches a real stack
for t in scripts/ci/test_*.sh; do bash "$t" || break; done

# Static analysis, as CI runs it
pip install ruff==0.17.4 && ruff check .
git ls-files -z '*.sh' | xargs -0 shellcheck --severity=warning
```

CI runs all of this on every pull request, plus the dependency audits, the Trivy scans and the image builds
([`infra/ci/README.md`](../infra/ci/README.md) lists every job and how to reproduce it). Against a running stack, two
checks go through HTTPS the way a client does:

```bash
# Post-deploy smoke test (read-only requests; the deploy runs the same script on the host)
SMOKE_DOMAIN=autoops.local SMOKE_HTTPS_PORT=443 SMOKE_HEALTH_PATH=/api/v1/health SMOKE_PROTECTED_PATH=/api/v1/tickets SMOKE_CACERT=tls/ca/ca.crt scripts/ops/smoke_test.sh
# End to end: HTTP redirect, login, a ticket over HTTPS and the agent events over WSS (asks for a dashboard user's credentials)
E2E_CONNECT_ADDR=127.0.0.1 python scripts/ops/e2e_https.py --ca tls/ca/ca.crt
```

## Deploying to a host

AutoOps is built and exercised on an Ubuntu Server 26.04 VM (VirtualBox); the host docs below record the drills that were run.
The pieces are independent and each one has its own README, which is the source of truth; this is the map.

1. **Provision the host** (users, SSH, fail2ban, UFW, Docker, systemd units, optional runner). Idempotent, and
   `verify.sh` fails if any control has drifted. The full cycle, variables and the SSH lock-out protection are in
   [`infra/README.md`](../infra/README.md).
   ```bash
   sudo ./scripts/provision/bootstrap.sh --env-file provision.env
   sudo ./scripts/provision/verify.sh --env-file provision.env
   ```
2. **Choose the certificate source.** `TLS_MODE=selfsigned` for a local CA, `TLS_MODE=acme` for Let's Encrypt (needs a
   public `DOMAIN` and ports 80 and 443 reachable). See [`infra/traefik/README.md`](../infra/traefik/README.md).
3. **Optional: register the self-hosted runner** by setting `RUNNER_REPO_URL` in `.env`. See
   [`infra/runner/README.md`](../infra/runner/README.md).
4. **Continuous delivery.** With the runner in place, a push to `main` with a green CI deploys itself: wait for CI and the
   published images, hand a request to the host, apply with a backup, migration, health check and smoke test, roll back on
   failure. The flow is the [pipeline above](ci-cd.md); the host-side contract, status codes, what to do on each red
   run, manual deploys and rollbacks are in [`infra/deploy/README.md`](../infra/deploy/README.md#continuous-delivery-us-cicd-005).
   The GitHub settings that are not in the repository (the `production` environment, branch protection on `ci`) are listed in
   [`infra/ci/README.md`](../infra/ci/README.md#branch-protection-manual-github-settings-are-not-in-the-repository).
5. **Backups and restore:** [`infra/backup/README.md`](../infra/backup/README.md).

The definitive commands are documented in [`.claude/CLAUDE.md`](../.claude/CLAUDE.md#key-commands).

### Running a published commit by hand

CI publishes the images to GHCR from `main`, tagged with the commit SHA. To run a given commit:

```bash
export IMAGE_REPOSITORY=ghcr.io/<owner>/autoops IMAGE_TAG=<full commit SHA>   # also settable in .env
docker compose pull && docker compose up -d --no-build
```

Without those variables `docker compose up -d --build` builds locally and tags `autoops/<service>:dev`. See
[`infra/ci/README.md`](../infra/ci/README.md#images-us-cicd-002).

### Database migrations (Alembic, from the monorepo root)

```bash
alembic -c apps/api_gateway/alembic.ini upgrade head     # apply migrations
# Under Docker Compose `up` does NOT migrate; run: docker compose --profile tools run --rm migrate
alembic -c apps/api_gateway/alembic.ini current          # current revision
alembic -c apps/api_gateway/alembic.ini revision --autogenerate -m "description"
```

Requires `DATABASE_URL` (`postgresql+asyncpg://...`) in `.env`.

## Workflow (SDD)

The project follows Spec-Driven Development: one user story at a time, acceptance criteria one by one, and a mandatory checkpoint before moving on.

- [Implementation plan](../.claude/context/IMPLEMENTATION_PLAN.md)
- [Task execution workflow](../.claude/context/TASK_EXECUTION.md)
- [Architecture and standards guide](../.claude/CLAUDE.md)

### Branches

| Branch | Purpose |
|------|-----------|
| `main` | Production / deployment-ready code |
| `develop` | Feature integration |
| `feature/descriptive-name` | New features |
| `fix/bug-name` | Bug fixes |
