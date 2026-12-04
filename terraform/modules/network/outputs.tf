output "vpc_id" {
  value = aws_vpc.this.id
}

output "vpc_cidr" {
  value = aws_vpc.this.cidr_block
}

output "public_subnet_ids" {
  value = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  value = aws_subnet.private[*].id
}

output "database_subnet_ids" {
  value = aws_subnet.database[*].id
}

output "database_subnet_cidrs" {
  description = "Used by Kubernetes NetworkPolicies to allow backend -> database egress."
  value       = aws_subnet.database[*].cidr_block
}

output "nat_public_ips" {
  description = "Outbound IPs of the cluster. Give these to third parties that allow-list by IP."
  value       = aws_eip.nat[*].public_ip
}
