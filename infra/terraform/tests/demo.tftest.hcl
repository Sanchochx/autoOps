# terraform test: mocked provider, so it needs neither an AWS account nor credentials.

mock_provider "aws" {
  override_data {
    target = data.aws_ssm_parameter.ubuntu
    values = { insecure_value = "ami-11111111111111111" }
  }

  override_data {
    target = data.aws_ec2_instance_type_offerings.available
    values = { locations = ["us-east-1c", "us-east-1a"] }
  }
}

variables {
  admin_cidr          = "203.0.113.10/32"
  image_tag           = "0123456789abcdef0123456789abcdef01234567"
  ssh_public_key_path = "tests/fixtures/ed25519_public_key.txt"
}

run "defaults" {
  command = plan

  assert {
    condition     = var.region == "us-east-1" && aws_instance.demo.instance_type == "t3.small"
    error_message = "The demo must default to a t3.small in us-east-1."
  }
  assert {
    condition     = var.auto_terminate_hours == 4
    error_message = "auto_terminate_hours must default to 4."
  }
  assert {
    condition     = aws_subnet.public.availability_zone == "us-east-1a"
    error_message = "The subnet must be in a zone that offers the instance type."
  }
}

run "network_exposure" {
  command = plan

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.ssh.cidr_ipv4 == "203.0.113.10/32" &&
      aws_vpc_security_group_ingress_rule.ssh.from_port == 22 &&
      aws_vpc_security_group_ingress_rule.ssh.to_port == 22 &&
      aws_vpc_security_group_ingress_rule.ssh.ip_protocol == "tcp"
    )
    error_message = "SSH must be open to admin_cidr only, on port 22 only."
  }
  assert {
    condition = (
      toset([for r in aws_vpc_security_group_ingress_rule.web : r.from_port]) == toset([80, 443]) &&
      alltrue([for r in aws_vpc_security_group_ingress_rule.web : r.from_port == r.to_port && r.ip_protocol == "tcp"])
    )
    error_message = "Only TCP 80 and 443 may be open to the Internet."
  }
  assert {
    condition = (
      toset([for r in aws_vpc_security_group_egress_rule.web : r.from_port]) == toset([80, 443]) &&
      alltrue([for r in aws_vpc_security_group_egress_rule.web : r.from_port == r.to_port && r.ip_protocol == "tcp"])
    )
    error_message = "Egress must be limited to TCP 80 and 443."
  }
}

run "instance_hardening" {
  command = plan

  assert {
    condition     = aws_instance.demo.instance_initiated_shutdown_behavior == "terminate"
    error_message = "A shutdown from inside must terminate the instance."
  }
  assert {
    condition = (
      aws_instance.demo.root_block_device[0].encrypted &&
      aws_instance.demo.root_block_device[0].delete_on_termination &&
      aws_instance.demo.root_block_device[0].volume_type == "gp3" &&
      aws_instance.demo.root_block_device[0].volume_size == 16
    )
    error_message = "The root volume must be an encrypted 16 GB gp3 deleted on termination."
  }
  assert {
    condition = (
      aws_instance.demo.metadata_options[0].http_tokens == "required" &&
      aws_instance.demo.metadata_options[0].http_put_response_hop_limit == 1
    )
    error_message = "IMDSv2 must be required, with hop limit 1."
  }
  assert {
    condition     = aws_instance.demo.volume_tags["Project"] == "autoops-demo"
    error_message = "The volume must carry the Project tag."
  }
  assert {
    condition     = length(split(" ", aws_key_pair.operator.public_key)) == 2
    error_message = "The comment of the public key must not be uploaded."
  }
}

run "first_boot_is_the_user_data" {
  command = plan

  assert {
    condition = (
      startswith(aws_instance.demo.user_data, "#!/usr/bin/env bash\nexport AUTO_TERMINATE_HOURS='4'\n") &&
      strcontains(aws_instance.demo.user_data, "export IMAGE_TAG='0123456789abcdef0123456789abcdef01234567'\n") &&
      endswith(aws_instance.demo.user_data, file("first_boot.sh"))
    )
    error_message = "User data must export the deadline and the commit and then run first_boot.sh."
  }
  assert {
    condition     = length(aws_instance.demo.user_data) <= 16384
    error_message = "User data is limited to 16 KiB."
  }
  assert {
    condition     = aws_instance.demo.user_data_replace_on_change
    error_message = "A change of user data must create a new instance, with a new deadline."
  }
}

