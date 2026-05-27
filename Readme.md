# AgileNoir REST API POC — Infrastructure

This repository contains the Infrastructure-as-Code (IaC) for the AgileNoir API Proof of Concept (POC). It provisions a secure, scalable AWS environment using Terraform, following a **"public edge, private core"** architectural pattern.

## Architecture Overview

The infrastructure is designed to minimize the attack surface by keeping the application logic and identity provider tasks in private subnets, exposing only managed entry points to the public internet.

- **Public Edge**: 
    - **AWS API Gateway (HTTP API)**: The entry point for all API requests, secured with a JWT Authorizer.
    - **Application Load Balancer (ALB)**: Fronts the Keycloak identity provider, protected by AWS WAF.
- **Private Core**:
    - **Spring Boot API**: Runs on AWS Elastic Beanstalk within private app subnets.
    - **Keycloak**: Deployed on AWS ECS Fargate within private service subnets.
- **Connectivity**:
    - **VPC Link**: Enables API Gateway to securely communicate with the private backend ALB.
    - **NAT Gateway**: Provides outbound internet access for private resources (e.g., for downloading updates or communicating with external OIDC providers).

## Repository Structure

```text
.
├── bootstrap/            # One-time setup for Terraform remote state (S3/DynamoDB)
├── terraform/            # Main Terraform configuration
│   ├── modules/          # Reusable infrastructure modules
│   │   ├── api_gateway/  # HTTP API Gateway, VPC Link, JWT Authorizer
│   │   ├── beanstalk/    # Elastic Beanstalk Environment & Application
│   │   ├── keycloak/     # ECS Fargate, ALB, WAF, ACM
│   │   ├── networking/   # VPC, Subnets, NAT Gateway, Route Tables
│   │   └── security_groups/ # Fine-grained security group definitions
│   ├── main.tf           # Main entry point for Terraform
│   ├── variables.tf      # Global variables
│   └── outputs.tf        # Key infrastructure endpoints and IDs
├── keycloak/             # Keycloak configuration and realm exports
└── backend/              # Placeholder for the Spring Boot JAR artifact (app.jar)
```

## Prerequisites

- **Terraform**: version `>= 1.10.0`
- **AWS CLI**: Configured with appropriate credentials.
- **Domain**: A Route53 Hosted Zone for `podsages.com` (as specified in the POC).
- **App Artifact**: A pre-built Spring Boot JAR located at `backend/app.jar`.

## Deployment Guide

### 1. Bootstrap Remote State (First Time Only)

Before running the main infrastructure, you must create the S3 bucket used for storing the Terraform state.

```bash
cd bootstrap
terraform init
terraform apply
```
*Note: Note the bucket name created; you may need to provide it during the main `terraform init`.*

### 2. Required Variables

Ensure you provide the following variables (via a `.tfvars` file or environment variables--Don't check your secrets
in the .tfvars into source control!):

- `keycloak_admin_password`: Admin password for the Keycloak console.
- `keycloak_test_user_password`: Password for the pre-configured test user.
- `allowed_admin_cidrs`: A list of CIDR blocks allowed to access the Keycloak admin console (e.g., `["1.2.3.4/32"]`).
- `hosted_zone_id`: The ID of your Route53 hosted zone.

If you want to go deep on how the above are used see [API Security Explaination](API Security Explaination.md).


### 3. Main Infrastructure Deployment
This plan is a little janky as there are some circular dependencies yet to be worked it.  So do the following 
knowing it will error at the end.

#### run main plan
```bash
cd ../terraform
terraform init -backend-config="bucket=<YOUR_BOOTSTRAP_BUCKET_NAME>"
terraform plan
terraform apply
```
It will error with the following because I've yet to work out how to get keycloak configured in the plan:
```
 Error: creating API Gateway v2 Authorizer (keycloak-authorizer): operation error ApiGatewayV2: CreateAuthorizer, https response error StatusCode: 400, RequestID: a43ebed3-2fdd-4874-b066-4ab91414b285, BadRequestException: Caught exception when connecting to https://auth.podluminary.com/realms/agilenoir/.well-known/openid-configuration for issuer https://auth.podluminary.com/realms/agilenoir. Please try again later. Error: Invalid issuer: https://auth.podluminary.com/realms/agilenoir. Issuer must have a valid discovery endpoint ended with '/.well-known/openid-configuration'
│ 
│   with module.api_gateway.aws_apigatewayv2_authorizer.keycloak,
│   on modules/api_gateway/main.tf line 149, in resource "aws_apigatewayv2_authorizer" "keycloak":
│  149: resource "aws_apigatewayv2_authorizer" "keycloak" {
```
#### Configure Keycloak
Log into keycloak's admin console (usually auth.<something or another>.com), click on the realm selecter beneath the 
hamburger menu, click creat realm, and upload and import the realm configuration from `terraform/modules/keycloak/realm.json`.  
This will create the realm and client configuration needed for the API Gateway authorizer.

