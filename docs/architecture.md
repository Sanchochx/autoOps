# Architecture

How a ticket moves through the agents, and how the services and networks fit together. Back to the [README](../README.md).

## How a ticket flows

A ticket is created with a title and a description. Everything after that happens in the background, and the dashboard
follows it over REST (ticket table) and a WebSocket (agent console).

| Status | When | What happened |
|--------|------|---------------|
| **Open** | `POST /api/v1/tickets` returns `201` | The ticket is stored with a placeholder severity (`medium`; a `severity` sent by the client is ignored). The request does not wait for the agents; a background task starts. |
| **Investigating** | The task picks the ticket up | The graph runs: the **Triage agent** answers with one of `low`, `medium`, `high` or `critical` (an unrecognizable answer falls back to `medium`), then the **Investigator agent** receives the description plus that severity and writes root-cause hypotheses and what to check next. |
| **Escalated** | The graph finishes | The final severity and the Investigator's analysis are persisted (they survive a page reload) and the ticket is handed to a human. |

If the model call fails, the ticket returns to **Open**, its analysis is cleared and the console shows an error event.

While the graph runs, each step is broadcast as a JSON event (`ai_event`, with the node name and a message) to every
authenticated client connected to `/ws/stream`. The dashboard's agent console renders them live, and the ticket table
refreshes by polling (`VITE_TICKETS_POLL_INTERVAL_MS`, default 5 s).

```text
open ──► investigating ──► escalated
  ▲            │
  └── on failure (analysis cleared)
```

- The LangGraph graph is linear: `START → triage_node → investigator_node → END`
  ([`graph.py`](../services/ai-engine/ai_engine/graph.py)). It runs **in-process inside the `api-gateway` container**; there
  is no separate AI-engine service.
- The Investigator has an injection point for technical context (logs, metrics) coming from MCP servers, but the gateway
  does not pass one today, so it works from the ticket text alone.
- The **logs MCP server** ([`services/mcp-servers/logs_server`](../services/mcp-servers/README.md)) is deployed and reachable
  from the gateway over a private network. It exposes two read-only tools, `get_system_logs` and `get_db_metrics`, that
  return **simulated** data. Nothing calls them yet.
- `pending_approval` and `resolved` exist in the ticket model but no agent sets them.


## Services and networks

Everything runs from one Compose file ([`docker-compose.yml`](../docker-compose.yml)). **Traefik is the only service that
publishes host ports**; the dashboard and the API share one origin behind it.

```mermaid
flowchart LR
    user(["Browser"])
    llm(["LLM API<br/>OpenAI-compatible"])
    gh(["GitHub / GHCR"])

    subgraph edge_net["edge_net: bridge, NOT internal (Internet egress)"]
        traefik["Traefik<br/>HTTPS + HSTS<br/>the only published ports"]
        frontend["frontend<br/>Nginx serving the React build"]
    end

    gateway["api-gateway<br/>FastAPI REST + WebSocket<br/>LangGraph agents in-process<br/>member of edge_net, backend_net and mcp_net"]

    subgraph backend_net["backend_net: internal"]
        postgres[("PostgreSQL")]
    end

    subgraph mcp_net["mcp_net: internal"]
        mcp["mcp-logs<br/>MCP server, simulated data"]
    end

    subgraph runner_net["runner_net: separate Compose project, Internet egress only"]
        runner["self-hosted runner<br/>no Docker socket"]
    end

    spool[["deploy spool on the host<br/>inbox rw / outbox ro"]]

    user -->|"HTTP 80 redirects to HTTPS 443"| traefik
    traefik -->|"/"| frontend
    traefik -->|"/api and /ws"| gateway
    gateway --> postgres
    gateway -.->|"reachable, not called yet"| mcp
    gateway -->|"reasoning requests"| llm
    runner -->|"outbound HTTPS"| gh
    runner -->|"writes the request"| spool
    spool -.->|"status, read-only"| runner
```

| Network | Internal | Members | Why |
|---------|----------|---------|-----|
| `edge_net` | no | `traefik`, `frontend`, `api-gateway` | The only network with Internet egress for the stack: the gateway needs the LLM API, and Traefik needs ACME when `TLS_MODE=acme`. Traefik has a fixed address here, and it is the only peer whose `X-Forwarded-*` headers the gateway trusts. |
| `backend_net` | **yes** | `postgres`, `api-gateway`, and the `migrate` job | PostgreSQL has no route to the Internet or to the host. |
| `mcp_net` | **yes** | `mcp-logs`, `api-gateway` | The MCP server is reachable only from the gateway. |
| `runner_net` | no | the self-hosted runner | Defined in [`infra/runner/docker-compose.yml`](../infra/runner/docker-compose.yml), a Compose project of its own, so a runner failure never touches the stack. It shares no network with the application. |

- **Routing:** `Host(DOMAIN)` is the only host Traefik answers. `/api` and `/ws` go to the gateway (REST under
  `/api/v1`, WebSocket at `/ws/stream`); everything else goes to the frontend
  ([`routes.yml`](../infra/traefik/dynamic/routes.yml)). Details in [`infra/traefik/README.md`](../infra/traefik/README.md).
- **The runner never touches Docker.** It leaves a deploy request in a spool directory and the host, not GitHub, validates
  and applies it. See [`infra/runner/README.md`](../infra/runner/README.md) and [`infra/deploy/README.md`](../infra/deploy/README.md).
- **MCP isolation is a design rule** ([`.claude/CLAUDE.md`](../.claude/CLAUDE.md)): the AI engine must not connect to PostgreSQL
  or run OS commands, only reach infrastructure through MCP servers. Today the gateway persists tickets itself and the agents
  only receive the ticket text, so the rule holds trivially; the MCP path is where it will matter once the Investigator uses it.
- `docker-compose.dev-db.yml` is an optional development override that publishes PostgreSQL on the host loopback only; it is
  not used in production.

## Key principles

- **Twelve-Factor (zero hardcoding):** credentials, keys, URLs and ports are always read from environment variables (`.env`).
- **MCP isolation:** the AI engine never connects directly to PostgreSQL nor runs system commands; all infrastructure interaction goes through authorized MCP servers.
- **Cloud-native logging:** all services emit logs to stdout/stderr; no local files are written or rotated.
