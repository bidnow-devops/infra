locals {
  name = "${var.project}-${var.environment}"

  # No domain = no Route 53 zone lookup, no ACM certificate, no ExternalDNS role.
  has_domain = var.domain != ""
}

data "aws_route53_zone" "primary" {
  count = local.has_domain ? 1 : 0

  name         = var.domain
  private_zone = false
}

data "aws_caller_identity" "current" {}

data "aws_iam_policy_document" "env_key" {
  statement {
    sid       = "EnableIamPolicies"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }
}

resource "aws_kms_key" "env" {
  description             = "${local.name}: EKS secrets, RDS, Secrets Manager"
  policy                  = data.aws_iam_policy_document.env_key.json
  enable_key_rotation     = true
  deletion_window_in_days = 30
}

resource "aws_kms_alias" "env" {
  name          = "alias/${local.name}"
  target_key_id = aws_kms_key.env.key_id
}

module "network" {
  source = "../network"

  name                       = local.name
  region                     = var.region
  cidr                       = var.vpc_cidr
  az_count                   = var.az_count
  single_nat_gateway         = var.single_nat_gateway
  enable_interface_endpoints = var.enable_interface_endpoints
  enable_flow_logs           = true
}

module "eks" {
  source = "../eks"

  name                = local.name
  region              = var.region
  kubernetes_version  = var.kubernetes_version
  private_subnet_ids  = module.network.private_subnet_ids
  public_access_cidrs = var.cluster_public_access_cidrs
  kms_key_arn         = aws_kms_key.env.arn
  node_groups         = var.node_groups

  admin_role_arns   = var.admin_role_arns
  viewer_role_arns  = var.viewer_role_arns
  platform_role_arn = var.platform_role_arn
  deploy_role_arn   = var.deploy_role_arn

  route53_zone_id = local.has_domain ? data.aws_route53_zone.primary[0].zone_id : ""
  secrets_prefix  = var.environment
}

module "rds" {
  source   = "../rds"
  for_each = var.databases

  identifier              = "${var.project}-${each.key}"
  vpc_id                  = module.network.vpc_id
  subnet_ids              = module.network.database_subnet_ids
  allowed_security_groups = { eks_cluster = module.eks.cluster_security_group_id }
  kms_key_arn             = aws_kms_key.env.arn

  instance_class        = each.value.instance_class
  allocated_storage     = each.value.allocated_storage
  multi_az              = each.value.multi_az
  backup_retention_days = each.value.backup_retention_days
  deletion_protection   = each.value.deletion_protection
  final_snapshot        = each.value.final_snapshot
  performance_insights  = each.value.performance_insights
}

resource "aws_acm_certificate" "this" {
  count = local.has_domain ? 1 : 0

  domain_name               = var.certificate_domains[0]
  subject_alternative_names = slice(var.certificate_domains, 1, length(var.certificate_domains))
  validation_method         = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "certificate_validation" {
  for_each = {
    # Not try(): try() turns the whole set unknown at plan time, which breaks for_each on first apply.
    for dvo in(local.has_domain ? aws_acm_certificate.this[0].domain_validation_options : []) : dvo.domain_name => {
      name   = dvo.resource_record_name
      type   = dvo.resource_record_type
      record = dvo.resource_record_value
    }
  }

  zone_id         = data.aws_route53_zone.primary[0].zone_id
  name            = each.value.name
  type            = each.value.type
  records         = [each.value.record]
  ttl             = 300
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "this" {
  count = local.has_domain ? 1 : 0

  certificate_arn         = aws_acm_certificate.this[0].arn
  validation_record_fqdns = [for r in aws_route53_record.certificate_validation : r.fqdn]
}

# These used to be single resources; keep existing ones instead of replacing them.
moved {
  from = aws_acm_certificate.this
  to   = aws_acm_certificate.this[0]
}

moved {
  from = aws_acm_certificate_validation.this
  to   = aws_acm_certificate_validation.this[0]
}
