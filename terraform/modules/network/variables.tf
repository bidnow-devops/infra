variable "name" {
  description = "Name prefix, e.g. app-nonprod."
  type        = string
}

variable "region" {
  type = string
}

variable "cidr" {
  description = "VPC CIDR. Must not overlap with other VPCs you may ever connect (peering, VPN)."
  type        = string
}

variable "az_count" {
  description = "Number of Availability Zones (2 for non-prod, 3 for prod)."
  type        = number

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "Use 2 or 3 AZs. RDS and EKS need at least 2."
  }
}

variable "single_nat_gateway" {
  description = "true = one NAT for all AZs (cheaper, AZ-level single point of failure). false = one per AZ."
  type        = bool
}

variable "enable_interface_endpoints" {
  description = "Create interface endpoints for ECR, STS, Secrets Manager, CloudWatch Logs (costs per AZ-hour)."
  type        = bool
  default     = false
}

variable "enable_flow_logs" {
  type    = bool
  default = true
}

variable "flow_logs_retention_days" {
  type    = number
  default = 30
}
