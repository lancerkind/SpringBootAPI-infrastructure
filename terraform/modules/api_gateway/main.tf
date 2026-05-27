variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "private_subnet_ids" {
  description = "Private app subnet IDs for VPC Link"
  type        = list(string)
}

variable "vpc_link_sg_id" {
  description = "Security group for VPC Link"
  type        = string
}

variable "beanstalk_listener_arn" {
  description = "Listener ARN of the private app LB"
  type        = string
}

variable "project_name" {
  description = "Project name"
  type        = string
}

variable "environment" {
  description = "Environment name"
  type        = string
}

variable "keycloak_issuer_uri" {
  description = "Keycloak issuer URI"
  type        = string
}

variable "keycloak_client_id" {
  description = "Keycloak client ID"
  type        = string
  default     = "agilenoir-api"
}

variable "api_domain_name" {
  description = "Public DNS name for API (e.g., api.podluminary.com)"
  type        = string
}

variable "hosted_zone_id" {
  description = "Route 53 hosted zone ID"
  type        = string
}

variable "certificate_arn" {
  description = "ACM certificate ARN for the API Gateway"
  type        = string
  default     = ""
}

variable "create_certificate" {
  description = "Whether to create an ACM certificate"
  type        = bool
  default     = true
}

# ACM Certificate for API Gateway
resource "aws_acm_certificate" "api" {
  count             = var.create_certificate ? 1 : 0
  domain_name       = var.api_domain_name
  validation_method = "DNS"

  tags = {
    Name = "${var.project_name}-api-cert-${var.environment}"
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "api_cert_validation" {
  for_each = var.create_certificate ? {
    for dvo in aws_acm_certificate.api[0].domain_validation_options : dvo.domain_name => dvo
  } : {}

  allow_overwrite = true
  name            = each.value.resource_record_name
  records         = [each.value.resource_record_value]
  ttl             = 60
  type            = each.value.resource_record_type
  zone_id         = var.hosted_zone_id
}

resource "aws_acm_certificate_validation" "api" {
  count                   = var.create_certificate ? 1 : 0
  certificate_arn         = aws_acm_certificate.api[0].arn
  validation_record_fqdns = [for record in aws_route53_record.api_cert_validation : record.fqdn]
}

locals {
  certificate_arn = var.create_certificate ? aws_acm_certificate_validation.api[0].certificate_arn : var.certificate_arn
}

# VPC Link
resource "aws_apigatewayv2_vpc_link" "main" {
  name               = "${var.project_name}-vpc-link-${var.environment}"
  security_group_ids = [var.vpc_link_sg_id]
  subnet_ids         = var.private_subnet_ids

  tags = {
    Name = "${var.project_name}-vpc-link-${var.environment}"
  }
}

# API Gateway
resource "aws_apigatewayv2_api" "main" {
  name          = "${var.project_name}-api-${var.environment}"
  protocol_type = "HTTP"
}

# Custom Domain Name
resource "aws_apigatewayv2_domain_name" "api" {
  domain_name = var.api_domain_name

  domain_name_configuration {
    certificate_arn = local.certificate_arn
    endpoint_type   = "REGIONAL"
    security_policy = "TLS_1_2"
  }
}

resource "aws_apigatewayv2_api_mapping" "api" {
  api_id      = aws_apigatewayv2_api.main.id
  domain_name = aws_apigatewayv2_domain_name.api.id
  stage       = aws_apigatewayv2_stage.default.id
}

resource "aws_route53_record" "api" {
  name    = aws_apigatewayv2_domain_name.api.domain_name
  type    = "A"
  zone_id = var.hosted_zone_id

  alias {
    name                   = aws_apigatewayv2_domain_name.api.domain_name_configuration[0].target_domain_name
    zone_id                = aws_apigatewayv2_domain_name.api.domain_name_configuration[0].hosted_zone_id
    evaluate_target_health = false
  }
}

# JWT Authorizer
resource "aws_apigatewayv2_authorizer" "keycloak" {
  api_id           = aws_apigatewayv2_api.main.id
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]
  name             = "keycloak-authorizer"

  jwt_configuration {
    audience = [var.keycloak_client_id]
    issuer   = var.keycloak_issuer_uri
  }
}

# Private Integration
resource "aws_apigatewayv2_integration" "beanstalk" {
  api_id           = aws_apigatewayv2_api.main.id
  integration_type = "HTTP_PROXY"
  integration_uri  = var.beanstalk_listener_arn

  connection_type = "VPC_LINK"
  connection_id   = aws_apigatewayv2_vpc_link.main.id
  # method_pairs {
  #   detailed_metrics_enabled = false
  #   http_method              = "ANY"
  # }

  payload_format_version = "1.0"
  integration_method     = "ANY"
}

# Routes
resource "aws_apigatewayv2_route" "root" {
  api_id    = aws_apigatewayv2_api.main.id
  route_key = "ANY /"
  target    = "integrations/${aws_apigatewayv2_integration.beanstalk.id}"

  authorization_type = "JWT"
  authorizer_id      = aws_apigatewayv2_authorizer.keycloak.id
}

resource "aws_apigatewayv2_route" "proxy" {
  api_id    = aws_apigatewayv2_api.main.id
  route_key = "ANY /{proxy+}"
  target    = "integrations/${aws_apigatewayv2_integration.beanstalk.id}"

  authorization_type = "JWT"
  authorizer_id      = aws_apigatewayv2_authorizer.keycloak.id
}

# Default stage
resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.main.id
  name        = "$default"
  auto_deploy = true
}

output "api_gateway_url" {
  value = aws_apigatewayv2_api.main.api_endpoint
}

output "api_custom_domain_url" {
  value = "https://${var.api_domain_name}"
}
