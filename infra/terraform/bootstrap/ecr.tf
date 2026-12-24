
# Create ecr repositories for docker images


resource "aws_ecr_repository" "repos" {
  for_each = var.ecr_repositories

  name                 = "${var.project_name}-${var.env}-${each.value}"
  image_tag_mutability = var.ecr_image_tag_mutability

  image_scanning_configuration {
    scan_on_push = var.ecr_scan_on_push
  }

  encryption_configuration {
    encryption_type = "AES256"
  }

  tags = merge(local.common_tags, {
    Name      = "${var.project_name}-${var.env}-${each.value}"
    ImageRole = each.key
  })
}

resource "aws_ecr_lifecycle_policy" "images" {
  for_each = aws_ecr_repository.repos

  repository = each.value.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire untagged images after 1 day"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 1
        }
        action = {
          type = "expire"
        }
      },
      {
        rulePriority = 2
        description  = "Retain only the most recent N tagged images"
        selection = {
          tagStatus     = "tagged"
          tagPrefixList = ["v", "sha-", "latest"]
          countType     = "imageCountMoreThan"
          countNumber   = var.ecr_keep_tagged_images
        }
        action = {
          type = "expire"
        }
      }
    ]
  })
}
