provider "aws" {
  region = var.region

  # Lifecycle = ephemeral: destroyed at the end of every work session ("make down"),
  # and reported by scripts/check-billable.sh if anything is left behind.
  default_tags {
    tags = {
      Project     = var.project
      Environment = terraform.workspace
      Lifecycle   = "ephemeral"
      ManagedBy   = "terraform"
      Stack       = "platform"
    }
  }
}
