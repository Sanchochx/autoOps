# Ephemeral AWS demo (US-AWS-001)

One EC2 instance in a minimal VPC to show AutoOps over HTTPS for a few hours and destroy it. Decisions, cost and
acceptance criteria: [US-AWS-001](../../.claude/context/user_stories/epic_17_aws_demo/US-AWS-001_terraform_demo.md).

> **Run end to end on 2026-11-30**, in `us-east-2`, on the operator's account: result and what was not observed in
> [Run of 2026-11-30](#run-of-2026-11-30). Each **Gate** must pass before the next phase; if one does not, stop and go to
> [phase 10](#10-destroy-and-check-that-nothing-is-left). No `terraform apply` of a plan you have not read.

| Phase | What | Bills |
|---|---|---|
| [0](#0-before-you-start) | Tools and the commit to deploy | no |
| [1](#1-aws-account-root-console) | Account, MFA, budget alert | no |
| [2](#2-iam-policy-and-user-root-console) | IAM policy and user | no |
| [3](#3-credentials-and-limits) | `aws configure`, limits checked with `--dry-run` | no |
| [4](#4-real-plan) | Real `terraform plan` | no |
| [5](#5-one-hour-rehearsal) | First `apply` with `auto_terminate_hours = 1`, watched until `terminated` | about USD 0.03 |
| [6](#6-demo-apply) | `apply` of the demo (4 hours) | about USD 0.03/h |
| [7](#7-duckdns-env-and-first-start) | DuckDNS, `.env`, start with staging certificates | OpenAI |
| [8](#8-production-certificate-and-checks) | Trusted certificate and checks | OpenAI |
| [9](#9-screenshots) | Screenshots | no |
| [10](#10-destroy-and-check-that-nothing-is-left) | `terraform destroy` and leftovers | ends |

Reserve 2 hours for phases 4 and 5 and, another day if you like, 4 for phases 6 to 10. Do not leave an instance running
unattended until phase 5 has passed.

**What never goes into the repository, a commit, an issue or a PR:** access keys, the OpenAI key, passwords, `.env`, your
e-mail, the host name of the demo, your IP, the AWS account ID, the Terraform state, plans and `terraform.tfvars` (git ignores
those three). Commands that need the host name ask for it, so it stays out of the shell history.

## Run of 2026-11-30

| Step | Result |
|---|---|
| 1-hour rehearsal | The instance terminated itself (`Client.InstanceInitiatedShutdown`). Cost: about USD 0.03 |
| Demo, 4-hour deadline | Gates 6, 7 and 8 passed |
| Phase 10 | `terraform destroy` (14 resources), empty `terraform state list`, every line of the leftovers check `ok` |
| Real cost of the demo | **Pending confirmation** in Billing → Cost Explorer |

The account belongs to an AWS Organization whose service control policies (SCP) changed two things in this guide:

- They deny `iam:CreateLoginProfile`, so there is no separate console user ([2.2](#22-looking-at-the-console)).
- They deny EC2 in every region except `us-east-2` ([phase 3](#3-credentials-and-limits)).

**Not observed in this run:** 10 concurrent tickets, the cut-offs of the LLM provider, the automatic shutdown after 4 hours in the real demo (it was
observed in the 1-hour rehearsal), and recovery after a restart.

Found during the run: [the source address of SSH](#the-ssh-address-aws-sees) and [`UnknownError` on new resources](#unknownerror-on-a-resource-just-created).

## 0. Before you start

On your machine, in **bash**: Terraform 1.11 or later, AWS CLI v2, `git`, `curl`, `jq`, `dig`, `openssl`, and an ed25519 SSH key at
`~/.ssh/id_ed25519.pub` (`ssh_public_key_path` changes it). On Fedora: `sudo dnf install awscli2 jq bind-utils openssl`.

Also needed: a card for the AWS account, an authenticator app, a DuckDNS account and an OpenAI account.

**The commit to deploy** must be on `main`, contain this story and have its images published:

```bash
git switch main && git pull --ff-only
git status --short                                   # must print nothing
IMAGE_TAG="$(git rev-parse HEAD)"
git cat-file -e "${IMAGE_TAG}:scripts/ops/init_demo_env.sh" && echo "ok   the commit contains the story"
for service in api-gateway frontend mcp-logs traefik; do
  token="$(curl -fsS "https://ghcr.io/token?scope=repository:sanchochx/autoops/${service}:pull" | jq -r .token)"
  curl -s -o /dev/null -w "${service} %{http_code}\n" -I -H "Authorization: Bearer ${token}" \
    -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json' \
    "https://ghcr.io/v2/sanchochx/autoops/${service}/manifests/${IMAGE_TAG}"
done
```

**Gate 0:** the working tree is clean and the four images answer `200` (anonymously, as the instance will pull them).

## 1. AWS account (root, console)

1. Create the account at <https://aws.amazon.com/free/> and choose the **free plan**. It lasts 6 months or until the credits run
   out; `t3.small` is among its instance types ([AWS documentation](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/ec2-free-tier-usage.html),
   checked 2026-11-30). **Do not upgrade to the paid plan.** Not verified: that the credits cover the public IPv4 address.
2. Account name → Security credentials: turn on **MFA** for root and check that root has **no access keys**.
3. Sign out and in again: it must ask for the MFA code. Keep the recovery options of the e-mail and the phone up to date.
4. Billing and Cost Management → Budgets → Create budget → Customize → Cost budget: monthly, fixed, **USD 5**.
   - Under the advanced options **exclude credits and refunds**; otherwise the credits hide the spending and nothing is sent.
   - Two alerts on **actual** cost, at 20 % and at 80 %, to your e-mail. Confirm the address if AWS asks you to. Forecast alerts are
     no use here: they need about five weeks of history.
5. Check the starting point: Billing → Credits shows the balance and its expiry date. Write both down, outside the repository.

A budget **warns, it does not stop anything**, and its data is updated up to three times a day, 8 to 12 hours apart. The brake is
the automatic termination, and phase 5 proves it.

Three ways in, each with one job:

| Identity | Job | Access |
|---|---|---|
| root | Phases 1 and 2, correcting a policy, removing the user at the end, and **emergencies** (the state is lost, the CLI does not work and something is billing) | Console with MFA, no keys |
| `autoops-demo` | Terraform and the CLI | One access key, no console |
| The operator's normal session | Looking at the console and the costs in phases 5 to 10 ([why](#22-looking-at-the-console)) | Console |

**Gate 1:** root has MFA and no keys, and the budget with its two alerts is listed.

## 2. IAM policy and user (root, console)

### 2.1 User for Terraform

1. IAM → Policies → Create policy → JSON: paste [`iam-policy.json`](iam-policy.json). Name: `autoops-demo-terraform`. It has to be a
   customer managed policy; it is too long for an inline one. What it allows: [reference](#what-the-policy-allows).
2. IAM → Users → Create user `autoops-demo`, **without** console access. Attach only `autoops-demo-terraform`.

### 2.2 Looking at the console

A separate read-only user (`autoops-demo-viewer`) was planned and is **not applicable**: an SCP of the organization denies
`iam:CreateLoginProfile`, so it cannot have a console password. Use the operator's normal console session, only to look:

- **EC2 → Instances** and **VPC**, region **Ohio (us-east-2)**. It replaces EC2 Global View, which requires the paid plan.
- Billing, for the costs.

### 2.3 Access key

Back as root: user `autoops-demo` → Security credentials → Create access key → Command Line Interface. The secret is shown **once**: leave the
page open, do not download the `.csv`, and go straight to phase 3. Then sign out of root: unless a policy has to be corrected, it is not needed again until 10.3.

**Gate 2:** `autoops-demo` has exactly one policy, one access key and no console password.

## 3. Credentials and limits

`aws configure` asks for the key, so it does not reach the shell history. It is stored in `~/.aws`, never in the repository.

The region is `us-east-2` because a service control policy (SCP) of the AWS organization denies EC2 in every other one. IAM cannot override it.

```bash
aws configure --profile autoops-demo         # region us-east-2, output json
stat -c '%a %n' ~/.aws/credentials           # 600
```

**In every terminal you use from here on:**

```bash
cd infra/terraform                           # from the root of the repository
export AWS_PROFILE=autoops-demo AWS_REGION=us-east-2 AWS_PAGER=
aws sts get-caller-identity                  # the ARN must end in user/autoops-demo, never in :root
```

Check the limits before using the key. `--dry-run` creates nothing: AWS answers `DryRunOperation` if the call would be allowed and
`UnauthorizedOperation` if not. The launch checks need the default VPC that new accounts have.

```bash
AMI="$(aws ssm get-parameter --query Parameter.Value --output text \
  --name /aws/service/canonical/ubuntu/server/26.04/stable/current/amd64/hvm/ebs-gp3/ami-id)"

launch() { # launch <instance type> <volume GiB> <tag value> <HttpTokens>
  aws ec2 run-instances --dry-run --image-id "$AMI" --instance-type "$1" \
    --block-device-mappings "DeviceName=/dev/sda1,Ebs={VolumeType=gp3,VolumeSize=$2,Encrypted=true}" \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Project,Value=$3}]" \
    --metadata-options "HttpTokens=$4"
}
launch t3.small 16 autoops-demo required     # DryRunOperation
launch t3.large 16 autoops-demo required     # UnauthorizedOperation (instance type)
launch t3.small 30 autoops-demo required     # UnauthorizedOperation (volume size)
launch t3.small 16 other        required     # UnauthorizedOperation (tag)
launch t3.small 16 autoops-demo optional     # UnauthorizedOperation (IMDSv1)

aws ec2 describe-vpcs --query 'Vpcs[].VpcId' --output text   # answers: EC2 is allowed in us-east-2
aws iam list-users                           # AccessDenied
aws s3 ls                                    # AccessDenied
```

Everything above runs in `us-east-2`. The region limit of the policy is not tested from here: the SCP denies EC2 in the other regions, so an
`UnauthorizedOperation` there would not tell which of the two denied it.

**Gate 3:** every line gives the answer in its comment. One that is allowed and should not be means the policy is wrong: delete the
access key and stop.

## 4. Real plan

`terraform.tfvars` (ignored by git) keeps the commit and the hours **the same in every run**: changing either of them replaces
the instance. `admin_cidr` is not in it, because your IP changes; the helper looks it up unless you pass it. Do not copy
`terraform.tfvars.example` over it.

```bash
cat >terraform.tfvars <<TFVARS
image_tag            = "$(git rev-parse HEAD)"
auto_terminate_hours = 1
TFVARS

# Paste this helper in every terminal. It only plans; applying is a separate command. The address can be passed: tf_plan 203.0.113.10
tf_plan() {
  local ip="${1:-$(curl -4fsS https://checkip.amazonaws.com)}"
  terraform plan -out=demo.tfplan -var "admin_cidr=${ip}/32"
}

terraform init
tf_plan
```

**Gate 4:** `Plan: 14 to add, 0 to change, 0 to destroy`, and reading it you see:

- one `aws_instance`, `t3.small`, with `instance_initiated_shutdown_behavior = "terminate"`, `user_data_replace_on_change = true` and no
  `iam_instance_profile` with a value;
- port 22 open only to **your** IP with `/32`, 80 and 443 to `0.0.0.0/0`, and nothing else;
- every resource that has tags with `Project = "autoops-demo"`; no NAT gateway, Elastic IP, load balancer or RDS.

If an action is denied, add **only** that action with its reason, in the policy and in the story. A `plan` creates nothing.
Nothing has been billed so far, so this is the natural place to stop and review.

### The SSH address AWS sees

The source address of your SSH connection can differ from the one `checkip.amazonaws.com` returns. Once connected, read it **on the instance**
(the first field; do not publish it) and pass it explicitly in every later plan, or the plan would put the other address back and lock SSH:

```bash
echo $SSH_CONNECTION                         # on the instance
read -r -p "SSH address: " SSH_IP            # on your machine, so it stays out of the shell history
tf_plan "$SSH_IP"                            # empty: the helper looks the address up
```

**If the first connection already times out** for this reason, port 22 has to be open for as long as it takes to read the address. In the run of
2026-11-30 it was opened by hand, outside Terraform, to any address, key-only, during the rehearsal; how is not recorded. Terraform cannot do it:
`admin_cidr` rejects anything but a `/32`, on purpose.

1. Open it by hand: for example, edit the SSH rule in the console (EC2 → Security Groups → `autoops-demo` → Edit inbound rules).
2. Connect, run `echo $SSH_CONNECTION` and keep the first field.
3. **Close it at once:** undo by hand what you opened, then `tf_plan "$SSH_IP"`, read it, and `terraform apply demo.tfplan`.
4. **Always check the security group afterwards:** `apply` does not remove rules added by hand. The only inbound rule for port 22 must be the one
   with your `/32`; delete any other by hand.

> **Warning.** While it is open, anyone on the Internet can reach SSH; only the key protects it. Do not leave it open, and do nothing else meanwhile.

## 5. One-hour rehearsal

The only purpose is to prove, with your account, that the instance terminates itself. **Do not create `.env` or start the stack**
here. Set an alarm for 60 and for 75 minutes, and keep the laptop awake.

### 5.1 Apply

```bash
grep auto_terminate_hours terraform.tfvars   # must say 1
terraform apply demo.tfplan                  # applies exactly the plan you read
INSTANCE="$(terraform output -raw instance_id)"
IP="$(terraform output -raw public_ip)"
VOLUME="$(aws ec2 describe-volumes --filters "Name=attachment.instance-id,Values=${INSTANCE}" \
  --query 'Volumes[].VolumeId' --output text)"
echo "$INSTANCE $IP $VOLUME"                 # write the three down (outside the repository)
```

In another terminal (with the variables of phase 3 and `INSTANCE=<id>`), leave this running until the end:

```bash
while :; do
  state="$(aws ec2 describe-instances --instance-ids "$INSTANCE" \
    --query 'Reservations[0].Instances[0].[State.Name,StateReason.Code]' --output text)" || state="(query failed)"
  echo "$(date -u '+%H:%M:%S UTC')  ${state}"
  [[ $state == terminated* ]] && break
  sleep 30
done
```

If the `apply` ends in `UnknownError`: [recipe](#unknownerror-on-a-resource-just-created).

In the browser: EC2 → Instances, region **Ohio (us-east-2)**, filter `Project = autoops-demo`.

### 5.2 Look inside

```bash
ssh "ubuntu@${IP}"
```

The first time, SSH shows the fingerprint of the host. Compare it with the one in the console: instance → Actions → Monitor and
troubleshoot → Get system log, between `BEGIN` and `END SSH HOST KEY FINGERPRINTS` (it can take some minutes to appear). Do it again in
phase 6, where you will type a secret on the host. On the instance:

```bash
cloud-init status --wait --long                                # status: done
sudo grep first_boot: /var/log/cloud-init-output.log           # "automatic termination armed for ...", then "host ready at <commit>"
systemctl status autoops-terminate.timer --no-pager            # active; its description shows the deadline in UTC
date -u                                                        # the deadline must be about 1 h after the first boot
sudo reboot                                                    # reboot, never poweroff: a power-off terminates the instance
```

Connect again after a minute: `systemctl status autoops-terminate.timer --no-pager` must show **the same deadline**.

### 5.3 Change the SSH address (AC-2)

On your machine. `203.0.113.10` is a documentation address, so this locks SSH until the second half:

```bash
tf_plan 203.0.113.10                                           # 0 to add, 1 to change, 0 to destroy
terraform apply demo.tfplan
ssh -o ConnectTimeout=8 "ubuntu@${IP}" true                    # must time out
tf_plan "$SSH_IP"                                              # back to your IP: 1 to change, the instance is not touched
terraform apply demo.tfplan
ssh -o ConnectTimeout=8 "ubuntu@${IP}" true && echo "SSH is back"
```

If a plan says the instance **must be replaced**, do not apply it: check `image_tag` and `auto_terminate_hours` in `terraform.tfvars`.

### 5.4 Wait until `terminated`

Do not touch anything. Expected at the deadline (up to 60 s for the check plus 90 s for the shutdown): `shutting-down` and then
`terminated`. The console must show `terminated` too. Then:

```bash
aws ec2 describe-instances --instance-ids "$INSTANCE" --output text \
  --query 'Reservations[0].Instances[0].[State.Name,StateReason.Code,StateTransitionReason]'
aws ec2 describe-volumes --volume-ids "$VOLUME"                # must fail with InvalidVolume.NotFound
aws ec2 describe-addresses --query 'Addresses' --output text   # nothing
```

`Client.InstanceInitiatedShutdown` means the instance powered itself off, which is what is being proved. `Client.UserInitiatedShutdown`
means somebody did it through the API: the rehearsal proves nothing and has to be repeated. The entry disappears after a while,
so take the screenshot now.

### 5.5 Remove the rest

```bash
terraform destroy -var "admin_cidr=203.0.113.10/32"            # asks for confirmation; the value is not used, but it is required
```

Then run [the leftovers check](#102-nothing-is-left).

**Gate 5:** `terminated` by itself with `Client.InstanceInitiatedShutdown`, the volume gone, the same deadline after the reboot, the CIDR
change applied in place, and no leftovers. **If it is not `terminated` 75 minutes after the `apply`:** run the `destroy` above at once, check
the console, and do not go on to phase 6 until the cause is known.

## 6. Demo apply

Choose a moment with 4 free hours: the clock starts at first boot and **cannot be extended** (changing the hours replaces the instance, with its
data and its IP). To have more time, put up to 12 here, before applying.

```bash
git status --short && git rev-parse HEAD && cat terraform.tfvars        # clean, and the same commit as image_tag
sed -i 's/^auto_terminate_hours = .*/auto_terminate_hours = 4/' terraform.tfvars
tf_plan                                      # the checks of gate 4: 14 to add, 0 to change, 0 to destroy
terraform apply demo.tfplan
INSTANCE="$(terraform output -raw instance_id)"
IP="$(terraform output -raw public_ip)"
ssh "ubuntu@${IP}" 'cloud-init status --wait --long; systemctl status autoops-terminate.timer --no-pager'
```

If the `apply` ends in `UnknownError`: [recipe](#unknownerror-on-a-resource-just-created). `cpu_credits = "unlimited"` can add a small cost on top of the
hourly price: CPU credits beyond the ones the instance earns are billed.

If SSH warns that the host key of that IP changed, AWS has reused an address: `ssh-keygen -R "$IP"` and check the fingerprint as in 5.2.

**Gate 6:** `status: done`, and the timer is active with a deadline about 4 hours away. Set an alarm for 3 h 15 min.

## 7. DuckDNS, `.env` and first start

### 7.1 DuckDNS, before Traefik starts

Sign in at <https://www.duckdns.org>, create the subdomain, put the `public_ip` in **current ip**, leave **ipv6 empty** and press *update ip*. The
token is not used or stored anywhere. On your machine:

```bash
read -r -p "Host name of the demo: " DEMO_DOMAIN
dig +short A "$DEMO_DOMAIN" @1.1.1.1         # must be the public IP
dig +short AAAA "$DEMO_DOMAIN" @1.1.1.1      # must be empty: Let's Encrypt prefers IPv6 when there is one
```

**Gate 7a:** both answers are right. Starting Traefik earlier wastes failed validations (Let's Encrypt limits them per hour).

### 7.2 OpenAI key

1. Billing: a prepaid balance of at most **USD 5** with **auto-recharge off** (the set-up turns it on by default).
2. A project only for the demo. Project settings → Limits → Spend → Edit spend limit: monthly limit **USD 5** and turn on **Enforce a hard
   limit**. Without that switch the limit only monitors, and an alert never stops anything. An organization or project owner can do it.
3. A key that belongs to that project. Check both settings on the screen before creating it, and look at the usage during the demo.

What these limits are worth ([spend limits](https://developers.openai.com/api/docs/guides/spend-limits),
[prepaid billing](https://help.openai.com/en/articles/8264644), checked 2026-11-30):

- **Neither cut-off is instantaneous.** The project can go slightly over its limit, and a prepaid balance can end up negative; OpenAI gives
  no figure for either. The negative balance is deducted from the next purchase.
- **Without an enforced project limit, the real ceiling is the balance of the whole account**, shared with any other project and key: a larger
  balance means a larger possible loss. With it, requests billed to the project fail with `429 project_spend_limit_exceeded`; when the
  balance ends, with `credit_balance_exhausted`.
- Not observed: either of the two cut-offs. The documentation states no minimum amount and no plan needed for the project limit; if your
  account does not show the switch, the ceiling is the balance.

### 7.3 `.env`

```bash
ssh "ubuntu@${IP}"
sudo /opt/autoops/scripts/ops/init_demo_env.sh     # asks for the domain, the e-mail and the key (not shown)
sudo stat -c '%a %U %n' /opt/autoops/.env          # 600 root
```

Do not print `.env` or copy it out of the host. `docker compose config` prints the secrets: use it only with `-q`.

### 7.4 Start (staging certificate)

```bash
cd /opt/autoops
sudo docker compose config -q && sudo docker compose pull
sudo docker compose --profile tools run --rm migrate
sudo docker compose up -d --no-build --wait
sudo docker compose ps                             # five services, all healthy
sudo /opt/autoops/scripts/ops/create_user.sh       # user: lowercase; password: at least 12 characters, typed twice
```

On your machine, the certificate (repeat for a minute if it says `TRAEFIK DEFAULT CERT`):

```bash
cert() { openssl s_client -connect "${DEMO_DOMAIN}:443" -servername "$DEMO_DOMAIN" </dev/null 2>/dev/null | openssl x509 -noout -issuer -dates; }
cert                                               # the issuer says (STAGING)
```

**Gate 7:** five services healthy and an issuer with `(STAGING)`. Do not go on with another issuer: the production server has stricter limits
([5 certificates for the same name every 7 days](https://letsencrypt.org/docs/rate-limits/)). Read `sudo docker compose logs traefik` instead.

## 8. Production certificate and checks

### 8.1 Switch to production

On the instance. The `acme` volume is emptied because Traefik would otherwise keep the staging certificate and account:

```bash
cd /opt/autoops
sudo sed -i 's|^ACME_CA_SERVER=.*|ACME_CA_SERVER=|' .env
sudo stat -c '%a %U' .env                          # still 600 root
sudo docker compose rm -sf traefik
sudo docker volume rm "$(sudo docker volume ls -q -f label=com.docker.compose.project=autoops -f label=com.docker.compose.volume=acme)"
sudo docker compose up -d --no-build --wait
```

### 8.2 From your machine

```bash
cert                                               # issuer Let's Encrypt, without (STAGING)
SMOKE_DOMAIN="$DEMO_DOMAIN" SMOKE_CONNECT_ADDR="$IP" SMOKE_HTTPS_PORT=443 SMOKE_HEALTH_PATH=/api/v1/health \
  SMOKE_PROTECTED_PATH=/api/v1/tickets ../../scripts/ops/smoke_test.sh
for port in 22 80 443 2375 5001 5432 8000 8080 8082; do
  timeout 4 bash -c "</dev/tcp/${IP}/${port}" 2>/dev/null && echo "${port} open" || echo "${port} closed"
done
```

`smoke_test.sh` checks the certificate with the system trust, and must end without a `FAIL`. Only 22 (from your IP), 80 and 443 may be open.

### 8.3 In the browser

1. Open `https://<host name>`: no certificate warning. Sign in.
2. Create one ticket, e.g. *"API returns 502 since the last deploy"*. Its real severity appears, and the agents' steps arrive live in the console
   of the dashboard, with the final plan.
3. In the OpenAI dashboard, the usage of the project shows those requests.
4. Keep to about 10 tickets being analysed at once ([why](#env-on-the-instance)).

### 8.4 On the instance

```bash
cd /opt/autoops
sudo docker compose ps --format '{{.Service}} {{.Status}} {{.Image}}'   # healthy, and the images carry the commit
free -m; sudo docker stats --no-stream; df -h /
sudo docker compose logs | grep -cE 'sk-[A-Za-z0-9_-]{20,}'              # 0: the key is in no log

# Metadata service: the host reaches it (200, the control); a container must not (it must end in a timeout).
curl -s -o /dev/null -w '%{http_code}\n' -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' http://169.254.169.254/latest/api/token
sudo docker compose exec api-gateway python -c "import urllib.request as u; print(u.urlopen(u.Request('http://169.254.169.254/latest/api/token', method='PUT', headers={'X-aws-ec2-metadata-token-ttl-seconds': '60'}), timeout=5).status)"
```

**Gate 8:** trusted certificate, smoke test without failures, only 22/80/443 open, login, one ticket analysed, metadata out of reach of the
container. Write down what was **not** observed as well.

## 9. Screenshots

Save them **outside the repository** (`mkdir -m 700 ~/autoops-demo-evidence`). Only redacted copies may ever be published: cover the address bar
and any host name, public IP, e-mail, account ID, ARN, access key ID, user name and browser profile. Crop or paint over; a blur can be undone.

| When | What |
|---|---|
| 1 | Budget with its alerts (amounts only) |
| 4 | Summary of the real `plan` |
| 5 | Timer with its deadline before and after the reboot; console with `terminated`; `Client.InstanceInitiatedShutdown`; `InvalidVolume.NotFound` |
| 6 | Instance running in the console; timer with its deadline |
| 7, 8 | Issuer of the certificate; padlock in the browser; smoke test |
| 8 | Login, ticket analysed, agents' console, `docker compose ps`, `docker stats` and `free -m` |
| 10 | `Destroy complete!`; leftovers check; EC2 → Instances and VPC in `us-east-2`; DuckDNS without an address |
| Days later | Real cost in Billing → Cost Explorer (it can take more than 24 h) |

## 10. Destroy and check that nothing is left

Do it as soon as you finish. The automatic termination is the safety net, not the procedure, and it leaves the VPC and the key pair.

### 10.1 Destroy

```bash
terraform destroy -var "admin_cidr=203.0.113.10/32"
```

Expected: `Destroy complete! Resources: 14 destroyed.` (one fewer if the instance had already terminated itself). If it fails, `UnknownError` included,
repeat the same command until it finishes; **do not delete `terraform.tfstate`** until 10.2 is clean. If the state is lost, this is one of the emergencies for root: terminate the instance tagged `Project=autoops-demo`, wait until it is
`terminated`, delete the VPC with that tag (the console deletes its subnet, gateway, route table and security group) and the key pair.

### 10.2 Nothing is left

The account exists only for this, so the first five checks look at **everything** in the region, not only at what is tagged. A denied or failed query
counts as a failure, never as "nothing left".

```bash
left() { # left <description> <aws ec2 arguments...>
  local label=$1 out; shift
  if ! out="$(aws ec2 "$@" --output text)"; then echo "FAIL  ${label}: the query failed"
  elif [[ -n $out ]]; then echo "LEFT  ${label}: ${out}"
  else echo "ok    ${label}"; fi
}
tag=Name=tag:Project,Values=autoops-demo
left "instances"          describe-instances --query 'Reservations[].Instances[].[InstanceId]' \
  --filters Name=instance-state-name,Values=pending,running,shutting-down,stopping,stopped
left "volumes"            describe-volumes --query 'Volumes[].[VolumeId]'
left "snapshots"          describe-snapshots --owner-ids self --query 'Snapshots[].[SnapshotId]'
left "elastic addresses"  describe-addresses --query 'Addresses[].[PublicIp]'
left "network interfaces" describe-network-interfaces --query 'NetworkInterfaces[].[NetworkInterfaceId]'
left "VPCs"               describe-vpcs --filters "$tag" --query 'Vpcs[].[VpcId]'
left "subnets"            describe-subnets --filters "$tag" --query 'Subnets[].[SubnetId]'
left "internet gateways"  describe-internet-gateways --filters "$tag" --query 'InternetGateways[].[InternetGatewayId]'
left "route tables"       describe-route-tables --filters "$tag" --query 'RouteTables[].[RouteTableId]'
left "security groups"    describe-security-groups --filters "$tag" --query 'SecurityGroups[].[GroupId]'
left "key pairs"          describe-key-pairs --query 'KeyPairs[].[KeyName]'
terraform state list      # nothing
```

In the console, **EC2 → Instances** and **VPC**, region `us-east-2`: no instance running and no VPC of the demo. EC2 Global View is not applicable (it
requires the paid plan), and `us-east-2` is the only region where the organization allows EC2.
The next day: Billing → Bills, with no new usage after the `destroy`.

### 10.3 Close the rest

1. **DuckDNS:** clear the address or delete the subdomain. AWS gives that IP to somebody else, who would receive your visitors.
2. **OpenAI:** revoke the key and check that its usage stopped.
3. **IAM (root):** deactivate and delete the access key, then delete the user `autoops-demo` and its policy.
4. **Your machine:** remove the profile from `~/.aws/credentials` and `~/.aws/config`; `ssh-keygen -R <ip>`; once 10.2 is clean,
   `rm -f demo.tfplan terraform.tfvars terraform.tfstate terraform.tfstate.backup`.
5. **Account:** keep it on the free plan with MFA and the budget, or close it from Account settings.

**Gate 10:** every line of 10.2 is `ok`, the console shows nothing left and the steps of 10.3 are done. Days later, record the real cost in the story.

## Troubleshooting

| Symptom | Cause and what to do |
|---|---|
| SSH times out after having worked | Your IP changed, or the last plan used [another one than AWS sees](#the-ssh-address-aws-sees): `tf_plan` with the right address (1 to change, 0 to destroy) and `terraform apply demo.tfplan` |
| A plan wants to replace the instance | `image_tag` or `auto_terminate_hours` changed. Do not apply: restore `terraform.tfvars` |
| `UnknownError` in `apply` or `destroy` | [Recipe](#unknownerror-on-a-resource-just-created) |
| `UnauthorizedOperation` in Terraform | Wrong `AWS_PROFILE`, a region other than `us-east-2` (denied by the SCP), or a permission is missing: add only that action, with its reason |
| `VcpuLimitExceeded` or `PendingVerification` on launch | Limits of a new account: wait for the verification, or ask for the quota "Running On-Demand Standard" (2 vCPU are needed) |
| The instance terminates within minutes | Read `StateReason.Code`. `Client.InstanceInitiatedShutdown`: the timer could not be armed (Get system log). `Client.InternalError`, or a volume or KMS code: AWS could not start it; destroy and repeat |
| `cloud-init status` says `error` | `/var/log/cloud-init-output.log`. The deadline stays armed: destroy and apply again |
| `TRAEFIK DEFAULT CERT` does not change | DNS is wrong or has an `AAAA`, or port 80 is closed: `sudo docker compose logs traefik` (do not publish it). Fix it before restarting |
| `too many certificates` / `too many failed authorizations` | Let's Encrypt limits. Go back to staging, or use another subdomain |
| `init_demo_env.sh` says that `.env` exists | It never overwrites. Before the first start: `sudo rm /opt/autoops/.env`. After it, the database keeps the old password, so edit it instead |
| The analysis of a ticket fails | Balance or key of OpenAI: `sudo docker compose logs api-gateway` |
| `terraform destroy` fails on the VPC | Something is still inside, usually an instance `shutting-down`: wait and repeat |

### `UnknownError` on a resource just created

The wait that follows the creation of a route table, a security group or a route can end in `UnknownError` (an empty 400) although the resource
exists. Terraform then marks it as tainted and the next plan would replace it.

In `apply`:

1. `terraform untaint <resource>`, with the address the error names (for example `aws_security_group.demo`).
2. `tf_plan "$SSH_IP"`, with [the address AWS sees](#the-ssh-address-aws-sees). **Never let a running instance be replaced:** if the plan says that it
   must be, do not apply it.
3. `terraform apply demo.tfplan`.
4. Check that the outbound rules of the security group are only TCP 80 and 443 (console: EC2 → Security Groups → `autoops-demo`).

In `destroy`: repeat the same command until it finishes.

# Reference

## Checks without an AWS account

```bash
cd infra/terraform
terraform init -backend=false
terraform fmt -check -recursive && terraform validate && terraform test   # mocked provider, no credentials
```

`terraform plan` does need credentials (it looks up the AMI and the availability zones).

## First boot and automatic termination

[`first_boot.sh`](first_boot.sh) is the user data of the instance. Its first action is to arm `autoops-terminate.timer`, which
runs `/usr/local/sbin/autoops-terminate` every minute: past the deadline (`auto_terminate_hours` after first boot, absolute)
or past that uptime, it powers off, and a power-off **terminates** the instance, deletes its volume and releases its IP.
Then it installs Docker and clones the repository at `image_tag`. It does not start the stack.

- A reboot does not extend the deadline. Shutting down can take up to 90 s more if a container does not stop.
- Any `poweroff` terminates the instance and its data, not only this one. A `reboot` does not.
- If the timer cannot be armed the host powers off at once: an instance that terminates by itself in the first minute
  means that (Actions → Monitor and troubleshoot → Get system log, in the console).
- If a later step fails, the deadline stays armed. See `cloud-init status --long` and `/var/log/cloud-init-output.log`.
- It cannot act if cloud-init never runs or the kernel hangs: check the console when you finish.
- The network pieces and the key pair remain (they are not billed): `terraform destroy` removes them.

Checks, on the instance: `systemctl status autoops-terminate.timer` (its description shows the deadline) and
`cat /usr/local/sbin/autoops-terminate`. Locally: `scripts/ci/test_first_boot.sh`.

## `.env` on the instance

`sudo /opt/autoops/scripts/ops/init_demo_env.sh` asks for the domain, the Let's Encrypt e-mail and the OpenAI key (not shown),
generates the other secrets and writes `/opt/autoops/.env` (root, 0600). It never overwrites an existing one and ends with
`validate_env.sh`. Use an OpenAI key of its own with a spending limit, and revoke it when the demo is over. Certificates come
from the Let's Encrypt **staging** server (browsers do not trust them) until `ACME_CA_SERVER` is emptied.

Keep the demo to about 10 tickets being analysed at once: each one holds a database connection and the pool has 15 ([US-BE-003](../../.claude/context/user_stories/epic_16_backend/US-BE-003_db_pool_background_tasks.md)).

## What the policy allows

| Statement | Allows |
|---|---|
| `ReadEc2` | Read the EC2 resources Terraform manages, plus snapshots and addresses to look for leftovers; `us-east-2` only |
| `ReadUbuntuAmiParameter` | Read Canonical's public AMI parameter |
| `CreateFreeResources` | Create the VPC pieces and the security group, import the SSH key (none is billed) |
| `ManageOnlyDemoResources` | Change or delete only what is tagged `Project=autoops-demo`, including terminating the instance |
| `SetShutdownToTerminateOnly` | Set the shutdown behaviour to `terminate`, which the provider does on creation; not to `stop` |
| `CreateSecurityGroupRules` | The rules of the group (the group itself must carry the tag) |
| `LaunchOnlyT3Small`, `LaunchOnlySmallEncryptedGp3`, `LaunchDependencies` | Launch only a tagged `t3.small` with IMDSv2 and encrypted gp3 volumes of up to 16 GiB |
| `TagOnlyAtCreation` | Tag a resource while creating it, never an existing one |

It does not limit **how many** instances are launched; the budget alert covers that. If Terraform is denied an action,
add only that action with its reason, in the policy and in the story.
