output "instance_ids" {
  value = module.host.instance_ids
}

output "public_ips" {
  value = module.host.public_ips
}

output "sslip_domain" {
  value = module.host.sslip_domain
}

output "db_endpoint" {
  value = module.host.db_endpoint
}

output "app_url" {
  description = "Prod's address (the load balancer)."
  value       = module.host.app_url
}
