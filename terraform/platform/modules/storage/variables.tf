variable "name" {
  description = "Name prefix of the resources."
  type        = string
}

variable "project" {
  description = "Project name (bucket names must start with <project>-env-)."
  type        = string
}

variable "environment" {
  description = "Environment name (preprod or prod)."
  type        = string
}

variable "backup_retention_days" {
  description = "Recovery window of the database backups, in days (the bucket expires files 7 days later)."
  type        = number
}

variable "ebs_snapshots_enabled" {
  description = "Enable the daily EBS snapshot policy."
  type        = bool
}

variable "ebs_snapshot_retention" {
  description = "Number of daily snapshots kept per volume."
  type        = number
}
