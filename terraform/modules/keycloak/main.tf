variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "private_subnet_ids" {
  description = "Private service subnet IDs"
  type        = list(string)
}

variable "public_subnet_ids" {
  description = "Public subnet IDs"
  type        = list(string)
}

variable "keycloak_tasks_sg_id" {
  description = "Security group for Keycloak tasks"
  type        = string
}

variable "keycloak_alb_sg_id" {
  description = "Security group for Keycloak ALB"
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

variable "domain_name" {
  description = "Public DNS name for Keycloak (e.g., auth.podluminary.com)"
  type        = string
}

variable "hosted_zone_id" {
  description = "Route 53 hosted zone ID"
  type        = string
}

variable "keycloak_admin_password" {
  description = "Keycloak admin password"
  type        = string
  sensitive   = true
}

variable "allowed_admin_cidrs" {
  description = "CIDR ranges allowed to access Keycloak admin paths"
  type        = list(string)
}

variable "certificate_arn" {
  description = "Existing ACM certificate ARN"
  type        = string
  default     = ""
}

variable "create_certificate" {
  description = "Whether to create an ACM certificate"
  type        = bool
  default     = true
}

# ACM Certificate
resource "aws_acm_certificate" "keycloak" {
  count             = var.create_certificate ? 1 : 0
  domain_name       = var.domain_name
  validation_method = "DNS"

  tags = {
    Name = "${var.project_name}-keycloak-cert-${var.environment}"
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "cert_validation" {
  for_each = var.create_certificate ? {
    for dvo in aws_acm_certificate.keycloak[0].domain_validation_options : dvo.domain_name => dvo
  } : {}

  allow_overwrite = true
  name            = each.value.resource_record_name
  records         = [each.value.resource_record_value]
  ttl             = 60
  type            = each.value.resource_record_type
  zone_id         = var.hosted_zone_id
}

resource "aws_acm_certificate_validation" "keycloak" {
  count                   = var.create_certificate ? 1 : 0
  certificate_arn         = aws_acm_certificate.keycloak[0].arn
  validation_record_fqdns = [for record in aws_route53_record.cert_validation : record.fqdn]
}

locals {
  certificate_arn = var.create_certificate ? aws_acm_certificate_validation.keycloak[0].certificate_arn : var.certificate_arn
}

# ALB
resource "aws_lb" "keycloak" {
  name               = "${var.project_name}-keycloak-alb-${var.environment}"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [var.keycloak_alb_sg_id]
  subnets            = var.public_subnet_ids

  tags = {
    Name = "${var.project_name}-keycloak-alb-${var.environment}"
  }
}

resource "aws_security_group_rule" "keycloak_tasks_health_check_from_alb" {
  type                     = "ingress"
  from_port                = 9000
  to_port                  = 9000
  protocol                 = "tcp"
  security_group_id        = var.keycloak_tasks_sg_id
  source_security_group_id = var.keycloak_alb_sg_id
  description              = "Allow Keycloak ALB health checks to ECS tasks on port 9000"
}

resource "aws_lb_target_group" "keycloak" {
  name        = "${var.project_name}-keycloak-tg-${var.environment}"
  port        = 8080
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  health_check {
    path                = "/health/ready"
    port                = "9000"
    protocol            = "HTTP"
    matcher             = "200-399"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "keycloak_https" {
  load_balancer_arn = aws_lb.keycloak.arn
  port              = "443"
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-2016-08"
  certificate_arn   = local.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.keycloak.arn
  }
}

resource "aws_lb_listener" "keycloak_http" {
  load_balancer_arn = aws_lb.keycloak.arn
  port              = "80"
  protocol          = "HTTP"

  default_action {
    type = "redirect"

    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

# Route 53 Record for ALB
resource "aws_route53_record" "keycloak" {
  zone_id = var.hosted_zone_id
  name    = var.domain_name
  type    = "A"

  alias {
    name                   = aws_lb.keycloak.dns_name
    zone_id                = aws_lb.keycloak.zone_id
    evaluate_target_health = true
  }
}

# WAF
resource "aws_wafv2_web_acl" "keycloak" {
  name        = "${var.project_name}-keycloak-waf-${var.environment}"
  description = "WAF for Keycloak ALB"
  scope       = "REGIONAL"

  default_action {
    allow {}
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "keycloak-waf"
    sampled_requests_enabled   = true
  }

  # Block admin access unless from allowed CIDRs
  rule {
    name     = "RestrictAdminAccess"
    priority = 1

    action {
      block {}
    }

    statement {
      and_statement {
        statement {
          or_statement {
            statement {
              byte_match_statement {
                field_to_match {
                  uri_path {}
                }
                positional_constraint = "STARTS_WITH"
                search_string         = "/admin"
                text_transformation {
                  priority = 0
                  type     = "NONE"
                }
              }
            }
            statement {
              byte_match_statement {
                field_to_match {
                  uri_path {}
                }
                positional_constraint = "STARTS_WITH"
                search_string         = "/realms/master"
                text_transformation {
                  priority = 0
                  type     = "NONE"
                }
              }
            }
          }
        }
        statement {
          not_statement {
            statement {
              ip_set_reference_statement {
                arn = aws_wafv2_ip_set.allowed_admins.arn
              }
            }
          }
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "RestrictAdminAccess"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "RateLimit"
    priority = 2

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = 2000
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "RateLimit"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "AWSManagedRulesCommonRuleSet"
    priority = 3

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesCommonRuleSet"
      sampled_requests_enabled   = true
    }
  }
}

resource "aws_wafv2_ip_set" "allowed_admins" {
  name               = "${var.project_name}-allowed-admins-${var.environment}"
  description        = "Allowed CIDRs for Keycloak admin"
  scope              = "REGIONAL"
  ip_address_version = "IPV4"
  addresses          = var.allowed_admin_cidrs
}

# Turned off for now for troubleshooting
# resource "aws_wafv2_web_acl_association" "keycloak" {
#   resource_arn = aws_lb.keycloak.arn
#   web_acl_arn  = aws_wafv2_web_acl.keycloak.arn
# }

# ECS
resource "aws_ecs_cluster" "main" {
  name = "${var.project_name}-cluster-${var.environment}"
}

resource "aws_cloudwatch_log_group" "keycloak" {
  name              = "/ecs/${var.project_name}-keycloak-${var.environment}"
  retention_in_days = 7
}

resource "aws_ecs_task_definition" "keycloak" {
  family                   = "${var.project_name}-keycloak-${var.environment}"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = 2048
  memory                   = 4096
  execution_role_arn       = aws_iam_role.ecs_task_execution_role.arn

  container_definitions = jsonencode([
    {
      name    = "keycloak"
      image   = "quay.io/keycloak/keycloak:26.1.0"
      #command = ["start-dev", "--import-realm"]
      command = ["start"]
      portMappings = [
        {
          containerPort = 8080
          hostPort      = 8080
          protocol      = "tcp"
        },
        {
          containerPort = 9000
          hostPort      = 9000
          protocol      = "tcp"
        }
      ]
      environment = [
        { name = "KC_BOOTSTRAP_ADMIN_USERNAME", value = "admin" },
        { name = "KC_BOOTSTRAP_ADMIN_PASSWORD", value = var.keycloak_admin_password },
        { name = "KC_PROXY_HEADERS", value = "xforwarded" },
        { name = "KC_HTTP_ENABLED", value = "true" },
        { name = "KC_HOSTNAME", value = var.domain_name },
        # JVM settings for 2048vCPU and 4096mem
        { name = "JAVA_OPTS", value = "-Xms1024m -Xmx1024m" },
        # run healthchecks on port 8080 per AWS standard
        { name = "KC_HTTP_ENABLED", value = "true" },
        { name = "KC_HTTP_PORT", value = "8080" },
        { name = "KC_HEALTH_ENABLED", value = "true" },
        { name = "KC_METRICS_ENABLED", value = "true" },
        { name = "KC_HTTP_MANAGEMENT_HEALTH_ENABLED", value = "false" } # false per internet advice.
      ]
      user = "root" # To be able to read /mnt/realm-export.json if mounted
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.keycloak.name
          "awslogs-region"        = "us-east-1" # Should match region
          "awslogs-stream-prefix" = "ecs"
        }
      }
    }
  ])
}

resource "aws_ecs_service" "keycloak" {
  name            = "${var.project_name}-keycloak-${var.environment}"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.keycloak.arn
  desired_count   = 1
  launch_type     = "FARGATE"
  health_check_grace_period_seconds = 300

  depends_on = [
    aws_lb_listener.keycloak_https,
    aws_lb_listener.keycloak_http
  ]

  network_configuration {
    subnets         = var.private_subnet_ids
    security_groups = [var.keycloak_tasks_sg_id]
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.keycloak.arn
    container_name   = "keycloak"
    container_port   = 8080
  }
}

# IAM Role for ECS
resource "aws_iam_role" "ecs_task_execution_role" {
  name = "${var.project_name}-ecs-task-execution-role-${var.environment}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_task_execution_role_policy" {
  role       = aws_iam_role.ecs_task_execution_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

output "keycloak_url" {
  value = "https://${var.domain_name}"
}

output "keycloak_alb_dns_name" {
  value = aws_lb.keycloak.dns_name
}
