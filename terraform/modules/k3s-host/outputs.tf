output "instance_ids" {
  value = aws_instance.server[*].id
}

output "public_ips" {
  description = "Elastic IPs of the servers (outbound traffic; inbound too when there is no load balancer)."
  value       = aws_eip.server[*].public_ip
}

output "sslip_domain" {
  description = "Wildcard DNS for the first server's IP: <namespace>.<this> resolves to it (no-load-balancer mode)."
  value       = "${replace(aws_eip.server[0].public_ip, ".", "-")}.sslip.io"
}

output "app_url" {
  description = "Where users reach the stage when there is a load balancer."
  value       = var.load_balancer ? "http://${aws_lb.this[0].dns_name}" : null
}

output "db_endpoint" {
  description = "Postgres on RDS (private address), when database = true."
  value       = var.database ? aws_db_instance.this[0].address : null
}

output "vpc_id" {
  value = aws_vpc.this.id
}
