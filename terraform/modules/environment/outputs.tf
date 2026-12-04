output "cluster_name" {
  value = module.eks.cluster_name
}

output "vpc_id" {
  value = module.network.vpc_id
}

output "vpc_cidr" {
  value = module.network.vpc_cidr
}

output "database_subnet_cidrs" {
  value = module.network.database_subnet_cidrs
}

output "nat_public_ips" {
  value = module.network.nat_public_ips
}

output "kms_key_arn" {
  value = aws_kms_key.env.arn
}

output "certificate_arn" {
  description = "Empty in no-domain mode."
  value       = try(aws_acm_certificate_validation.this[0].certificate_arn, "")
}

output "databases" {
  description = "Per namespace: endpoint and the ARN of the RDS-managed password secret."
  value = {
    for k, db in module.rds : k => {
      identifier = db.identifier
      address    = db.address
      port       = db.port
      secret_arn = db.master_user_secret_arn
    }
  }
}