# The operator's policy (iam-policy.json) must allow exactly what the code asks for. `one` fails if a statement is missing.
run "iam_policy_matches_the_code" {
  command = plan

  assert {
    condition = (
      one([for s in jsondecode(file("iam-policy.json")).Statement : s.Condition if s.Sid == "LaunchOnlyT3Small"]).StringEquals["ec2:InstanceType"] == aws_instance.demo.instance_type &&
      one([for s in jsondecode(file("iam-policy.json")).Statement : s.Condition if s.Sid == "LaunchOnlyT3Small"]).StringEquals["ec2:MetadataHttpTokens"] == aws_instance.demo.metadata_options[0].http_tokens &&
      one([for s in jsondecode(file("iam-policy.json")).Statement : s.Condition if s.Sid == "LaunchOnlyT3Small"]).StringEquals["aws:RequestTag/Project"] == aws_instance.demo.volume_tags["Project"]
    )
    error_message = "Instance type, IMDSv2 and tag must match the LaunchOnlyT3Small statement."
  }
  assert {
    condition = (
      one([for s in jsondecode(file("iam-policy.json")).Statement : s.Condition if s.Sid == "LaunchOnlySmallEncryptedGp3"]).StringEquals["ec2:VolumeType"] == aws_instance.demo.root_block_device[0].volume_type &&
      tonumber(one([for s in jsondecode(file("iam-policy.json")).Statement : s.Condition if s.Sid == "LaunchOnlySmallEncryptedGp3"]).NumericLessThanEquals["ec2:VolumeSize"]) >= aws_instance.demo.root_block_device[0].volume_size &&
      tobool(one([for s in jsondecode(file("iam-policy.json")).Statement : s.Condition if s.Sid == "LaunchOnlySmallEncryptedGp3"]).Bool["ec2:Encrypted"]) == aws_instance.demo.root_block_device[0].encrypted
    )
    error_message = "The root volume must fit the LaunchOnlySmallEncryptedGp3 statement."
  }
  assert {
    condition = (
      one([for s in jsondecode(file("iam-policy.json")).Statement : s.Condition if s.Sid == "ManageOnlyDemoResources"]).StringEquals["aws:RequestedRegion"] == var.region &&
      one([for s in jsondecode(file("iam-policy.json")).Statement : s.Condition if s.Sid == "ManageOnlyDemoResources"]).StringEquals["aws:ResourceTag/Project"] == aws_instance.demo.volume_tags["Project"]
    )
    error_message = "Region and tag must match the ManageOnlyDemoResources statement."
  }
  assert {
    condition = (
      one([for s in jsondecode(file("iam-policy.json")).Statement : s.Condition if s.Sid == "SetShutdownToTerminateOnly"]).StringEquals["ec2:Attribute/InstanceInitiatedShutdownBehavior"] == aws_instance.demo.instance_initiated_shutdown_behavior &&
      one([for s in jsondecode(file("iam-policy.json")).Statement : s.Condition if s.Sid == "SetShutdownToTerminateOnly"]).StringEquals["aws:ResourceTag/Project"] == aws_instance.demo.volume_tags["Project"]
    )
    error_message = "The shutdown behaviour must match the SetShutdownToTerminateOnly statement."
  }
}

# --- Rejected input --------------------------------------------------------------------------------------------------

run "rejects_ssh_open_to_the_world" {
  command         = plan
  expect_failures = [var.admin_cidr]
  variables { admin_cidr = "0.0.0.0/0" }
}

run "rejects_unspecified_address" {
  command         = plan
  expect_failures = [var.admin_cidr]
  variables { admin_cidr = "0.0.0.0/32" }
}

run "rejects_wide_cidr" {
  command         = plan
  expect_failures = [var.admin_cidr]
  variables { admin_cidr = "203.0.113.0/24" }
}

run "rejects_invalid_address" {
  command         = plan
  expect_failures = [var.admin_cidr]
  variables { admin_cidr = "203.0.113.999/32" }
}

run "rejects_address_without_mask" {
  command         = plan
  expect_failures = [var.admin_cidr]
  variables { admin_cidr = "203.0.113.10" }
}

run "rejects_moving_tag" {
  command         = plan
  expect_failures = [var.image_tag]
  variables { image_tag = "latest" }
}

run "rejects_short_sha" {
  command         = plan
  expect_failures = [var.image_tag]
  variables { image_tag = "0123456" }
}

run "rejects_zero_hours" {
  command         = plan
  expect_failures = [var.auto_terminate_hours]
  variables { auto_terminate_hours = 0 }
}

run "rejects_too_many_hours" {
  command         = plan
  expect_failures = [var.auto_terminate_hours]
  variables { auto_terminate_hours = 13 }
}

run "rejects_fractional_hours" {
  command         = plan
  expect_failures = [var.auto_terminate_hours]
  variables { auto_terminate_hours = 1.5 }
}

run "rejects_file_that_is_not_a_public_key" {
  command         = plan
  expect_failures = [var.ssh_public_key_path]
  variables { ssh_public_key_path = "versions.tf" }
}

run "rejects_repository_with_quotes" {
  command         = plan
  expect_failures = [var.repository_url]
  variables { repository_url = "https://example.com/x'; reboot; '" }
}

run "rejects_repository_with_credentials" {
  command         = plan
  expect_failures = [var.repository_url]
  variables { repository_url = "https://user:token@example.com/x.git" }
}

run "rejects_large_volume" {
  command         = plan
  expect_failures = [var.root_volume_gb]
  variables { root_volume_gb = 17 }
}

# --- A running demo is never replaced by accident (applies against the mock only) --------------------------------------

run "first_apply" {
  command = apply
}

run "new_ip_ami_and_zones_keep_the_instance" {
  command = apply

  variables { admin_cidr = "198.51.100.20/32" }

  override_data {
    target = data.aws_ssm_parameter.ubuntu
    values = { insecure_value = "ami-22222222222222222" }
  }
  override_data {
    target = data.aws_ec2_instance_type_offerings.available
    values = { locations = ["us-east-1d"] }
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.ssh.cidr_ipv4 == "198.51.100.20/32"
    error_message = "A new operator address must update the SSH rule."
  }
  assert {
    condition = (
      aws_instance.demo.id == run.first_apply.instance_id &&
      aws_instance.demo.ami == "ami-11111111111111111" &&
      aws_subnet.public.availability_zone == "us-east-1a"
    )
    error_message = "A new address, AMI or zone list must not replace the running instance."
  }
}
