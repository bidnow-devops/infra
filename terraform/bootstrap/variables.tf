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

variable "github_org_id" {
  description = "Numeric id of the GitHub org (gh api orgs/<org> --jq .id). Part of GitHub's immutable OIDC subject."
  type        = string
}

variable "github_repo_ids" {
  description = "Numeric id of every repo that assumes a role: the infra repo and each app repo (gh api repos/<org>/<repo> --jq .id)."
  type        = map(string)

  validation {
    condition     = alltrue([for id in values(var.github_repo_ids) : can(regex("^[0-9]+$", id))])
    error_message = "Repo ids are numbers, e.g. \"1477613537\"."
  }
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
