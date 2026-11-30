# US-BE-003: Do Not Hold Database Connections While the Agents Work

**Epic:** 16 — Backend Ticket Lifecycle
**Priority:** MEDIUM
**Estimate:** 3 pts
**Dependencies:** US-BE-002
**Status:** Pending (documented as a known limitation; not started)

---

## User Story

**As** an SRE operator,
**I need** the gateway to keep answering while many tickets are being analysed,
**so that** a burst of incidents does not turn into `500` errors on the dashboard.

---

## Context

- **Symptom (2026-11-29, full stack of release `f8d4818` on a 2 GiB VM, load test of US-AWS-001 AC-4):** with 50 tickets created at once, `GET` and `POST /api/v1/tickets` answered `500` after 30 s: `QueuePool limit of size 5 overflow 10 reached, connection timed out`. With batches of 10 there were no errors.
- **Measured:** with 10 tickets in flight, `pg_stat_activity` showed 10 connections `idle in transaction`, falling one by one as the tickets finished.
- **Cause (from the code, FastAPI 0.165.0 of the published image):** in `create_ticket`, `session.refresh()` opens a new transaction after the commit, and the request's session (`get_db_session`, a dependency with `yield`) is closed only after the response **and its background tasks**, i.e. after the agents finish. `process_ticket_with_ai` uses a session of its own that returns its connection on commit while the graph runs.
- **Consequence:** about 15 simultaneous analyses take the whole pool (SQLAlchemy defaults: 5 plus 10 of overflow). It is a limit of the application: the host had memory left and nothing was killed.
- **Until it is fixed:** known limitation in `README.md`; the AWS demo is kept to about 10 tickets at once.

---

## Acceptance Criteria

> Work ONE AT A TIME, in order. Mark `[x]` when each one is done and pause at the final checkpoint before closing the US.

- [ ] **AC-1: Reproduction**
  - A test that fails with the current code: while a background analysis is blocked, the request that created its ticket holds no connection of the pool.
  - **Verification:** red before the fix, for that reason.

- [ ] **AC-2: Release the Connection Before the Agents Run**
  - The request's session ends before the background task starts (to evaluate: `Depends(..., scope="function")`, closing it explicitly, or scheduling the task outside the request), and `process_ticket_with_ai` holds no transaction while the graph runs. Lifecycle and API unchanged.
  - **Verification:** AC-1 green; the existing tests stay green; with 50 tickets in flight there is no `idle in transaction` connection per ticket and no `500`.

- [ ] **AC-3: Bounded Concurrency and Configurable Pool**
  - To decide with the user: a limit of simultaneous analyses, and pool size and timeout read from the environment (`.env.example`).
  - **Verification:** 50 tickets at once end `escalated`, the API keeps answering meanwhile, and the memory of the gateway is recorded. The limitation is removed from `README.md` and `infra/terraform/README.md`.

---

## Technical Notes

- Raising the pool size alone only moves the limit and uses more PostgreSQL memory.
- The analyses also share the thread pool: the nodes call `model.invoke` synchronously.
