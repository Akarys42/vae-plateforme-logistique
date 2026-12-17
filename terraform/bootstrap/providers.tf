provider "aws" {
  region = var.region

  # Tags applied to every foundation resource.
  # Lifecycle = foundation: permanent resources, never destroyed between sessions.
  default_tags {
    tags = {
      Project   = var.project
      Lifecycle = "foundation"
      ManagedBy = "terraform"
      Stack     = "bootstrap"
    }
  }
}
