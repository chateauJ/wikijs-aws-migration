# Fargate tasks have no NAT, so the pinned Wiki.js image is mirrored here (Issue #7).
resource "aws_ecr_repository" "wikijs" {
  name                 = "wikijs"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "wikijs" {
  repository = aws_ecr_repository.wikijs.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep only the last 5 images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 5
      }
      action = { type = "expire" }
    }]
  })
}
