variable "terraform_state_bucket_name" {
  description = "The name of the S3 bucket to store Terraform state"
  type        = string
  default     = "springboot-api-poc-tf-state"
}

variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

provider "aws" {
  region = var.aws_region
}

resource "aws_s3_bucket" "terraform_state" {
  bucket = var.terraform_state_bucket_name
  
  # Prevent accidental deletion of this S3 bucket
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id
  versioning_configuration {
    status = "Enabled"
  }
}

# The spec mentions use_lockfile = true which is a newer feature (OpenTofu / Terraform 1.10+)
# To support locking in S3 backend, usually a DynamoDB table is used, 
# but the spec specifically mentions `use_lockfile = true` in the S3 backend block.
# This refers to the native S3 locking support.

output "terraform_state_bucket_arn" {
  value = aws_s3_bucket.terraform_state.arn
}
