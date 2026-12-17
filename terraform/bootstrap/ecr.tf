# Private container registry (BF3). Part of the foundation: images survive
# the destruction of the environments, which pull them at each creation.
# Cost: storage only (about 0.10 USD per GB and month), kept low by the lifecycle policy.

locals {
  ecr_repositories = ["api", "front"]
}

resource "aws_ecr_repository" "app" {
  for_each = toset(local.ecr_repositories)

  # The vae/ prefix is the only one the app pipeline role may push to.
  name                 = "vae/${each.key}"
  image_tag_mutability = "IMMUTABLE"

  # Basic scan on push, free (vulnerabilities of the OS packages).
  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "app" {
  for_each = aws_ecr_repository.app

  repository = each.value.name
  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Delete untagged images after 1 day"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 1
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep the 10 most recent images"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = 10
        }
        action = { type = "expire" }
      },
    ]
  })
}
