# Ephemeral AWS demo (US-AWS-001). Local state on purpose: a remote backend would outlive the demo.
terraform {
  required_version = ">= 1.11, < 2.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.74.0"
    }
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = local.tags
  }
}

locals {
  # iam-policy.json only lets the operator manage resources that carry this tag, and it is how leftovers are found
  # if the state is lost: do not change it without changing the policy.
  tags = { Project = "autoops-demo" }
}
