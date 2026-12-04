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

# One k3s server that runs the dev and staging namespaces.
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
}
