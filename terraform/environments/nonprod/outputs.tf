output "cluster_name" {
  value = module.environment.cluster_name
}

output "vpc_id" {
  value = module.environment.vpc_id
}

output "vpc_cidr" {
  value = module.environment.vpc_cidr
}

output "database_subnet_cidrs" {
  value = module.environment.database_subnet_cidrs
}

output "nat_public_ips" {
  value = module.environment.nat_public_ips
}

output "certificate_arn" {
  value = module.environment.certificate_arn
}

output "databases" {
  value = module.environment.databases
}
