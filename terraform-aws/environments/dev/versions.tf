terraform {
  required_version = ">= 1.9.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.72.0"
    }
  }

  # State stays on your laptop (git-ignored) for now. For a team, move it to an
  # S3 backend with use_lockfile = true.
  backend "local" {
    path = "terraform.tfstate"
  }
}
