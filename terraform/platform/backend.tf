# Environment states live under env/<workspace>/ in the foundation bucket: the pipeline
# roles can only reach that prefix. The bucket name holds the account ID, so it is
# passed at init time instead of being committed:
#   terraform init -backend-config="bucket=<state_bucket output of bootstrap>"
# ("make up" and "make down" do it for you.)
terraform {
  backend "s3" {
    key                  = "platform/terraform.tfstate"
    workspace_key_prefix = "env"
    region               = "eu-west-3"
    encrypt              = true
    use_lockfile         = true
  }
}
