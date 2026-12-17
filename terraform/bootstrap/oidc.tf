# OIDC federation: GitHub Actions gets temporary AWS credentials (1 hour at most)
# without any access key stored in GitHub (SEC5).
# AWS validates GitHub tokens against its own trusted authorities, so no thumbprint
# is required.
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}
