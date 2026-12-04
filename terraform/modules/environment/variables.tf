variable "project" {
  type = string
}

variable "environment" {
  description = "nonprod or prod. Used in names, tags and the Secrets Manager prefix."
  type        = string

  validation {
    condition     = contains(["nonprod", "prod"], var.environment)
    error_message = "environment must be nonprod or prod."
  }
}

variable "region" {
  type = string
}

variable "domain" {
  description = "Root domain whose Route 53 zone exists (created by the global stack). Empty = no-domain mode."
  type        = string
  default     = ""
}

variable "certificate_domains" {
  description = "Hostnames on this environment's ACM certificate. The first is the primary name. Ignored when domain is empty."
  type        = list(string)
  default     = []

  validation {
    condition     = var.domain == "" || length(var.certificate_domains) > 0
    error_message = "certificate_domains must list at least one hostname when domain is set."
  }
}

variable "vpc_cidr" {
  type = string
}

variable "az_count" {
  type = number
}

variable "single_nat_gateway" {
  type = bool
}

variable "enable_interface_endpoints" {
  type = bool
}

variable "kubernetes_version" {
  type = string
}

variable "cluster_public_access_cidrs" {
  type    = list(string)
  default = ["0.0.0.0/0"]
}

variable "node_groups" {
  type = map(object({
    instance_types = list(string)
    capacity_type  = string
    min_size       = number
    max_size       = number
    desired_size   = number
    disk_size      = optional(number, 50)
    labels         = optional(map(string), {})
  }))
}

variable "databases" {
  description = "One RDS instance per key. Key = namespace that uses it (be-dev, staging, prod)."
  type = map(object({
    instance_class        = string
    allocated_storage     = optional(number, 20)
    multi_az              = bool
    backup_retention_days = number
    deletion_protection   = bool
    final_snapshot        = bool
    performance_insights  = optional(bool, false)
  }))
}

variable "admin_role_arns" {
  type    = list(string)
  default = []
}

variable "viewer_role_arns" {
  type    = list(string)
  default = []
}

variable "platform_role_arn" {
  type = string
}

variable "deploy_role_arn" {
  type = string
}
