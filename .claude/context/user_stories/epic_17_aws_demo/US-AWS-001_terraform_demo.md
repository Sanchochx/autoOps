# US-AWS-001: Ephemeral AWS Demo Deployment with Terraform

**Epic:** 17 — AWS Demo Deployment
**Priority:** MEDIUM
**Estimate:** 8 pts
**Dependencies:** US-PROXY-002, US-CICD-002, US-SYS-002
**Status:** In progress

---

## User Story

**As** a DevOps engineer,
**I need** to create, show and destroy a minimal AWS deployment of AutoOps with Terraform,
**so that** I can demonstrate the platform on a public HTTPS URL for a few hours at the lowest cost, with no secret in Git, in Terraform or in its state, and nothing left billing if I forget about it.

---

## Decisions

- **One EC2 instance, `us-east-1`, `t3.small` (2 GiB), gp3 16 GB encrypted, Ubuntu 26.04 amd64.** `docker-compose.yml` defines no memory limits, so the published images were measured (Podman, 2026-11-29, release `f8d4818`): about 248 MB in total after five tickets, 363 MB adding the non-simultaneous peaks. The LLM was unreachable on purpose, so real responses are not included; OS and Docker are estimated at 400-600 MB, not measured. The published images are amd64 only, which rules out Graviton.
- **Minimal VPC owned by Terraform:** one public subnet, an internet gateway and a route table. No NAT gateway, load balancer, RDS, Elastic IP or IPv6. Nothing depends on a default VPC.
- **Security group:** 80 and 443 from anywhere (80 is required by ACME HTTP-01), 22 only from `admin_cidr`. Egress limited to TCP 80/443. `admin_cidr` has no default, must be a `/32` and rejects `0.0.0.0/0`. The operator's IP is dynamic: it is passed on every run, and a later `apply` updates the rule in place without touching the instance.
- **No IAM role on the instance, IMDSv2 required with hop limit 1** (containers cannot reach the metadata service).
- **Pull, never build.** The repository is cloned anonymously at commit `image_tag` and the images come from GHCR (public) with the same SHA. **The SHA must be a `main` commit that already contains this story** (it ships the `.env` script), so the demo uses the merge commit or a later one. Merging also starts `deploy.yml` for the self-hosted runner; the AWS host never registers a runner.
- **`bootstrap.sh` is not used.** `10_users.sh` requires an administrator with a password and `20_ssh.sh` reverts itself unless confirmed, so it cannot run unattended. First boot reuses `60_docker.sh` (verified key, hardened `daemon.json`); the security group takes the place of UFW. Ubuntu cloud images keep passwordless sudo for `ubuntu`: accepted for a host that lives a few hours.
- **HTTPS with DuckDNS and Let's Encrypt HTTP-01**, with no code change: `TLS_MODE=acme`, `PUBLIC_SCHEME=https`. The address is set by hand on the DuckDNS site, so its token is never stored. `duckdns.org` is on the Public Suffix List (own certificate quota); `sslip.io` is not and is the fallback. The host name and the ACME e-mail are typed on the host and are not written to the repository.
- **Secrets are created on the instance** by an interactive script: random `DB_PASSWORD` and `JWT_SECRET`, `OPENAI_API_KEY` typed without echo. Terraform variables (even `sensitive`) and `user_data` are ruled out because both end up in the state. The demo uses its own OpenAI key, with a USD 5 limit that the operator checks really blocks usage, and it is revoked when the demo ends.
- **Automatic termination is set by the instance itself.** `instance_initiated_shutdown_behavior = "terminate"` plus a persistent systemd timer with an absolute deadline (`auto_terminate_hours`, default 4), installed as the first action of first boot. `terminate` also deletes the root volume and releases the public IPv4. The timer survives reboots. **Any** `poweroff` from inside terminates the instance; a `reboot` does not. EventBridge Scheduler is ruled out because it needs an IAM role. **Limit:** it cannot fire if cloud-init does not run or the OS hangs, so checking in the console is still part of the procedure.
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
  - **Evidence status:** Terraform 1.17.2, provider `hashicorp/aws` 6.74.0: `fmt -check` and `validate` clean; `terraform test` 17/17 with no credentials; 19 mutations of the code (open SSH, extra port, `stop` instead of `terminate`, unencrypted or kept volume, IMDSv1, hop limit 2, missing tag, weakened validations, instance replaced by a new AMI or zone...) each turn it red. `git check-ignore` as expected. Trivy 0.70.0 reports only `AWS-0104` (twice), to be suppressed in AC-5; until then `trivy-config` is red. **Not yet seen:** a real `plan` (needs the account). That the instance has no IAM role is not asserted by a test (the attribute is unknown in a mocked plan); the policy has no `iam:PassRole`. `image_tag` and `auto_terminate_hours` are validated but only used from AC-3 on. The availability zone is chosen among those that offer the instance type, which adds `ec2:DescribeInstanceTypeOfferings` to the policy.

