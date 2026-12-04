variable "region" {
  type = string
}

variable "project" {
  type = string
}

variable "domain" {
  description = "Root domain. Empty = no-domain mode (no ACM certificate, plain HTTP on the ALB hostname)."
  type        = string
  default     = ""
}

variable "kubernetes_version" {
  type = string
}

variable "admin_role_arns" {
  description = "Human admin roles (e.g. AWSReservedSSO_AdministratorAccess_xxx) with cluster-admin."
  type        = list(string)
  default     = []
}

variable "viewer_role_arns" {
  type    = list(string)
  default = []
}
