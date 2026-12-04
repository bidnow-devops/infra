variable "name" {
  description = "Cluster name, e.g. app-nonprod."
  type        = string
}

variable "region" {
  type = string
}

variable "kubernetes_version" {
  description = "EKS Kubernetes version. Check supported ones: aws eks describe-cluster-versions"
  type        = string
}

variable "private_subnet_ids" {
  type = list(string)
}

variable "public_access_cidrs" {
  description = "Who may reach the public Kubernetes API endpoint. 0.0.0.0/0 is needed for GitHub-hosted runners; IAM auth still applies."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "kms_key_arn" {
  description = "Environment KMS key: encrypts Kubernetes Secrets; External Secrets may decrypt with it."
  type        = string
}

variable "node_groups" {
  description = "Managed node groups."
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

variable "admin_role_arns" {
  description = "Human IAM roles that get cluster-admin (e.g. your SSO admin role)."
  type        = list(string)
  default     = []
}

variable "viewer_role_arns" {
  description = "Human IAM roles that get read-only access."
  type        = list(string)
  default     = []
}

variable "platform_role_arn" {
  description = "CI role that installs cluster add-ons (the terraform apply role of this environment)."
  type        = string
}

variable "deploy_role_arn" {
  description = "CI role that deploys applications with Helm."
  type        = string
}

variable "route53_zone_id" {
  description = "Zone ExternalDNS may write to. Empty = no ExternalDNS role, policy or pod identity (no-domain mode)."
  type        = string
  default     = ""
}

variable "secrets_prefix" {
  description = "Secrets Manager name prefix External Secrets may read, e.g. \"nonprod\" allows nonprod/*."
  type        = string
}

variable "log_retention_days" {
  type    = number
  default = 30
}
