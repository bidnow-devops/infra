terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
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

# Route 53 health-check metrics (and so the uptime alarm) exist only in us-east-1.
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"

  default_tags {
    tags = {
      Project     = var.project
      ManagedBy   = "terraform"
      Stack       = "nonprod"
      Environment = "nonprod"
    }
  }
}

# One k3s server that runs the dev and staging namespaces. It heals itself (recover/reboot
# alarms) and is snapshotted daily (which covers the Postgres pods' data); not multi-server (cost).
module "host" {
  source = "../../modules/k3s-host"

  project       = var.project
  stage         = "nonprod"
  region        = var.region
  vpc_cidr      = "10.10.0.0/16"
  instance_type = var.instance_type

  k3s_version  = var.k3s_version
  helm_version = var.helm_version
  helm_sha256  = var.helm_sha256

  ecr_repository_names = ["${var.project}-frontend", "${var.project}-backend"]

  health_check_namespace = "staging"
  alert_email            = var.alert_email

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
}
