output "instance_id" {
  value = aws_instance.server.id
}

output "public_ip" {
  value = aws_eip.server.public_ip
}

output "sslip_domain" {
  description = "Wildcard DNS for the server's IP: <namespace>.<this> resolves to the server."
  value       = "${replace(aws_eip.server.public_ip, ".", "-")}.sslip.io"
}

output "vpc_id" {
  value = aws_vpc.this.id
}
