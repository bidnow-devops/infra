variable "identifier" {
  description = "DB instance name, e.g. app-be-dev."
  type        = string
}

variable "vpc_id" {
  type = string
}

variable "subnet_ids" {
  description = "Database subnets (no internet route)."
  type        = list(string)
}

variable "allowed_security_groups" {
  description = "Security groups that may connect on 5432, as a map of static name => security group id (e.g. { eks_cluster = module.eks.cluster_security_group_id })."
  type        = map(string)
}

variable "kms_key_arn" {
  description = "Encrypts storage, the master password secret and Performance Insights."
  type        = string
}

variable "engine_major_version" {
  type    = string
  default = "17"
}

variable "instance_class" {
  type = string
}

variable "db_name" {
  type    = string
  default = "app"
}

variable "username" {
  type    = string
  default = "app_admin"
}

variable "allocated_storage" {
  type    = number
  default = 20
}

variable "max_allocated_storage" {
  type    = number
  default = 100
}

variable "multi_az" {
  type = bool
}

variable "backup_retention_days" {
  type = number
}

variable "deletion_protection" {
  type = bool
}

variable "final_snapshot" {
  description = "Take a snapshot when the instance is deleted."
  type        = bool
}

variable "performance_insights" {
  type    = bool
  default = false
}
