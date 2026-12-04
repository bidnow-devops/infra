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
