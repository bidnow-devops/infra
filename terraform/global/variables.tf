variable "region" {
  type    = string
  default = "eu-central-1"
}

variable "project" {
  type    = string
  default = "app"
}

variable "domain" {
  description = "Root domain, e.g. example.com. A Route 53 hosted zone is created for it; you then point your registrar's NS records at it. Empty = no-domain mode (no zone)."
  type        = string
  default     = ""
}

variable "ecr_repositories" {
  description = "Container image repositories, one per application component."
  type        = list(string)
  default     = ["app-frontend", "app-backend"]
}

variable "monthly_budget_usd" {
  description = "Monthly cost alert threshold for the whole account."
  type        = number
  default     = 1200
}

variable "budget_alert_emails" {
  description = "Who gets budget alerts."
  type        = list(string)
}
