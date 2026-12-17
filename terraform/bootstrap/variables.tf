variable "region" {
  description = "AWS region of the project (Paris)."
  type        = string
  default     = "eu-west-3"
}

variable "project" {
  description = "Short project name, used in resource names and tags."
  type        = string
  default     = "vae-plateforme-logistique"
}

variable "github_owner" {
  description = "GitHub account that owns the repository."
  type        = string
  default     = "Akarys42"
}

variable "github_repository" {
  description = "GitHub repository allowed to assume the pipeline roles."
  type        = string
  default     = "vae-plateforme-logistique"
}

variable "github_owner_id" {
  description = "Numeric ID of the GitHub account, part of the immutable OIDC subject."
  type        = number
  default     = 44778521
}

variable "github_repository_id" {
  description = "Numeric ID of the GitHub repository, part of the immutable OIDC subject."
  type        = number
  default     = 1492997838
}

variable "environments" {
  description = "Environments deployed by the pipelines. Each one has two GitHub environments: <env> (config and app pipelines) and <env>-infra (infra pipeline, approval required)."
  type        = list(string)
  default     = ["preprod", "prod"]
}

variable "domain" {
  description = "Domain registered in Route 53; its hosted zone already exists."
  type        = string
  default     = "vae-ambre-bertucci.eu"
}

variable "alert_email" {
  description = "Address that receives alerts. SES sends a confirmation link to it."
  type        = string
}
