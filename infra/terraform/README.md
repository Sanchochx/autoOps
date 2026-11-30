# Ephemeral AWS demo (US-AWS-001)

One EC2 instance in a minimal VPC to show AutoOps over HTTPS for a few hours and destroy it. Decisions, cost and
acceptance criteria: [US-AWS-001](../../.claude/context/user_stories/epic_17_aws_demo/US-AWS-001_terraform_demo.md).

> **Do not run `terraform apply` yet.** The automatic termination (AC-3) is not implemented: an instance created now
> would run, and bill, until someone destroys it. The deployment guide is written in AC-6.

## Checks without an AWS account

```bash
cd infra/terraform
terraform init -backend=false
terraform fmt -check -recursive && terraform validate && terraform test   # mocked provider, no credentials
```

`terraform plan` does need credentials (it looks up the AMI and the availability zones).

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
