# AutoOps

**Self-hosted, multi-agent SRE platform: it triages incident tickets and proposes root-cause hypotheses, streaming the agents' output live.**

[![CI](https://github.com/Sanchochx/autoOps/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Sanchochx/autoOps/actions/workflows/ci.yml)
[![License: not specified](https://img.shields.io/badge/license-not%20specified-lightgrey)](#license)

![AutoOps dashboard with the new ticket form, the agent console showing the triage severity and the root cause hypotheses, and a ticket table with one escalated ticket](docs/img/app-dashboard-agent-console.png)

*Dashboard during the AWS demo: a ticket triaged as high, with the agents' output in the console.*

## What it does

Every incident ticket needs the same first pass: judge its severity and decide what to check. AutoOps automates it. An operator
opens a ticket and two [LangGraph](https://langchain-ai.github.io/langgraph/) agents process it in the background:

1. **Triage** classifies the severity (`low`, `medium`, `high` or `critical`).
2. **Investigator** writes root-cause hypotheses and what to check next.

Each step streams to the browser over a WebSocket; the result is stored and the ticket is escalated to a human.

**Scope.** The agents reason only over the ticket text. The logs MCP server is deployed but returns simulated data and nothing
calls it yet; the Executor and human-approval flow are not built. See [known limitations](docs/limitations.md).

## Demo

![Analysis dialog labelled AI-generated, listing four root cause hypotheses and the technical information to check for a ticket about 502 errors](docs/img/app-analysis-result.png)

*Example output for the ticket "API returns 502 since the last deploy". The hypotheses are an example, not a real diagnosis.*

## Architecture

Agent flow:

```mermaid
flowchart LR
    open(["open"]) --> triage["Triage agent<br/>severity"]
    triage --> investigator["Investigator agent<br/>root-cause hypotheses"]
    investigator --> escalated(["escalated<br/>severity and analysis stored"])
    triage -.->|"model error"| open
    investigator -.->|"model error"| open
    triage -.-> ws["WebSocket events<br/>agent console"]
    investigator -.-> ws
```

Services (one [`docker-compose.yml`](docker-compose.yml); only Traefik publishes ports):

```mermaid
flowchart LR
    user(["Browser"]) -->|"HTTPS"| traefik

    subgraph edge_net["edge_net: Internet egress"]
        traefik["Traefik<br/>TLS, HSTS"]
        frontend["frontend<br/>Nginx, React build"]
    end

    gateway["api-gateway<br/>FastAPI, LangGraph in-process"]

    subgraph backend_net["backend_net: internal"]
        postgres[("PostgreSQL")]
    end

    subgraph mcp_net["mcp_net: internal"]
        mcp["mcp-logs<br/>simulated data"]
    end

    traefik -->|"/"| frontend
    traefik -->|"/api, /ws"| gateway
    gateway --> postgres
    gateway -.->|"not called yet"| mcp
    gateway --> llm(["OpenAI-compatible API"])
```

Ticket lifecycle, networks and routing: [docs/architecture.md](docs/architecture.md).

## Tech stack

| Layer | Technology |
|-------|------------|
| Backend | Python 3.11, FastAPI (REST, WebSocket), Pydantic, SQLAlchemy (async), Alembic |
| Agents | LangGraph, LangChain (`ChatOpenAI`), MCP Python SDK |
| Data | PostgreSQL 15 |
| Frontend | React, Vite, TypeScript (strict), TailwindCSS, Zustand |
| Edge | Traefik v3; self-signed local CA or Let's Encrypt |
| Infrastructure | Docker Compose, Terraform (AWS), Ubuntu Server 26.04, idempotent Bash provisioning |
| CI/CD | GitHub Actions, GHCR, Trivy, pip-audit, npm audit, ruff, shellcheck |
| Tests | pytest, Vitest, `terraform test`, Bash test scripts |

## Engineering decisions

- **Hardened containers.** Every service drops all capabilities and sets `no-new-privileges`; PostgreSQL adds back five and Traefik one.
  All but PostgreSQL run with a read-only root filesystem. No container mounts the Docker socket.
- **TLS with no silent default.** HTTP redirects to HTTPS with HSTS. `TLS_MODE` must be set explicitly, and CI checks that a missing value is rejected.
- **Bounded OpenAI spend.** The demo guide requires a [dedicated key](infra/terraform/README.md#72-openai-key) with an enforced USD 5
  project limit and no auto-recharge. These are account settings, not code, and the cut-off is not instantaneous.
- **Least privilege.** Internal networks for PostgreSQL and MCP, read-only CI tokens except in `publish`, a runner without Docker
  access, and a restricted IAM user for Terraform.

Where each control is implemented: [docs/security.md](docs/security.md).

## Deployment on AWS

There is **no live demo: it was destroyed on purpose** after the run. To reproduce it, follow the guide in
**[infra/terraform/README.md](infra/terraform/README.md)**.

Terraform creates 14 resources in `us-east-2`: VPC, subnet, internet gateway, route table, route and association, security group
with its five rules, key pair and one `t3.small` instance, whose root volume is an encrypted gp3 disk. The stack runs on it with Docker Compose, behind
Traefik with a Let's Encrypt certificate and a DuckDNS name.

![EC2 console with one t3.small instance running in us-east-2a, three of three status checks passed and the public address covered](docs/img/aws-instance-running.png)

*The demo instance running.*

![docker compose ps output with api-gateway, frontend, mcp-logs, postgres and traefik healthy, and only traefik publishing ports 80 and 443](docs/img/app-compose-healthy.png)

*Five healthy services. The four AutoOps images are pinned by commit SHA; PostgreSQL uses its upstream tag.*

**Why ephemeral.** The goal is to show the platform for a few hours at minimal cost, with nothing left billing. The first action of
the [first boot](infra/terraform/first_boot.sh) arms a timer that powers the instance off at a fixed deadline (4 h by default). A shutdown
*terminates* the instance, which deletes its disk and releases its IP. The final `terraform destroy` removes the rest.

![Instance state log going from running to terminated with the reason Client.InstanceInitiatedShutdown](docs/img/sec-auto-terminate.png)

*Self-termination in the 1-hour rehearsal, not in the demo itself.*

**Security controls**

| Control | Implementation | Evidence |
|---------|----------------|----------|
| IMDSv2 required | `http_tokens = "required"`, hop limit 1 | [Code](infra/terraform/compute.tf), `terraform test` |
| No IAM role on the instance | No instance profile | Screenshot below |
| SSH from one address | Port 22 only from a validated `/32` | Screenshot below |
| Restricted egress | TCP 80 and 443 only | Screenshot below |
| Encrypted disk | gp3, deleted on termination | [Code](infra/terraform/compute.tf), `terraform test` |
| Minimal IAM user | One region, `t3.small`, tagged resources only for changes | [Policy](infra/terraform/iam-policy.json) |
| Production Let's Encrypt certificate | ACME HTTP-01 ([guide, phase 8](infra/terraform/README.md#8-production-certificate-and-checks)) | Smoke test, against the system trust store |
| HSTS | 300 s in the demo, one year by default | Smoke test |
| Protected API | `401` without a token | Smoke test |
| Internal ports closed | Only Traefik publishes ports | Port check |

![Security tab of the instance: no IAM role, inbound ports 22, 80 and 443 with the SSH source covered, outbound ports 80 and 443](docs/img/sec-network-rules.png)

*Security group: SSH from the operator's address only, web from anywhere, egress limited to 80 and 443.*

![Terminal with the smoke test passing its six checks and a port check with 22, 80 and 443 open and 2375, 5001, 5432, 8000, 8080 and 8082 closed](docs/img/sec-smoke-ports.png)

*Smoke test and port check, run from the operator's machine: port 22 is reachable only from the operator's IP.*

**What was not verified in this run:** 10 concurrent tickets, the OpenAI spend cut-offs, the automatic 4-hour shutdown in the real
demo (only the 1-hour rehearsal), and recovery after a restart.

**Actual cost:** pending confirmation in Cost Explorer.

## CI/CD

- [`ci.yml`](.github/workflows/ci.yml): tests, linters, dependency audits, Trivy, Terraform and Compose checks. A push to `main` then
  publishes the four images to GHCR, tagged with the commit SHA.
- [`deploy.yml`](.github/workflows/deploy.yml): waits for that CI and leaves a request for a self-hosted host, which applies it with
  backup, smoke test and rollback. It needs a registered runner and is not used on AWS.

![GitHub Actions run on main with every CI job green, followed by the ci gate and the publish job](docs/img/ci-pipeline-green.png)

*CI of the commit deployed in the demo: every job green and images published.*

Full pipeline: [docs/ci-cd.md](docs/ci-cd.md).

## Run it locally

Linux with Docker Compose, `openssl`, `sudo` and an OpenAI API key.

```bash
git clone https://github.com/Sanchochx/autoOps.git autoops && cd autoops
cp .env.example .env      # set DB_PASSWORD, JWT_SECRET (openssl rand -hex 32), OPENAI_API_KEY and AI_MODEL_NAME
sudo APP_DIR="$PWD" TLS_DIR="$PWD/tls" ./scripts/provision/65_tls.sh    # local CA and certificate
docker compose up -d --build --wait
docker compose --profile tools run --rm migrate
scripts/ops/create_user.sh                                              # first dashboard user
echo "127.0.0.1 autoops.local" | sudo tee -a /etc/hosts
```

Open `https://autoops.local`. Trusting the local CA, tests and host deployment: [docs/development.md](docs/development.md).

## Repository structure

```text
apps/            frontend (React dashboard) and api_gateway (FastAPI, Alembic)
services/        ai-engine (LangGraph agents) and mcp-servers (simulated logs server)
infra/           Terraform, Traefik, SSH, firewall, systemd, backups, CI, runner, deploy
scripts/         provision (host bootstrap), ops (backup, deploy, smoke test), ci (guards and tests)
tests/           pytest suite
docs/            Detailed documentation and images
.claude/         Project standards, user stories and plan
```

## Documentation

| Topic | Document |
|-------|----------|
| Architecture and ticket lifecycle | [docs/architecture.md](docs/architecture.md) |
| Security and authentication | [docs/security.md](docs/security.md) |
| CI/CD pipeline | [docs/ci-cd.md](docs/ci-cd.md), [infra/ci](infra/ci/README.md), [infra/deploy](infra/deploy/README.md) |
| Local set-up, tests and operations | [docs/development.md](docs/development.md) |
| AWS demo | [infra/terraform](infra/terraform/README.md) |
| Host provisioning | [infra](infra/README.md) |
| Known limitations | [docs/limitations.md](docs/limitations.md) |
| User stories and plan | [Implementation plan](.claude/context/IMPLEMENTATION_PLAN.md) |

## Roadmap

Nothing below exists yet.

- [ ] Close [US-AWS-001](.claude/context/user_stories/epic_17_aws_demo/US-AWS-001_terraform_demo.md): real cost and pending checks.
- [ ] Release database connections while the agents work ([US-BE-003](.claude/context/user_stories/epic_16_backend/US-BE-003_db_pool_background_tasks.md)).
- [ ] Investigator using MCP tools with real logs and metrics; a database MCP server.
- [ ] Executor agent with human approval.
- [ ] Role-based access and a shared store for the login rate limiter.
- [ ] Prometheus and Grafana; Ansible; Kubernetes.

## License

The repository has no license file, so no license is granted: default copyright applies.

```text
+============================================================================+
   _____                  __               ____           
  / ___/____ _____  _____/ /_  ____       / __ \___ _   __
  \__ \/ __ `/ __ \/ ___/ __ \/ __ \     / / / / _ \ | / /
 ___/ / /_/ / / / / /__/ / / / /_/ /    / /_/ /  __/ |/ / 
/____/\__,_/_/ /_/\___/_/ /_/\____/____/_____/\___/|___/  
                                 /_____/                  

               .-"""-.
             _/-=-.   \
            (_|a a/   |_
             / "  \   ,_)
        _    \`=' /__/
       / \_  .;--'  `-.
       \___)//      ,  \
        \ \/;        \  \
         \_.|         | |
          .-\ '     _/_/
        .'  _;.    (_  \
       /  .'   `\   \\_/
      |_ /       |  |\\
     /  _)       /  / ||
    /  /       _/  /  //
    \_/       ( `-/  ||
              /  /   \\ .-.
              \_/     \'-'/
                       `"`
+============================================================================+

> _
```

