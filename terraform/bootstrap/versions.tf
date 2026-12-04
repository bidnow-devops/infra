terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Step 2 of first-time setup: AFTER the first `terraform apply` has created the bucket,
  # uncomment this block and run `terraform init -migrate-state`.
  # Bucket name = output state_bucket ("<project>-tfstate-<account id>").
  # backend "s3" {
  #   bucket       = "app-tfstate-280995444204"
  #   key          = "bootstrap/terraform.tfstate"
  #   region       = "eu-central-1"
  #   encrypt      = true
  #   use_lockfile = true
  # }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = var.project
      ManagedBy   = "terraform"
      Stack       = "bootstrap"
      Environment = "bootstrap"
    }
  }
}