- [ ] **AC-2: Least-Privilege IAM User**
  - `infra/terraform/iam-policy.json` with the policy in the Technical Notes, and the procedure in the README: root only to create the account (MFA, no access keys) and the user; `aws configure --profile autoops-demo`; deactivate the key when finished.
  - **Verification:** action names, resource types and condition keys checked against the AWS Service Reference. On the real account: `plan`, `apply`, an SSH CIDR change and `destroy` work with that user, and launching another instance type, or in another region, is denied. Any permission that turns out to be missing is added with its reason.

- [ ] **AC-3: First Boot and Automatic Termination**
  - `user_data.sh.tftpl`, with no secrets: (1) termination timer, (2) required packages, (3) service user, (4) clone at `image_tag` into `/opt/autoops`, (5) `60_docker.sh`. It does not start the stack. Errors are visible in the cloud-init log and leave the timer active.
  - **Verification:** rendered script clean under `shellcheck`; a test proves that the timer comes before any step that can fail. On AWS: `systemctl list-timers` shows the deadline, also after a reboot, and a short deadline leaves the instance `terminated` with no volume behind.

- [ ] **AC-4: `.env` on the Instance**
  - `scripts/ops/init_demo_env.sh`: interactive; asks for domain, ACME e-mail and OpenAI key (no echo); generates `DB_PASSWORD` and `JWT_SECRET` in hex; sets `ENVIRONMENT=production`, `DEBUG=False`, `TLS_MODE=acme`, `PUBLIC_SCHEME=https`, the Let's Encrypt **staging** server, `HSTS_MAX_AGE_SECONDS=300`, `LANGCHAIN_TRACING_V2=false` and the `IMAGE_*` values; writes `.env` as 0600; never overwrites an existing one; ends by running `validate_env.sh`. No secret in arguments, output or shell history.
  - **Verification:** a test in `scripts/ci/` covers permissions, refusal to overwrite, rejected input, no secret in the output, and `validate_env.sh` and `docker compose config -q` passing with the result. `shellcheck` clean.

- [ ] **AC-5: CI**
  - Job `terraform` (GitHub-hosted, no credentials, pinned actions): `fmt -check -recursive`, `init -backend=false`, `validate`, `test`; added to `needs:` of `ci`. The test of AC-4 runs in `deploy-guards`. `AWS-0104` in `.trivyignore` with reason, accepted by, date and review date.
  - **Verification:** green `ci`; each of these turns it red: bad formatting, an invalid reference, a security rule that breaks a test. `trivy-config` reports nothing else HIGH or CRITICAL, and is red without the suppression.

- [ ] **AC-6: Real Demo, Destruction and Documentation**
  - `infra/terraform/README.md`: prerequisites, account and budget alert, `plan`/`apply`, DuckDNS **before** starting Traefik, `.env`, `pull`, `migrate`, `up --no-build --wait`, `create_user.sh`, staging to production certificates (emptying the `acme` volume), dynamic IP, troubleshooting, destruction and checklist of leftovers. `infra/README.md`, `README.md` (roadmap) and `CLAUDE.md` updated.
  - **Verification:** evidence from one real run: `plan` before `apply`, HTTPS with a trusted certificate, login, a ticket analysed by the AI, memory in use (`docker stats`, `free -m`), `terraform destroy`, and no instances, volumes, snapshots, addresses or VPC tagged `Project=autoops-demo`. Real cost recorded when AWS reports it. Whatever was not observed is stated as such.

---

## Technical Notes

### IAM policy (AC-2)

