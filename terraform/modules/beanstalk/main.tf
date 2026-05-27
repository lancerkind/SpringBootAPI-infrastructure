terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.17.0"
    }
  }
}
variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "private_app_subnet_ids" {
  description = "Private app subnet IDs"
  type        = list(string)
}

variable "springboot_app_sg_id" {
  description = "Security group for Spring Boot app"
  type        = string
}

variable "app_lb_sg_id" {
  description = "Security group for app LB"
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

variable "app_jar_path" {
  description = "Path to the Spring Boot JAR"
  type        = string
}

variable "keycloak_issuer_uri" {
  description = "Keycloak issuer URI"
  type        = string
}

variable "api_gateway_url" {
  description = "API Gateway URL"
  type        = string
}

# S3 bucket for Beanstalk application versions
resource "aws_s3_bucket" "app_versions" {
  bucket        = "${var.project_name}-app-versions-${var.environment}"
  force_destroy = true
}

resource "aws_s3_object" "app_version" {
  bucket = aws_s3_bucket.app_versions.id
  key    = "app-${var.environment}.jar"
  source = var.app_jar_path
  etag   = filemd5(var.app_jar_path)
}

# Beanstalk Application
resource "aws_elastic_beanstalk_application" "app" {
  name        = "${var.project_name}-app-${var.environment}"
  description = "Spring Boot API Application"
}

resource "aws_elastic_beanstalk_application_version" "latest" {
  name        = "${var.project_name}-version-${var.environment}-${filemd5(var.app_jar_path)}"
  application = aws_elastic_beanstalk_application.app.name
  description = "Application version from terraform"
  bucket      = aws_s3_bucket.app_versions.id
  key         = aws_s3_object.app_version.key
}

# Beanstalk Environment
resource "aws_elastic_beanstalk_environment" "env" {
  name                = "${var.project_name}-env-${var.environment}"
  application         = aws_elastic_beanstalk_application.app.name
  solution_stack_name = "64bit Amazon Linux 2023 v4.12.0 running Corretto 25"

  depends_on = [
    aws_iam_role_policy_attachment.beanstalk_managed_updates,
    aws_iam_role_policy_attachment.beanstalk_enhanced_health,
    aws_iam_role_policy_attachment.beanstalk_web_tier
  ]

  setting {
    namespace = "aws:elasticbeanstalk:environment"
    name      = "ServiceRole"
    value     = aws_iam_role.beanstalk_service.name
  }

  setting {
    namespace = "aws:ec2:vpc"
    name      = "VPCId"
    value     = var.vpc_id
  }

  setting {
    namespace = "aws:ec2:vpc"
    name      = "Subnets"
    value     = join(",", var.private_app_subnet_ids)
  }

  setting {
    namespace = "aws:ec2:vpc"
    name      = "ELBSubnets"
    value     = join(",", var.private_app_subnet_ids)
  }

  setting {
    namespace = "aws:ec2:vpc"
    name      = "ELBScheme"
    value     = "internal"
  }

  setting {
    namespace = "aws:elasticbeanstalk:environment"
    name      = "LoadBalancerType"
    value     = "application"
  }

  # SpringBoot will work with t3.micro but it takes 12 minutes to get going and so health checks fail for a while.
  setting {
    namespace = "aws:autoscaling:launchconfiguration"
    name      = "InstanceType"
    value     = "t3.medium"
  }

  setting {
    namespace = "aws:autoscaling:launchconfiguration"
    name      = "IamInstanceProfile"
    value     = aws_iam_instance_profile.beanstalk_ec2.name
  }

  setting {
    namespace = "aws:autoscaling:launchconfiguration"
    name      = "SecurityGroups"
    value     = var.springboot_app_sg_id
  }

  setting {
    namespace = "aws:elbv2:loadbalancer"
    name      = "SecurityGroups"
    value     = var.app_lb_sg_id
  }

  # Health check related blocks
  setting {
    namespace = "aws:elasticbeanstalk:environment:process:default"
    name      = "HealthCheckPath"
    value     = "/actuator/health"
  }

  setting {
    namespace = "aws:elasticbeanstalk:application:environment"
    name      = "KEYCLOAK_ISSUER_URI"
    value     = var.keycloak_issuer_uri
  }

  setting {
    namespace = "aws:elasticbeanstalk:application:environment"
    name      = "API_GATEWAY_URL"
    value     = var.api_gateway_url
  }

  setting {
    namespace = "aws:elasticbeanstalk:application:environment"
    name      = "SERVER_PORT"
    value     = "5000"
  }

  version_label = aws_elastic_beanstalk_application_version.latest.name
}

# IAM Role for Elastic Beanstalk service
resource "aws_iam_role" "beanstalk_service" {
  name = "${var.project_name}-beanstalk-service-role-${var.environment}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "elasticbeanstalk.amazonaws.com"
        }
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "beanstalk_managed_updates" {
  role       = aws_iam_role.beanstalk_service.name
  policy_arn = "arn:aws:iam::aws:policy/AWSElasticBeanstalkManagedUpdatesCustomerRolePolicy"
}

resource "aws_iam_role_policy_attachment" "beanstalk_enhanced_health" {
  role       = aws_iam_role.beanstalk_service.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSElasticBeanstalkEnhancedHealth"
}

resource "aws_iam_role_policy_attachment" "beanstalk_web_tier" {
  role       = aws_iam_role.beanstalk_ec2.name
  policy_arn = "arn:aws:iam::aws:policy/AWSElasticBeanstalkWebTier"
}

# IAM Role for Beanstalk EC2 instances
resource "aws_iam_role" "beanstalk_ec2" {
  name = "${var.project_name}-beanstalk-ec2-role-${var.environment}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
      }
    ]
  })
}



resource "aws_iam_instance_profile" "beanstalk_ec2" {
  name = "${var.project_name}-beanstalk-ec2-profile-${var.environment}"
  role = aws_iam_role.beanstalk_ec2.name
}

# delete the below statement if seems useless
# output "beanstalk_load_balancer_arn" {
#   value = aws_elastic_beanstalk_environment.env.load_balancers[0]
# }

data "aws_lb" "beanstalk_alb" {
  arn = aws_elastic_beanstalk_environment.env.load_balancers[0]
}

# aws_alb_* names are often aliases for aws_lb_*.
data "aws_lb_listener" "beanstalk_http" {
  load_balancer_arn = data.aws_lb.beanstalk_alb.arn
  port              = 80
}

output "beanstalk_listener_arn" {
  value = data.aws_lb_listener.beanstalk_http.arn
}
