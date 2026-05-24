variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Project name"
  type        = string
  default     = "agilenoir"
}

variable "environment" {
  description = "Environment name"
  type        = string
  default     = "poc"
}

variable "keycloak_admin_password" {
  description = "Keycloak admin password"
  type        = string
  sensitive   = true
}

variable "allowed_admin_cidrs" {
  description = "CIDR ranges allowed to access Keycloak admin/control-plane paths"
  type        = list(string)
}

variable "create_certificate" {
  description = "Whether Terraform should create and validate an ACM certificate"
  type        = bool
  default     = true
}

variable "hosted_zone_id" {
  description = "Route 53 hosted zone ID for podluminary.com"
  type        = string
}

variable "keycloak_domain_name" {
  description = "Public DNS name for Keycloak (e.g., auth.podluminary.com)"
  type        = string
  default     = "auth.podluminary.com"
}

variable "api_domain_name" {
  description = "Public DNS name for API (e.g., api.podluminary.com)"
  type        = string
  default     = "api.podluminary.com"
}

variable "certificate_arn" {
  description = "Existing ACM certificate ARN used when create_certificate = false"
  type        = string
  default     = ""
}

variable "app_jar_path" {
  description = "Path to prebuilt Spring Boot JAR"
  type        = string
  default     = "../backend/app.jar"
}