Names checked against the AWS Service Reference on 2026-11-29; **not yet exercised on an account**. `ModifyInstanceAttribute`, `StartInstances` and `StopInstances` are left out on purpose: a change means recreating the instance. There is no `iam:*`, so no role can be attached.

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "ReadEc2",
      "Effect": "Allow",
      "Action": [
        "ec2:DescribeAvailabilityZones", "ec2:DescribeImages", "ec2:DescribeInstanceAttribute",
        "ec2:DescribeInstanceCreditSpecifications", "ec2:DescribeInstanceTypeOfferings", "ec2:DescribeInstanceTypes", "ec2:DescribeInstances",
        "ec2:DescribeInternetGateways", "ec2:DescribeKeyPairs", "ec2:DescribeNetworkAcls",
        "ec2:DescribeNetworkInterfaces", "ec2:DescribeRouteTables", "ec2:DescribeSecurityGroupRules",
        "ec2:DescribeSecurityGroups", "ec2:DescribeSubnets", "ec2:DescribeTags", "ec2:DescribeVolumes",
        "ec2:DescribeVpcAttribute", "ec2:DescribeVpcs", "ec2:DescribeSnapshots", "ec2:DescribeAddresses"
      ],
      "Resource": "*",
      "Condition": { "StringEquals": { "aws:RequestedRegion": "us-east-1" } }
    },
    {
      "Sid": "ReadUbuntuAmiParameter",
      "Effect": "Allow",
      "Action": "ssm:GetParameter",
      "Resource": "arn:aws:ssm:us-east-1::parameter/aws/service/canonical/ubuntu/server/26.04/*"
    },
    {
      "Sid": "CreateFreeResources",
      "Effect": "Allow",
      "Action": [
        "ec2:CreateVpc", "ec2:CreateSubnet", "ec2:CreateInternetGateway", "ec2:CreateRouteTable",
        "ec2:CreateSecurityGroup", "ec2:ImportKeyPair"
      ],
      "Resource": "*",
      "Condition": { "StringEquals": { "aws:RequestedRegion": "us-east-1" } }
    },
    {
      "Sid": "ManageOnlyDemoResources",
      "Effect": "Allow",
      "Action": [
        "ec2:AttachInternetGateway", "ec2:DetachInternetGateway", "ec2:DeleteInternetGateway",
        "ec2:CreateRoute", "ec2:DeleteRoute", "ec2:AssociateRouteTable", "ec2:DisassociateRouteTable",
        "ec2:DeleteRouteTable", "ec2:DeleteSubnet", "ec2:DeleteVpc", "ec2:DeleteKeyPair",
        "ec2:AuthorizeSecurityGroupIngress", "ec2:AuthorizeSecurityGroupEgress",
        "ec2:RevokeSecurityGroupIngress", "ec2:RevokeSecurityGroupEgress",
        "ec2:ModifySecurityGroupRules", "ec2:DeleteSecurityGroup", "ec2:TerminateInstances"
      ],
      "Resource": "*",
      "Condition": { "StringEquals": { "aws:RequestedRegion": "us-east-1", "aws:ResourceTag/Project": "autoops-demo" } }
    },
    {
      "Sid": "CreateSecurityGroupRules",
      "Effect": "Allow",
      "Action": ["ec2:AuthorizeSecurityGroupIngress", "ec2:AuthorizeSecurityGroupEgress"],
      "Resource": "arn:aws:ec2:us-east-1:*:security-group-rule/*"
    },
    {
      "Sid": "LaunchOnlyT3Small",
      "Effect": "Allow",
      "Action": "ec2:RunInstances",
      "Resource": "arn:aws:ec2:us-east-1:*:instance/*",
      "Condition": { "StringEquals": { "ec2:InstanceType": "t3.small", "ec2:MetadataHttpTokens": "required", "aws:RequestTag/Project": "autoops-demo" } }
    },
    {
      "Sid": "LaunchOnlySmallEncryptedGp3",
      "Effect": "Allow",
      "Action": "ec2:RunInstances",
      "Resource": "arn:aws:ec2:us-east-1:*:volume/*",
      "Condition": {
        "StringEquals": { "ec2:VolumeType": "gp3" },
        "NumericLessThanEquals": { "ec2:VolumeSize": "16" },
        "Bool": { "ec2:Encrypted": "true" }
      }
    },
    {
      "Sid": "LaunchDependencies",
      "Effect": "Allow",
      "Action": "ec2:RunInstances",
      "Resource": [
        "arn:aws:ec2:us-east-1::image/*", "arn:aws:ec2:us-east-1:*:subnet/*",
        "arn:aws:ec2:us-east-1:*:security-group/*", "arn:aws:ec2:us-east-1:*:key-pair/*",
        "arn:aws:ec2:us-east-1:*:network-interface/*"
      ]
    },
    {
      "Sid": "TagOnlyAtCreation",
      "Effect": "Allow",
      "Action": "ec2:CreateTags",
      "Resource": "arn:aws:ec2:us-east-1:*:*/*",
      "Condition": {
        "StringEquals": {
          "ec2:CreateAction": [
            "CreateVpc", "CreateSubnet", "CreateInternetGateway", "CreateRouteTable", "CreateSecurityGroup",
            "ImportKeyPair", "RunInstances", "AuthorizeSecurityGroupIngress", "AuthorizeSecurityGroupEgress"
          ]
        }
      }
    }
  ]
}
```

### Cost (us-east-1, on demand, 2026-11-29)

`t3.small` 0.0208 + public IPv4 0.0050 + gp3 16 GB 0.0018 = about **USD 0.028/h**, plus outbound traffic, CPU credits in `unlimited` mode and OpenAI. Not verified: that Free Tier credits cover the IPv4 address.
