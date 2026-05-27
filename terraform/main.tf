variable "terraform_state_bucket_name" {
  default = ""
}
terraform {
  required_version = ">= 1.10.0"
  backend "s3" {
    # Bucket name should be provided via -backend-config or hardcoded here after bootstrap
    bucket       = "springboot-api-poc-tf-state"
    key          = "terraform.tfstate"
    region       = "us-east-1"
    use_lockfile = true
  }
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.17"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

module "networking" {
  source       = "./modules/networking"
  project_name = var.project_name
  environment  = var.environment
}

module "security_groups" {
  source       = "./modules/security_groups"
  vpc_id       = module.networking.vpc_id
  project_name = var.project_name
  environment  = var.environment
}

module "keycloak" {
  source                  = "./modules/keycloak"
  vpc_id                  = module.networking.vpc_id
  public_subnet_ids       = module.networking.public_subnet_ids
  private_subnet_ids      = module.networking.private_service_subnet_ids
  keycloak_alb_sg_id      = module.security_groups.keycloak_alb_sg_id
  keycloak_tasks_sg_id    = module.security_groups.keycloak_tasks_sg_id
  project_name            = var.project_name
  environment             = var.environment
  domain_name             = var.keycloak_domain_name
  hosted_zone_id          = var.hosted_zone_id
  keycloak_admin_password = var.keycloak_admin_password
  allowed_admin_cidrs     = var.allowed_admin_cidrs
  create_certificate      = var.create_certificate
  certificate_arn         = var.certificate_arn
}

module "beanstalk" {
  source                 = "./modules/beanstalk"
  vpc_id                 = module.networking.vpc_id
  private_app_subnet_ids = module.networking.private_app_subnet_ids
  springboot_app_sg_id   = module.security_groups.springboot_app_sg_id
  app_lb_sg_id           = module.security_groups.app_lb_sg_id
  project_name           = var.project_name
  environment            = var.environment
  app_jar_path           = var.app_jar_path
  keycloak_issuer_uri    = "${module.keycloak.keycloak_url}/realms/agilenoir"
  api_gateway_url        = "https://${var.api_domain_name}"
}

module "api_gateway" {
  source                 = "./modules/api_gateway"
  vpc_id                 = module.networking.vpc_id
  private_subnet_ids     = module.networking.private_app_subnet_ids
  vpc_link_sg_id         = module.security_groups.vpc_link_sg_id
  beanstalk_listener_arn = module.beanstalk.beanstalk_listener_arn
  project_name           = var.project_name
  environment            = var.environment
  keycloak_issuer_uri    = "${module.keycloak.keycloak_url}/realms/agilenoir"
  api_domain_name        = var.api_domain_name
  hosted_zone_id         = var.hosted_zone_id
  create_certificate     = var.create_certificate
  certificate_arn         = var.certificate_arn
}
