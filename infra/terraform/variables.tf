# No secrets here: every Terraform variable, even a `sensitive` one, ends up in the state.

variable "region" {
  description = "AWS region. The IAM policy of the demo only allows us-east-1."
  type        = string
  default     = "us-east-1"
}

variable "instance_type" {
  description = "EC2 instance type (amd64: the published images have no arm64 variant). The IAM policy only allows t3.small."
  type        = string
  default     = "t3.small"
}

variable "root_volume_gb" {
  description = "Size of the root volume in GiB. The IAM policy allows up to 16."
  type        = number
  default     = 16

  validation {
    condition     = var.root_volume_gb >= 12 && var.root_volume_gb <= 16 && floor(var.root_volume_gb) == var.root_volume_gb
    error_message = "root_volume_gb must be a whole number between 12 and 16."
  }
}

variable "vpc_cidr" {
  description = "Range of the demo VPC. Keep it out of 172.16.0.0/12, which Docker uses for its networks."
  type        = string
  default     = "10.42.0.0/24"

  validation {
    condition     = can(cidrsubnet(var.vpc_cidr, 1, 0))
    error_message = "vpc_cidr must be a valid CIDR block."
  }
}

variable "admin_cidr" {
  description = "Public IPv4 of the operator as a /32: the only source allowed to reach SSH. Apply again when it changes."
  type        = string

  validation {
    condition = (
      can(regex("^[0-9]{1,3}(\\.[0-9]{1,3}){3}/32$", var.admin_cidr)) &&
      can(cidrhost(var.admin_cidr, 0)) &&
      var.admin_cidr != "0.0.0.0/32"
    )
    error_message = "admin_cidr must be one IPv4 address with /32, e.g. 203.0.113.10/32."
  }
}

variable "ssh_public_key_path" {
  description = "Path of the ed25519 PUBLIC key installed for the `ubuntu` user."
  type        = string
  default     = "~/.ssh/id_ed25519.pub"

  # Also keeps a private key from being read into the state by mistake.
  validation {
    condition     = can(regex("^ssh-ed25519 [A-Za-z0-9+/=]+( [^\\n]*)?\\n?$", file(pathexpand(var.ssh_public_key_path))))
    error_message = "ssh_public_key_path must point to a readable file with exactly one ed25519 public key."
  }
}

variable "image_tag" {
  description = "Full SHA of the published `main` commit to run: the repository is checked out and the images pulled at it."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{40}$", var.image_tag))
    error_message = "image_tag must be a full 40-character lowercase commit SHA."
  }
}

variable "auto_terminate_hours" {
  description = "Hours after first boot at which the instance shuts itself down, which terminates it."
  type        = number
  default     = 4

  validation {
    condition = (
      var.auto_terminate_hours >= 1 && var.auto_terminate_hours <= 12 &&
      floor(var.auto_terminate_hours) == var.auto_terminate_hours
    )
    error_message = "auto_terminate_hours must be a whole number between 1 and 12."
  }
}

variable "repository_url" {
  description = "Public repository cloned on the instance."
  type        = string
  default     = "https://github.com/Sanchochx/autoOps.git"

  validation {
    condition     = can(regex("^https://[A-Za-z0-9._/-]+$", var.repository_url))
    error_message = "repository_url must be a plain https:// URL without credentials."
  }
}
