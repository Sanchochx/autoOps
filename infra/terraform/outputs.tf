output "instance_id" {
  description = "Instance of the demo."
  value       = aws_instance.demo.id
}

output "public_ip" {
  description = "Address to set on the DNS name. It changes if the instance is recreated."
  value       = aws_instance.demo.public_ip
}

output "ssh_command" {
  description = "SSH access, only from admin_cidr."
  value       = "ssh ubuntu@${aws_instance.demo.public_ip}"
}
