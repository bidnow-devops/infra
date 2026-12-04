output "ecr_repository_urls" {
  value = { for name, repo in aws_ecr_repository.app : name => repo.repository_url }
}

output "ecr_registry" {
  description = "Registry host, e.g. 123456789012.dkr.ecr.eu-central-1.amazonaws.com"
  value       = "${local.account_id}.dkr.ecr.${var.region}.amazonaws.com"
}

output "route53_zone_id" {
  description = "null in no-domain mode."
  value       = try(aws_route53_zone.primary[0].zone_id, null)
}

output "route53_name_servers" {
  description = "Set these as the NS records at your domain registrar. Empty in no-domain mode."
  value       = try(aws_route53_zone.primary[0].name_servers, [])
}
