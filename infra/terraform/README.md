# Ephemeral AWS demo (US-AWS-001)

One EC2 instance in a minimal VPC to show AutoOps over HTTPS for a few hours and destroy it. Decisions, cost and
acceptance criteria: [US-AWS-001](../../.claude/context/user_stories/epic_17_aws_demo/US-AWS-001_terraform_demo.md).

> **Do not run `terraform apply` yet.** The automatic termination is tested on a local VM but not on AWS, and the
> deployment guide is still to come (AC-6). The first `apply` uses `-var auto_terminate_hours=1` and is
> watched in the console until the instance is `terminated`.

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

## IAM user for Terraform

The root user only creates the account and this IAM user. It gets MFA and **no access keys**.

### 1. Account (root, console)

1. Create the account with the free plan and turn on MFA for the root user. Check that root has no access keys.
2. Billing and Cost Management → Budgets: create a budget with an e-mail alert. The IAM user has no billing permissions.

### 2. Policy and user (console)

1. IAM → Policies → Create policy → JSON: paste [`iam-policy.json`](iam-policy.json). Name: `autoops-demo-terraform`. It has to be a
   customer managed policy; it is too long for an inline one.
2. IAM → Users → Create user `autoops-demo`, **without** console access. Attach only `autoops-demo-terraform`.
3. User → Security credentials → Create access key → Command Line Interface. The secret is shown once.

### 3. Credentials on your machine

```bash
sudo dnf install awscli2                     # Fedora; other systems: AWS CLI v2 documentation
aws configure --profile autoops-demo         # region us-east-1; stored in ~/.aws, never in the repository
export AWS_PROFILE=autoops-demo AWS_REGION=us-east-1
aws sts get-caller-identity                  # the ARN must end in user/autoops-demo, never in :root
```

### 4. Check the limits before using it

`--dry-run` creates nothing: AWS answers `DryRunOperation` if the call would be allowed and `UnauthorizedOperation` if not.
The launch checks need the default VPC that new accounts have.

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

aws ec2 describe-vpcs --region us-west-2     # UnauthorizedOperation (region)
aws iam list-users                           # AccessDenied
aws s3 ls                                    # AccessDenied
```

### What the policy allows

| Statement | Allows |
|---|---|
| `ReadEc2` | Read the EC2 resources Terraform manages, plus snapshots and addresses to look for leftovers; `us-east-1` only |
| `ReadUbuntuAmiParameter` | Read Canonical's public AMI parameter |
| `CreateFreeResources` | Create the VPC pieces and the security group, import the SSH key (none is billed) |
| `ManageOnlyDemoResources` | Change or delete only what is tagged `Project=autoops-demo`, including terminating the instance |
| `SetShutdownToTerminateOnly` | Set the shutdown behaviour to `terminate`, which the provider does on creation; not to `stop` |
| `CreateSecurityGroupRules` | The rules of the group (the group itself must carry the tag) |
| `LaunchOnlyT3Small`, `LaunchOnlySmallEncryptedGp3`, `LaunchDependencies` | Launch only a tagged `t3.small` with IMDSv2 and encrypted gp3 volumes of up to 16 GiB |
| `TagOnlyAtCreation` | Tag a resource while creating it, never an existing one |

It does not limit **how many** instances are launched; the budget alert covers that. If Terraform is denied an action,
add only that action with its reason, in the policy and in the story.

### 5. When the demo is over

After `terraform destroy`: deactivate and delete the access key, delete the user and the policy, and remove the profile
from `~/.aws/credentials` and `~/.aws/config`.
