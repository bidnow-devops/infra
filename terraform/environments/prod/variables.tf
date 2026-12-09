variable "region" {
  type = string
}

variable "project" {
  type = string
}

variable "instance_type" {
  description = "k3s server size. t3.small = 2 vCPU / 2 GiB, free-plan eligible."
  type        = string
  default     = "t3.small"
}

variable "k3s_version" {
  type = string
}

variable "helm_version" {
  type = string
}

variable "helm_sha256" {
  type = string
}

variable "alert_email" {
  description = "Emailed when a server or the app is down. Empty = no email (self-healing still works)."
  type        = string
  default     = ""
}

variable "server_count" {
  description = "Servers behind the load balancer, one per AZ. 2 = survives losing one."
  type        = number
  default     = 2
}