You can use a curl to see if the url is now being served so that the api gateway can use it.
*Note* you'll need to change the urls for your domain as I'm using "podluminary.com".
Use whatever domain you put into your tfvars file.

```bash
curl -i https://auth.podluminary.com/realms/agilenoir/.well-known/openid-configuration
```

#### Run the rest of the plan
The module that failed would be the api_gateway module.  You could run that one module or run it all like the following.

```bash
terrform apply
```
And this time there should be no errors.

## Operating the Infrastructure

### Accessing Endpoints

After a successful apply, Terraform will output the following URLs:

- **API Gateway**: `https://api.podsages.com` (Main API entry point)
- **Keycloak Issuer**: `https://auth.podsages.com/realms/agilenoir`
- **Keycloak Admin Console**: `https://auth.podsages.com/admin` (Access restricted by WAF/CIDR)

### Security Features

- **WAF Protection**: Keycloak is protected by AWS WAF managed rules and rate limiting.
- **Admin Restriction**: The `/admin` and `/realms/master` paths in Keycloak are blocked for any IP not in the `allowed_admin_cidrs` list.
- **JWT Authorization**: API Gateway validates all incoming requests against Keycloak's OIDC endpoints.

## Troubleshooting Guide

### Keycloak Admin Console "403 Forbidden"
- **Cause**: Your current IP address is not in the `allowed_admin_cidrs` variable, or the WAF is blocking the request.
- **Solution**: Check your public IP and ensure it's added to the `allowed_admin_cidrs` list in Terraform. Re-apply the configuration.

### API Gateway "401 Unauthorized" or "403 Forbidden"
- **Cause**: The JWT token is missing, expired, or issued by an untrusted provider.
- **Solution**: 
    - Ensure you are sending a valid `Authorization: Bearer <token>` header.
    - Verify the token was issued by `https://auth.podsages.com/realms/agilenoir`.
    - Check if the `audience` in the token matches the expected client ID (`agilenoir-api`).

### Browser gets 502 "Bad Gateway" when visiting Keycloak admin console
- **Cause**: If health checks fail for Keycloak, ECS will restart the container and so your session gets interrupted.
- **Solution**:
  - Check that container has enough resources to respond in a timely manner.
  - Check connectivity between internet gateway and keycloak.

### API Gateway "503 Service Unavailable" or "504 Gateway Timeout"
- **Cause**: API Gateway cannot reach the backend Spring Boot app via the VPC Link, or the app is down.
- **Solution**:
    - Check the Elastic Beanstalk environment health in the AWS Console.
    - Verify that the Spring Boot app is listening on the correct port (default `8080`).
    - Ensure the Security Groups allow traffic from the `sg_vpc_link` to the `sg_app_lb`.

### Terraform Backend Locking Issues
- **Cause**: A previous Terraform run was interrupted, leaving a lock in the S3 bucket/DynamoDB.
- **Solution**: If you are sure no other process is running, use `terraform force-unlock <LOCK_ID>`.

### Elastic Beanstalk Deployment Failures
- **Cause**: The `backend/app.jar` is missing or corrupted.
- **Solution**: Ensure the JAR file exists at the correct path and is a valid executable JAR for Java 25. Check EB logs via the AWS CLI or Console.
 

# WIP
## I couldn't get keycloak health check interface on port 8080 so I have just changed the terraform plan to use port
9000 instead. I did this by opening the security group in front of keycloak. I didn't creat an internet ingress so I still
will not be able to hit it from the internet, but the ALB should be able to hit it.
experiment and see if passes healthchecks: this worked!!!
## Next steps:
- get SpringBoot health check to pass: I just updated the terraform plan as AI advised a few more changes to the beanstalk 
plan. I ran terraform apply. Look and see if it worked.   <XXXXX Here

- turn WAF back on
- cut in half the size of the ECS container host.
- experiment with terraform destroy and see if I can re-create everything.