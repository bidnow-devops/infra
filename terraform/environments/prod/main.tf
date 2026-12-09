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

# Route 53 health-check metrics (and so the uptime alarm) exist only in us-east-1.
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"

  default_tags {
    tags = {
      Project     = var.project
      ManagedBy   = "terraform"
      Stack       = "prod"
      Environment = "prod"
    }
  }
}

# Two k3s servers in two AZs behind a load balancer run the prod namespace: either server (or AZ)
# can fail without an outage. Orders are in Postgres on RDS, shared by both.
module "host" {
  source = "../../modules/k3s-host"

  project       = var.project
  stage         = "prod"
  region        = var.region
  vpc_cidr      = "10.20.0.0/16"
  instance_type = var.instance_type

  k3s_version  = var.k3s_version
  helm_version = var.helm_version
  helm_sha256  = var.helm_sha256

  ecr_repository_names = ["${var.project}-frontend", "${var.project}-backend"]

  # High availability
  server_count  = var.server_count
  load_balancer = true

  database               = true # small Postgres on RDS, shared by both servers
  protect_data           = true
  health_check_namespace = "prod"
  alert_email            = var.alert_email

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
}
