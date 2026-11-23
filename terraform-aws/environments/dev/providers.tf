provider "aws" {
  region  = var.aws_region
  profile = var.aws_profile

  # Tags on every resource, so the whole stack is easy to find in the console and in the bill.
  default_tags {
    tags = {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "terraform"
      Repository  = "OnPrem-DevOps-Project/terraform-aws"
    }
  }
}
