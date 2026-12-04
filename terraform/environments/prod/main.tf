terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  backend "s3" {
    key          = "prod/terraform.tfstate"
    region       = "eu-central-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = var.project
      ManagedBy   = "terraform"
      Stack       = "prod"
      Environment = "prod"
    }
  }
}

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
}

module "environment" {
  source = "../../modules/environment"

  project     = var.project
  environment = "prod"
  region      = var.region
  domain      = var.domain

  # No domain = no certificate (plain HTTP on the load balancer hostname).
  certificate_domains = var.domain == "" ? [] : [
    var.domain,
    "www.${var.domain}",
  ]

  vpc_cidr                   = "10.20.0.0/16"
  az_count                   = 3
  single_nat_gateway         = false
  enable_interface_endpoints = true

  kubernetes_version = var.kubernetes_version

  node_groups = {
    general = {
      instance_types = ["m6i.large"]
      capacity_type  = "ON_DEMAND"
      min_size       = 3
      max_size       = 6
      desired_size   = 3
    }
  }

  databases = {
    "prod" = {
      instance_class        = "db.t4g.medium"
      allocated_storage     = 50
      multi_az              = true
      backup_retention_days = 14
      deletion_protection   = true
      final_snapshot        = true
      performance_insights  = true
    }
  }

  admin_role_arns   = var.admin_role_arns
  viewer_role_arns  = var.viewer_role_arns
  platform_role_arn = "arn:aws:iam::${local.account_id}:role/gha-terraform-prod"
  deploy_role_arn   = "arn:aws:iam::${local.account_id}:role/gha-deploy-prod"
}
