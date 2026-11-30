# The single instance of the demo. It has no IAM role.

# Canonical's public parameter with the current Ubuntu 26.04 AMI.
data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/26.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

resource "aws_key_pair" "operator" {
  key_name = "autoops-demo"
  # Type and key only: the comment usually holds user@host or an e-mail address.
  public_key = join(" ", slice(split(" ", trimspace(file(pathexpand(var.ssh_public_key_path)))), 0, 2))
}

resource "aws_instance" "demo" {
  ami                         = data.aws_ssm_parameter.ubuntu.insecure_value
  instance_type               = var.instance_type
  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.demo.id]
  key_name                    = aws_key_pair.operator.key_name
  associate_public_ip_address = true

  # No secrets: user data is readable in the state and from the instance metadata. The three values are validated or
  # quoted, so they cannot inject anything into the script.
  user_data = join("\n", [
    "#!/usr/bin/env bash",
    "export AUTO_TERMINATE_HOURS='${var.auto_terminate_hours}'",
    "export REPOSITORY_URL='${var.repository_url}'",
    "export IMAGE_TAG='${var.image_tag}'",
    file("${path.module}/first_boot.sh"),
  ])
  # A new commit or deadline means a new instance: changing user data in place would stop and start it.
  user_data_replace_on_change = true

  # A shutdown from inside the instance deletes it with its disk and releases the public IPv4: a stopped instance
  # would keep billing the volume.
  instance_initiated_shutdown_behavior = "terminate"

  credit_specification {
    # In `standard` a T3 starts without credits and first boot would run at the baseline.
    cpu_credits = "unlimited"
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
    # One hop: the containers cannot reach the metadata service.
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gb
    encrypted             = true
    delete_on_termination = true
  }

  # Not `root_block_device.tags`: those are applied after the launch, which the IAM policy does not allow.
  volume_tags = local.tags

  lifecycle {
    # A newer AMI must not replace a running demo.
    ignore_changes = [ami]
  }

  depends_on = [aws_route.internet, aws_route_table_association.public]
}
