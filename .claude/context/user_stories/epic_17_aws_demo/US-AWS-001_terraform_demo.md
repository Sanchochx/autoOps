# US-AWS-001: Ephemeral AWS Demo Deployment with Terraform

**Epic:** 17 — AWS Demo Deployment
**Priority:** MEDIUM
**Estimate:** 8 pts
**Dependencies:** US-PROXY-002, US-CICD-002, US-SYS-002
**Status:** In progress. Run end to end on AWS on 2026-11-30 and destroyed; real cost and the points under "Not observed" pending

---

## User Story

**As** a DevOps engineer,
**I need** to create, show and destroy a minimal AWS deployment of AutoOps with Terraform,
**so that** I can demonstrate the platform on a public HTTPS URL for a few hours at the lowest cost, with no secret in Git, in Terraform or in its state, and nothing left billing if I forget about it.

---

## Run of 2026-11-30

The guide ([`infra/terraform/README.md`](../../../../infra/terraform/README.md)) was run end to end on the operator's account, in `us-east-2`:

- **Rehearsal (1 hour):** the instance terminated itself, `Client.InstanceInitiatedShutdown`. Cost: about USD 0.03.
- **Demo (4-hour deadline):** gates 6, 7 and 8 passed.
- **Phase 10:** `terraform destroy` (14 resources), empty `terraform state list`, every line of the leftovers check `ok`.
- **Real cost of the demo:** pending confirmation in Billing → Cost Explorer.
- **Organization:** its service control policies deny `iam:CreateLoginProfile` (so there is no `autoops-demo-viewer`; the console is used with the operator's normal session) and EC2 in every region except `us-east-2`. EC2 Global View is not applicable: it requires the paid plan.
- **Found:** the SSH source address AWS sees can differ from `checkip.amazonaws.com`; new route tables, security groups and routes can end in `UnknownError` (an empty 400) in the wait after their creation and stay tainted. Both are in the guide. To read the address, port 22 was opened by hand, outside Terraform, to any address, key-only, during the rehearsal (the method is not recorded), and the `/32` was then applied with the address read.
- **Not observed:** 10 concurrent tickets, the cut-offs of the LLM provider, the automatic shutdown after 4 hours in the real demo (observed in the 1-hour rehearsal), recovery after a restart.

---

## Decisions

- **One EC2 instance, `us-east-2`, `t3.small` (2 GiB), gp3 16 GB encrypted, Ubuntu 26.04 amd64.** `docker-compose.yml` defines no memory limits, so the full stack was measured on a local Ubuntu 26.04 VM with 1,962 MiB and no swap (2026-11-29, release `f8d4818`): 623 MiB used idle and, at the worst moment of the load test, 1,067 MiB used (895 available). 2 GiB is enough; 1 GiB (`t3.micro`) is not. The published images are amd64 only, which rules out Graviton.
- **`us-east-2` instead of `us-east-1`:** a service control policy of the AWS organization denies EC2 in every region except `us-east-2`. An SCP cannot be overridden from IAM.
- **Minimal VPC owned by Terraform:** one public subnet, an internet gateway and a route table. No NAT gateway, load balancer, RDS, Elastic IP or IPv6. Nothing depends on a default VPC.
- **Security group:** 80 and 443 from anywhere (80 is required by ACME HTTP-01), 22 only from `admin_cidr`. Egress limited to TCP 80/443. `admin_cidr` has no default, must be a `/32` and rejects `0.0.0.0/0`. The operator's IP is dynamic: it is passed on every run, and a later `apply` updates the rule in place without touching the instance.
- **No IAM role on the instance, IMDSv2 required with hop limit 1** (containers cannot reach the metadata service).
- **Identities.** Root (MFA, no access keys) creates the account, the policy and the user, corrects the policy if needed, removes them at the end and is otherwise kept for emergencies. `autoops-demo` (access key, no console) runs Terraform. A third, read-only `autoops-demo-viewer` with a console was planned and is not applicable: an SCP denies `iam:CreateLoginProfile`. The console is looked at with the operator's normal session.
- **Budget of USD 5 a month that excludes credits and refunds**, with alerts on actual cost at 20 % and 80 %: counting the credits would hide the spending. It warns hours late and stops nothing; the automatic termination is the brake.
- **Pull, never build.** The repository is cloned anonymously at commit `image_tag` and the images come from GHCR (public) with the same SHA. **The SHA must be a `main` commit that already contains this story** (it ships the `.env` script), so the demo uses the merge commit or a later one. Merging also starts `deploy.yml` for the self-hosted runner; the AWS host never registers a runner.
- **`bootstrap.sh` is not used.** `10_users.sh` requires an administrator with a password and `20_ssh.sh` reverts itself unless confirmed, so it cannot run unattended. First boot reuses `60_docker.sh` (verified key, hardened `daemon.json`); the security group takes the place of UFW. Ubuntu cloud images keep passwordless sudo for `ubuntu`: accepted for a host that lives a few hours.
- **HTTPS with DuckDNS and Let's Encrypt HTTP-01**, with no code change: `TLS_MODE=acme`, `PUBLIC_SCHEME=https`. The address is set by hand on the DuckDNS site, so its token is never stored. `duckdns.org` is on the Public Suffix List (own certificate quota); `sslip.io` is not and is the fallback. The host name and the ACME e-mail are typed on the host and are not written to the repository.
- **Secrets are created on the instance** by an interactive script: random `DB_PASSWORD` and `JWT_SECRET`, `OPENAI_API_KEY` typed without echo. Terraform variables (even `sensitive`) and `user_data` are ruled out because both end up in the state. The demo uses its own OpenAI key, revoked when the demo ends, on a prepaid balance of at most USD 5 without auto-recharge. Neither that cut-off nor the enforced limit of a project (429 `project_spend_limit_exceeded`, OpenAI documentation, 2026-11-30) is instantaneous, so a small overshoot is accepted; without an enforced project limit the real ceiling is the balance of the whole account. The operator checks both settings on the screen.
- **Automatic termination is set by the instance itself.** `instance_initiated_shutdown_behavior = "terminate"` plus a systemd timer that checks every minute an absolute deadline (`auto_terminate_hours`, default 4) and the uptime, installed as the first action of first boot; if it cannot be armed the host powers off at once. An `OnCalendar=` timer with `Persistent=` was tried first and discarded: once it has fired it does not fire again on the next boot. `terminate` also deletes the root volume and releases the public IPv4. The deadline survives reboots and a clock that is moved back. **Any** `poweroff` from inside terminates the instance; a `reboot` does not. EventBridge Scheduler is ruled out because it needs an IAM role. **Limit:** it cannot fire if cloud-init does not run or the OS hangs, so checking in the console is still part of the procedure.
- **After an automatic termination `terraform destroy` is still required** to remove the VPC, the security group and the key pair (none of them is billed).
- **Local Terraform state.** No S3 backend: the bucket would outlive the demo. Losing the state means deleting by tag, so everything is tagged `Project=autoops-demo`.
- **Validation before the AWS account exists.** `terraform plan` needs credentials (the AMI is looked up in SSM), so it cannot run before creating the account. Until then: `fmt`, `validate` and `terraform test` with a mocked provider, which need neither an account nor credentials. The real `plan` is the first step after creating the account and before any `apply`.
- **`AWS-0104` is accepted in `.trivyignore`** with the justification the policy requires. Limiting the ports does not clear it (tested with Trivy 0.70.0): the rule looks at the destination, and GHCR, Docker Hub, GitHub, apt, Let's Encrypt and OpenAI have no fixed ranges.
- **Out of scope:** remote state, deploying to AWS from GitHub Actions, backups, monitoring, several environments, Ansible, Kubernetes.

---

## Acceptance Criteria

> Work ONE AT A TIME, in order. Mark `[x]` when each one is done and pause at the final checkpoint before closing the US.

- [x] **AC-1: Terraform Definition**
  - `infra/terraform/` with `versions.tf` (pinned), `variables.tf`, `network.tf`, `compute.tf`, `outputs.tf`, `terraform.tfvars.example` and the committed `.terraform.lock.hcl`, implementing the decisions above. Variables are validated (`admin_cidr`, `image_tag` as a 40-character SHA, `auto_terminate_hours` between 1 and 12, default 4). The AMI comes from Canonical's public SSM parameter, and a newer AMI never replaces a running instance. `default_tags` sets `Project=autoops-demo`.
  - `.gitignore` adds `*.tfvars`, `*.tfvars.json`, `*.tfplan`, `.terraform/`, `override.tf` and `*_override.tf` (state files are already ignored).
  - **Verification:** `terraform fmt -check`, `terraform validate` and `terraform test` (mocked provider) pass without AWS credentials. The tests cover: SSH only from `admin_cidr`, a wide or invalid CIDR rejected, invalid SHA and hours rejected, shutdown behaviour `terminate`, root volume encrypted and deleted on termination, IMDSv2 with hop limit 1. `git check-ignore` confirms every pattern and that the lock file and the example are not ignored.
  - **Evidence status:** Terraform 1.17.2, provider `hashicorp/aws` 6.74.0: `fmt -check` and `validate` clean; `terraform test` 17/17 with no credentials; 19 mutations of the code (open SSH, extra port, `stop` instead of `terminate`, unencrypted or kept volume, IMDSv1, hop limit 2, missing tag, weakened validations, instance replaced by a new AMI or zone...) each turn it red. `git check-ignore` as expected. Trivy 0.70.0 reports only `AWS-0104` (twice), to be suppressed in AC-5; until then `trivy-config` is red. Real `apply` and `destroy` of the 14 resources: run of 2026-11-30. That the instance has no IAM role is not asserted by a test (the attribute is unknown in a mocked plan); the policy has no `iam:PassRole`. `image_tag` and `auto_terminate_hours` are validated but only used from AC-3 on. The availability zone is chosen among those that offer the instance type, which adds `ec2:DescribeInstanceTypeOfferings` to the policy.

- [ ] **AC-2: Least-Privilege IAM User**
  - `infra/terraform/iam-policy.json` with the policy in the Technical Notes, and the procedure in the README: root (MFA, no access keys) only to create the account, the policies and the users, to correct or remove them and for emergencies; a second, read-only user with MFA for the console (**not applicable since 2026-11-30**, SCP); `aws configure --profile autoops-demo`; deactivate the key when finished.
  - **Verification:** action names, resource types and condition keys checked against the AWS Service Reference. On the real account: `plan`, `apply`, an SSH CIDR change and `destroy` work with that user, and launching another instance type, or in another region, is denied (the region check is **not applicable**: the SCP denies it first). The read-only user is asked for MFA, sees the instances and the costs, and cannot create anything (**not applicable**, SCP). Any permission that turns out to be missing is added with its reason.
  - **Evidence status:** policy and procedure written. Every action, resource type and condition key exists in the AWS Service Reference, and every API call the provider makes for these resources is covered; that review found the missing `ModifyInstanceAttribute`. `terraform test` fails if the policy and the code disagree on region, instance type, volume or tag. The guide was run end to end on 2026-11-30; the read-only user was removed from it. **Not recorded in the repository:** the answer of each `--dry-run` check, so this criterion stays open.

- [ ] **AC-3: First Boot and Automatic Termination**
  - `first_boot.sh`, passed as user data with its three values and no secrets: (1) termination timer, (2) required packages, (3) service user, (4) clone at `image_tag` into `/opt/autoops`, (5) `60_docker.sh`. It does not start the stack. Errors are visible in the cloud-init log and leave the timer active.
  - **Verification:** script clean under `shellcheck`; `scripts/ci/test_first_boot.sh` proves that the timer comes before any step that can fail. On AWS: `systemctl status autoops-terminate.timer` shows the deadline, also after a reboot, and reaching it leaves the instance `terminated` with no volume behind (first `apply` with `auto_terminate_hours=1`, watched in the console).
  - **Evidence status (2026-11-29):** `test_first_boot.sh` 36/36, and 20 mutations of the script turn it red; `terraform test` 21/21; `shellcheck` clean. On the official Ubuntu 26.04 cloud image (QEMU, 2 vCPU, 2 GiB, the real user data run by cloud-init): host ready in about 71 s with Docker 29.10.1 and the repository at `f8d4818`; the deadline is unchanged after a reboot; it powers off when the deadline passes while running (181 s from setting it 60 s ahead, with a container that ignores TERM), when it passed while the VM was off (20 s after boot), on a second boot after having fired (19 s), and through the uptime limit with the clock moved back a day; with 99 hours it powers off right away (22 s); with an unreachable repository cloud-init ends in error and the timer stays active. **On AWS (2026-11-30):** the 1-hour rehearsal ended `terminated` with `Client.InstanceInitiatedShutdown` ([log](../../../../docs/img/sec-auto-terminate.png)). **Not observed:** the automatic shutdown after 4 hours in the real demo. **Not recorded in the repository:** the deadline after a reboot and the deletion of the volume, so this criterion stays open.

- [x] **AC-4: `.env` on the Instance**
  - `scripts/ops/init_demo_env.sh`: interactive; asks for domain, ACME e-mail and OpenAI key (no echo); generates `DB_PASSWORD` and `JWT_SECRET` in hex; sets `ENVIRONMENT=production`, `DEBUG=False`, `TLS_MODE=acme`, `PUBLIC_SCHEME=https`, the Let's Encrypt **staging** server, `HSTS_MAX_AGE_SECONDS=300`, `LANGCHAIN_TRACING_V2=false` and the `IMAGE_*` values; writes `.env` as 0600; never overwrites an existing one; ends by running `validate_env.sh`. No secret in arguments, output or shell history.
  - **Verification:** a test in `scripts/ci/` covers permissions, refusal to overwrite, rejected input, no secret in the output, and `validate_env.sh` and `docker compose config -q` passing with the result. `shellcheck` clean.
  - **Evidence status (2026-11-29):** `scripts/ci/test_init_demo_env.sh` 58/58 on a pseudo-terminal; 25 of 26 mutations turn it red (the other is equivalent: `cp` does not write through a dangling link either); `shellcheck` clean. Run on the VM of AC-3 as the README says (fake key, `ACME_CA_SERVER` pointed at a closed local port, a fake OpenAI-compatible server): pull 39 s, `migrate`, `up --wait` 22 s, five services healthy, HTTPS 200, HTTP 301, HSTS 300, the key in no log, metadata address not reachable from the gateway (the VM has no metadata service, so this is not proof for EC2), stack back and healthy after a reboot, and powered off 24 s after the deadline with the stack running.
  - **Memory:** load of 30 logins (10 at a time), 20 WebSocket clients, 5 pollers and 50 tickets in batches of 10, all analysed in 37 s with no errors or OOM kills. Peaks (MiB): gateway 478 (argon2 uses 64 MiB per login), postgres 139, traefik 86, mcp-logs 49, frontend 15. The test clients and the fake LLM ran in the same VM, so the figure is conservative. Disk: 3.9 GB of 15.
  - **Found, out of scope:** with 50 tickets at once the gateway answered some requests with 500 (`QueuePool limit of size 5 overflow 10`). With 10 in flight there were 10 connections `idle in transaction`: each ticket holds one while the agents work, so about 15 simultaneous tickets exhaust the pool. It is a limit of the application, not of the host.
  - **On AWS (2026-11-30):** gates 7 and 8 of the guide passed, which cover the script with real values, the Let's Encrypt certificates and a ticket analysed. **Not observed:** 10 concurrent tickets, the cut-offs of the LLM provider, recovery after a restart.

- [x] **AC-5: CI**
  - Job `terraform` (GitHub-hosted, no credentials, pinned actions): `fmt -check -recursive`, `init -backend=false`, `validate`, `test`; added to `needs:` of `ci`. The test of AC-4 runs in `deploy-guards`. `AWS-0104` in `.trivyignore` with reason, accepted by, date and review date.
  - **Verification:** green `ci`; each of these turns it red: bad formatting, an invalid reference, a security rule that breaks a test. `trivy-config` reports nothing else HIGH or CRITICAL, and is red without the suppression.
  - **Evidence status (2026-11-29):** PR #25, commit `8e8ffab`, [CI run 46338613627](https://github.com/Sanchochx/autoOps/actions/runs/46338613627): every job green, `ci` included (`publish` is skipped on pull requests). The steps of the `terraform` job, run locally on a copy of the tree, fail with bad formatting, an invalid reference, a stale lock file and SSH open to the world (not pushed to GitHub as red runs). Trivy 0.70.0 is clean with the suppression and reports two `AWS-0104` without it. `hashicorp/setup-terraform` v4.0.1 is a lightweight tag: `git ls-remote` and the GitHub API give `dfe3c3f87815947d99a8997f908cb6525fc44e9e`.

- [ ] **AC-6: Real Demo, Destruction and Documentation**
  - `infra/terraform/README.md`: prerequisites, account and budget alert, `plan`/`apply`, DuckDNS **before** starting Traefik, `.env`, `pull`, `migrate`, `up --no-build --wait`, `create_user.sh`, staging to production certificates (emptying the `acme` volume), dynamic IP, troubleshooting, destruction and checklist of leftovers. `infra/README.md`, `README.md` (roadmap) and `CLAUDE.md` updated.
  - **Verification:** evidence from one real run: `plan` before `apply`, HTTPS with a trusted certificate, login, a ticket analysed by the AI, memory in use (`docker stats`, `free -m`), `terraform destroy`, and no instances, volumes, snapshots, addresses or VPC tagged `Project=autoops-demo`. Real cost recorded when AWS reports it. Whatever was not observed is stated as such.
  - **Evidence status (2026-11-30):** guide written in `infra/terraform/README.md` and run end to end (see [the run](#run-of-2026-11-30)); screenshots in `docs/img/`. Checked before the run, on a copy: 14 resources in a mocked plan; the leftovers check tells empty, left and denied apart, and the real CLI accepts its parameters offline. `README.md` updated in PR #28, `infra/README.md` and `CLAUDE.md` in PR #29. **Pending, so this criterion stays open:** the real cost. **Not recorded in the repository:** memory in use on the instance.

---

## Technical Notes

### IAM policy (AC-2)

The policy is [`infra/terraform/iam-policy.json`](../../../../infra/terraform/iam-policy.json) and the procedure is in [`infra/terraform/README.md`](../../../../infra/terraform/README.md). It was checked against the AWS Service Reference and against the API calls in the source of provider 6.74.0 (2026-11-29). The guide that uses it was run end to end on 2026-11-30.

- `ModifyInstanceAttribute` is needed: when it creates an instance the provider always sets `instance_initiated_shutdown_behavior` again with that call. It is limited to that attribute with the value `terminate`, so the user cannot change it to `stop` nor edit anything else.
- `StartInstances`, `StopInstances` and the other `Modify*` calls are left out on purpose: a change means recreating the instance. There is no `iam:*`, so no role can be attached.
- It must be a customer managed policy: it exceeds the 2,048 characters of an inline user policy (the limit of a managed one is 6,144).

### Cost (us-east-2, on demand, 2026-11-30)

`t3.small` 0.0208 + public IPv4 0.0050 + gp3 16 GB 0.0018 = about **USD 0.028/h**, plus outbound traffic, CPU credits in `unlimited` mode (a minor cost) and OpenAI. Run of 2026-11-30: the rehearsal cost about USD 0.03; the real cost of the demo is pending confirmation in Cost Explorer. Not verified: that Free Tier credits cover the IPv4 address.
