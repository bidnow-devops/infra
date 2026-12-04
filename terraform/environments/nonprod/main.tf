terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  backend "s3" {
    key          = "nonprod/terraform.tfstate"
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
      Stack       = "nonprod"
      Environment = "nonprod"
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
  environment = "nonprod"
  region      = var.region
  domain      = var.domain

  # No domain = no certificate (plain HTTP on the load balancer hostname).
  certificate_domains = var.domain == "" ? [] : [
    "dev.${var.domain}",
    "*.dev.${var.domain}",
    "staging.${var.domain}",
  ]

  vpc_cidr                   = "10.10.0.0/16"
  az_count                   = 2
  single_nat_gateway         = true
  enable_interface_endpoints = false

  kubernetes_version = var.kubernetes_version

  node_groups = {
    general = {
      instance_types = ["t3.large", "t3a.large", "m5.large"]
      capacity_type  = "SPOT"
      min_size       = 2
      max_size       = 4
      desired_size   = 3
    }
  }

  databases = {
    "be-dev" = {
      instance_class        = "db.t4g.micro"
      multi_az              = false
      backup_retention_days = 1
      deletion_protection   = false
      final_snapshot        = false
    }
    "staging" = {
      instance_class        = "db.t4g.small"
      multi_az              = false
      backup_retention_days = 3
      deletion_protection   = true
      final_snapshot        = true
    }
  }

  admin_role_arns   = var.admin_role_arns
  viewer_role_arns  = var.viewer_role_arns
  platform_role_arn = "arn:aws:iam::${local.account_id}:role/gha-terraform-nonprod"
  deploy_role_arn   = "arn:aws:iam::${local.account_id}:role/gha-deploy-nonprod"
}
