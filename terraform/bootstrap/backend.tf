# Rename to backend.tf AFTER the first apply, then run:
#   terraform init -migrate-state -backend-config="bucket=<state_bucket output>"
# The foundation state then moves into the bucket it created itself.
terraform {
  backend "s3" {
    key          = "bootstrap/terraform.tfstate"
    region       = "eu-west-3"
    encrypt      = true
    use_lockfile = true
  }
}
