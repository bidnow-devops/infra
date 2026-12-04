variable "project" {
  description = "Short project name, used as a name prefix."
  type        = string
}

variable "stage" {
  description = "nonprod (runs the dev and staging namespaces) or prod (runs the prod namespace)."
  type        = string

  validation {
    condition     = contains(["nonprod", "prod"], var.stage)
    error_message = "stage must be nonprod or prod."
  }
}

variable "region" {
  type = string
}

variable "vpc_cidr" {
  description = "CIDR of this stage's VPC. Stages get separate, non-peered VPCs."
  type        = string
}

variable "instance_type" {
  description = "EC2 type for the k3s server. t3.small (2 vCPU, 2 GiB) is free-plan eligible and fits the app."
  type        = string
  default     = "t3.small"
}

variable "root_volume_gb" {
  description = "Size of the encrypted root disk (OS, k3s, container images, app data)."
  type        = number
  default     = 20
}

variable "k3s_version" {
  description = "Pinned k3s release, e.g. v1.37.3+k3s1."
  type        = string
}

variable "helm_version" {
  description = "Pinned Helm release installed on the server."
  type        = string
}

variable "helm_sha256" {
  description = "sha256 of helm-<version>-linux-amd64.tar.gz (from https://get.helm.sh/<file>.sha256sum)."
  type        = string
}

variable "ecr_repository_names" {
  description = "ECR repositories the server may pull from."
  type        = list(string)
}

variable "http_ingress_cidrs" {
  description = "Who may reach the apps on port 80."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}
