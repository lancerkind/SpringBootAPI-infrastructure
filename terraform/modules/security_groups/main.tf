variable "vpc_id" {
  description = "VPC ID"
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

variable "keycloak_port" {
  description = "Port Keycloak is listening on"
  type        = number
  default     = 8080
}

# I believe I can git rid of the below as:
# - I could just work with the default security group that
# beanstalk provids. Though I'm unsure as I'm not a standard web app
# but a private API.
variable "beanstalk_reverse_proxy_port" {
  description = "Port Spring Boot is listening on"
  type        = number
  default     = 80
}

# sg_keycloak_alb (public)
resource "aws_security_group" "keycloak_alb" {
  name        = "${var.project_name}-keycloak-alb-sg-${var.environment}"
  description = "Security group for public Keycloak ALB"
  vpc_id      = var.vpc_id

  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-keycloak-alb-sg-${var.environment}"
  }
}

# sg_keycloak_tasks (private)
resource "aws_security_group" "keycloak_tasks" {
  name        = "${var.project_name}-keycloak-tasks-sg-${var.environment}"
  description = "Security group for private Keycloak tasks"
  vpc_id      = var.vpc_id

  ingress {
    from_port       = var.keycloak_port
    to_port         = var.keycloak_port
    protocol        = "tcp"
    security_groups = [aws_security_group.keycloak_alb.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-keycloak-tasks-sg-${var.environment}"
  }
}

# sg_vpc_link
resource "aws_security_group" "vpc_link" {
  name        = "${var.project_name}-vpc-link-sg-${var.environment}"
  description = "Security group for API Gateway VPC Link"
  vpc_id      = var.vpc_id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-vpc-link-sg-${var.environment}"
  }
}

# sg_app_lb (private)
resource "aws_security_group" "app_lb" {
  name        = "${var.project_name}-app-lb-sg-${var.environment}"
  description = "Security group for private app LB"
  vpc_id      = var.vpc_id

  ingress {
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.vpc_link.id]
  }

  ingress {
    from_port       = 443
    to_port         = 443
    protocol        = "tcp"
    security_groups = [aws_security_group.vpc_link.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-app-lb-sg-${var.environment}"
  }
}

# sg_springboot_app (private)
resource "aws_security_group" "springboot_app" {
  name        = "${var.project_name}-springboot-app-sg-${var.environment}"
  description = "Security group for private Spring Boot app"
  vpc_id      = var.vpc_id

  ingress {
    from_port       = var.beanstalk_reverse_proxy_port
    to_port         = var.beanstalk_reverse_proxy_port
    protocol        = "tcp"
    security_groups = [aws_security_group.app_lb.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-springboot-app-sg-${var.environment}"
  }
}

output "keycloak_alb_sg_id" {
  value = aws_security_group.keycloak_alb.id
}

output "keycloak_tasks_sg_id" {
  value = aws_security_group.keycloak_tasks.id
}

output "vpc_link_sg_id" {
  value = aws_security_group.vpc_link.id
}

output "app_lb_sg_id" {
  value = aws_security_group.app_lb.id
}

output "springboot_app_sg_id" {
  value = aws_security_group.springboot_app.id
}
