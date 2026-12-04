variable "region" {
  description = "AWS region for everything in this project."
  type        = string
  default     = "eu-central-1"
}

variable "project" {
  description = "Short project name. Used as a prefix for resource names (app-nonprod, app-frontend, ...)."
  type        = string
  default     = "app"
}

variable "github_org" {
  description = "GitHub organization or user that owns the repos, e.g. \"my-company\"."
  type        = string
}

variable "infra_repo" {
  description = "Name of this repository."
  type        = string
  default     = "infra"
}

variable "app_repos" {
  description = "Application repos that build images. Map of repo name => ECR repositories it may push to (a monorepo can push to several)."
  type        = map(list(string))
  default = {
    frontend = ["app-frontend"]
    backend  = ["app-backend"]
  }
}

variable "nonprod_deploy_environments" {
  description = "GitHub Environments (in the infra repo) whose jobs may deploy to the non-prod cluster."
  type        = list(string)
  default     = ["fe-dev", "be-dev", "staging"]
}
