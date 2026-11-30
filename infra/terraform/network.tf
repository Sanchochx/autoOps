# Minimal public network, all of it free of charge: no NAT gateway, load balancer, Elastic IP or IPv6.

# Not every availability zone offers every instance type: pick one that does instead of letting AWS choose.
data "aws_ec2_instance_type_offerings" "available" {
  location_type = "availability-zone"

  filter {
    name   = "instance-type"
    values = [var.instance_type]
  }
}

resource "aws_vpc" "demo" {
  cidr_block = var.vpc_cidr
}

resource "aws_internet_gateway" "demo" {
  vpc_id = aws_vpc.demo.id
}

resource "aws_subnet" "public" {
  vpc_id            = aws_vpc.demo.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 1, 0)
  availability_zone = sort(data.aws_ec2_instance_type_offerings.available.locations)[0]

  lifecycle {
    # A change in the list of zones must not recreate a running demo.
    ignore_changes = [availability_zone]
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.demo.id
}

resource "aws_route" "internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.demo.id
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_security_group" "demo" {
  name        = "autoops-demo"
  description = "AutoOps demo: web from anywhere, SSH from the operator only"
  vpc_id      = aws_vpc.demo.id
}

locals {
  # 80 is needed by the ACME HTTP-01 challenge and redirects everything else to 443.
  web_ports = { http = 80, https = 443 }
}

resource "aws_vpc_security_group_ingress_rule" "web" {
  for_each = local.web_ports

  security_group_id = aws_security_group.demo.id
  description       = "${each.key} from anywhere"
  ip_protocol       = "tcp"
  from_port         = each.value
  to_port           = each.value
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "ssh" {
  security_group_id = aws_security_group.demo.id
  description       = "SSH from the operator"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = var.admin_cidr
}

# apt, GHCR, Docker Hub, GitHub, Let's Encrypt and the LLM API have no fixed ranges, so the destination is open (Trivy
# AWS-0104, accepted in .trivyignore). The VPC resolver and the Amazon time service are not filtered by security groups.
resource "aws_vpc_security_group_egress_rule" "web" {
  for_each = local.web_ports

  security_group_id = aws_security_group.demo.id
  description       = "${each.key} to anywhere"
  ip_protocol       = "tcp"
  from_port         = each.value
  to_port           = each.value
  cidr_ipv4         = "0.0.0.0/0"
}
