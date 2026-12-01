# Known limitations

What the system does not do today. Back to the [README](../README.md).

**Agents**
- The agents reason **only over the text of the ticket** (and the severity the Triage agent assigned). The Investigator does
  not read logs or metrics, so its analysis is a set of hypotheses, not a diagnosis. Paste real logs and stack traces into the
  ticket description to give it something to work with.
- The logs MCP server returns **simulated** data and nothing calls it. There is no database MCP server yet.
- There is no Executor agent and no human-approval (HITL) flow: nothing proposes or applies a remediation. An investigated
  ticket is simply `escalated`.
- The tests drive the graph with a fake model; there is no evaluation of real model output quality. An unrecognizable
  triage answer silently becomes `medium`.
- Agents run as background tasks inside the gateway process. If that process stops mid-run, the code has no recovery step
  and the ticket stays `investigating`.
- About 15 tickets can be analysed at once: each one holds a database connection until its agents finish and the pool has
  15 (5 plus 10 of overflow). Beyond that, requests wait 30 s and fail with `500`
  ([US-BE-003](../.claude/context/user_stories/epic_16_backend/US-BE-003_db_pool_background_tasks.md), not implemented).

**Access control**
- A single role: every signed-in user can do everything, including `DELETE /api/v1/tickets` (the dashboard asks for
  confirmation first).
- Tokens last `JWT_TTL_MINUTES` (default 60) with no refresh token, and the dashboard keeps the token in memory only, so a
  reload asks for a new sign-in.
- The failed-login rate limiter is **in memory**, per client IP and per process: it resets on restart and would not be shared
  across several gateway replicas, which would need a shared store.

**Operations**
- One host and one instance of each service: no high availability.
- Backups stay on the host's disk unless you copy them elsewhere; there is no off-host copy, encryption or point-in-time
  recovery ([`infra/backup/README.md`](../infra/backup/README.md)).
- A rollback restores images, not the schema; migrations must be written to be backward compatible
  ([`infra/deploy/README.md`](../infra/deploy/README.md#the-schema-limit)).
- The self-hosted runner is not ephemeral; that trade-off and its mitigations are explained in
  [`infra/runner/README.md`](../infra/runner/README.md).
- Container base images are pinned by tag (for example `python:3.11-slim`), not by digest; the Trivy scans are what catches
  a vulnerable rebuild.
- IPv4 only. The default certificate source is a local CA that each client must trust by hand.
- The external port-scan evidence for the firewall is documented as only half confirmed
  ([`infra/firewall/README.md`](../infra/firewall/README.md#external-validation-us-proxy-003-ac-5)).
- Linux only: the provisioning and operations scripts are Bash.
