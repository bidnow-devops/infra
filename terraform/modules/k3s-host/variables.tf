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

# ---------------------------------------------------------------- high availability

variable "server_count" {
  description = "How many servers (one per AZ). Each is a complete single-node k3s cluster running the same release. More than 1 needs load_balancer."
  type        = number
  default     = 1

  validation {
    condition     = var.server_count >= 1 && var.server_count <= 3
    error_message = "server_count must be 1, 2 or 3."
  }
}

variable "load_balancer" {
  description = "Put an Application Load Balancer in front of the servers. Users then reach the stage on the ALB's address; traffic goes only to servers whose app is ready."
  type        = bool
  default     = false
}

# ---------------------------------------------------------------- data, backups, alerts

variable "database" {
  description = "Create a Postgres database on RDS shared by all of this stage's servers. false = the stage runs Postgres as a pod per namespace (platform/manifests)."
  type        = bool
  default     = false
}

variable "db_instance_class" {
  description = "RDS instance size. db.t4g.micro (2 vCPU burst, 1 GiB) is plenty for the app."
  type        = string
  default     = "db.t4g.micro"
}

variable "protect_data" {
  description = "Turn on deletion protection for the RDS database (terraform destroy then fails until it's turned off)."
  type        = bool
  default     = false
}

variable "snapshot_retain_count" {
  description = "How many daily disk snapshots to keep per server."
  type        = number
  default     = 7
}

variable "alert_email" {
  description = "Who is emailed when a server or the app is down (confirm the subscription email AWS sends). Empty = no email; the self-healing actions still run."
  type        = string
  default     = ""
}

variable "health_check_namespace" {
  description = "Namespace whose /api/readyz the external uptime check watches (without a load balancer: <ns>.<ip>.sslip.io)."
  type        = string
}
