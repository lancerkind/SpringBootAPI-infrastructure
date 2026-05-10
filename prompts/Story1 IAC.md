# AgileNoir REST API POC — IAC Repository Spec

## Overview

This repository contains all infrastructure-as-code for the AgileNoir API (POC). It provisions AWS 
infrastructure and manages Keycloak as the identity provider. All infrastructure is created via Terraform and deployed 
with `terraform apply`.

This POC uses a **public edge, private core** pattern:
- Public entry points: API Gateway and Keycloak HTTPS endpoint
- Private core: Spring Boot runtime and Keycloak tasks in private subnets
- API Gateway reaches private backend via VPC Link
- This POC uses the domain that is managed through Route53 called podsages.com
- 
---

## Repository Structure

```
./
├── bootstrap/
│   └── main.tf                # One-time setup: creates S3 bucket for terraform state locking
├── terraform/
│   ├── main.tf                # Includes remote state backend configuration
│   ├── variables.tf
│   ├── outputs.tf
│   └── modules/
│       ├── networking/        # VPC, subnets, security groups
│       ├── keycloak/          # ECS Fargate task, ECR reference
│       ├── beanstalk/         # Elastic Beanstalk app and environment
│       └── api_gateway/       # HTTP API Gateway with JWT authorizer
├── keycloak/
│   └── realm-export.json  # Keycloak realm config (realm, client, test user)
└─backend/app.jar          # Spring Boot JAR packaged for deployment. Code is in another repo.
```

---

## Components

### 1. S3 Remote State
- Terraform state is stored remotely in S3 so it is shared across team members and CI/CD pipelines.
- Use Terraform S3 backend with `use_lockfile = true` 
- The S3 bucket is created once via a bootstrap module (`bootstrap/main.tf`) before the main Terraform is run.
- The S3 bucket must have versioning enabled.

Required Terraform version must support S3 backend `use_lockfile = true`.

Declare the required Terraform version explicitly.

**Bootstrap module:**
```hcl
# bootstrap/main.tf
# Only run this once for a new AWS account/environment to bootstrap the S3 backend.
The bootstrap module must take `terraform_state_bucket_name` as an input variable and must not hardcode the final bucket name.
        
resource "aws_s3_bucket" "terraform_state" {
  bucket = "agilenoir-terraform-state-<account-id>-<region>-<environment>"
}

resource "aws_s3_bucket_versioning" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id
  versioning_configuration {
    status = "Enabled"
  }
}
```

---

### 2. Networking (Required Architecture)

#### VPC/Subnets
- One VPC across at least 2 AZs.
- **Public subnets**:
  - Internet Gateway route
  - NAT Gateway(s)
  - Public ALB for Keycloak
- **Private app subnets**:
  - Spring Boot runtime (Elastic Beanstalk instances/targets)
  - Private load balancer for API integration target
- **Private service subnets**:
  - Keycloak ECS Fargate tasks (no public IP)

#### Route Tables
- Public route table: `0.0.0.0/0 -> Internet Gateway`
- Private route tables: `0.0.0.0/0 -> NAT Gateway`

> NAT Gateway lives in a public subnet and provides **outbound-only internet** access for resources in private subnets.

---

### 3. Keycloak (Identity Provider)
For this POC, Keycloak persistence strategy is: ephemeral/dev-mode storage accepted for disposable POC only.
For the POC, WAF is required on the public Keycloak ALB because security groups cannot restrict URL paths.

WAF behavior:
- Attach AWS WAFv2 Web ACL to the Keycloak ALB.
- Apply AWS managed rule groups, including common baseline protections.
- Apply a rate-based rule for public Keycloak traffic.
- Restrict Keycloak admin/control-plane paths to `allowed_admin_cidrs`.

Admin/control-plane paths include at minimum:
- `/admin/*`
- `/realms/master/*`

OIDC paths for the POC realm must remain publicly reachable:
- `/realms/agilenoir/.well-known/openid-configuration`
- `/realms/agilenoir/protocol/openid-connect/*`

Recommended POC policy:
- Default allow.
- Explicitly block requests to admin/control-plane paths unless the source IP is in `allowed_admin_cidrs`.
- The admin/control-plane block rule must take precedence over general allow behavior.
- Managed rules and rate limits may block malicious or abusive requests.

- Deployed on **ECS Fargate** as a service (tasks = running Keycloak containers).
- Fronted by a **public Application Load Balancer** with **ACM TLS** certificate (HTTPS).
- Protected with **AWS WAF** (managed rules + rate limiting).
- Admin access must be restricted by allowlisted CIDRs (office/VPN/CI egress).
- OIDC endpoints remain publicly reachable for token/JWKS validation.

WAF on Keycloak ALB
+ AWS managed common rules
+ rate limiting
+ block /admin/* and /realms/master/* unless source IP is allowlisted
+ keep OIDC realm endpoints public
+ block /admin/* and /realms/master/* unless source IP is allowlisted
+ keep OIDC realm endpoints public

- Pre-configured via realm export JSON at startup:
  - Realm: `agilenoir`
  - Client: `agilenoir-api`
  - Test user: `testuser` / `<test-user-password>`
- Exposes:
  - Issuer URL
  - Token endpoint
  - JWKS URI
- The container entrypoint/command must include the flag --import-realm or equivalent logic to load the file on startup.

Terraform must make the realm export available to the Keycloak container using one of these supported mechanisms:
1. Preferred for POC: build/use a custom Keycloak image containing `realm-export.json` under `/opt/keycloak/data/import/`.
2. Alternative: task startup command downloads the realm export from S3 to `/opt/keycloak/data/import/` before starting Keycloak.
3. Alternative: mount EFS containing the realm export file.

Do not assume ECS can directly mount an S3 object as a file.

---

### 4. AWS API Gateway
- HTTP API type.
- Public HTTPS endpoint for clients.
- JWT Authorizer configured with Keycloak issuer and audience.
- Uses **VPC Link** to forward requests to a **private** backend load balancer for Spring Boot. 
  - Use HTTP API private integration:
    - integration type: `HTTP_PROXY`
    - connection type: `VPC_LINK`
    - target: internal ALB listener ARN
    - route: `ANY /{proxy+}` and optionally `ANY /`
    - protected routes must use the JWT authorizer
  
**JWKS URI shape:** https://<keycloak-host>/realms/agilenoir/protocol/openid-connect/certs
**Issuer URL shape:** https://<keycloak-host>/realms/agilenoir

---

### 5. AWS Elastic Beanstalk (Spring Boot API)
The Spring Boot source code is maintained in a separate repository. This infrastructure repository expects a
prebuilt JAR artifact at `backend/app.jar`. Because Terraform runs from the `terraform/` directory, `app_jar_path` 
defaults to `../backend/app.jar`.

- Platform: Java 25.
- The app is stored in a different repository. The jar stored in this repo's "backend" directory will be uploaded 
to S3 by the Terraform.
- Hosts Spring Boot JAR in private subnets (not directly internet-exposed).
- Receives traffic only from private LB target path used by API Gateway VPC Link.
- Environment variables injected via Terraform outputs:
  - `KEYCLOAK_ISSUER_URI`
  - `API_GATEWAY_URL`

VPC Link Integration Note:
Configure the EB environment to use an Internal Application Load Balancer.
The API Gateway VPC Link must target the specific Listener ARN of this Internal ALB.
Ensure the Security Group for the EB Internal LB allows traffic from the sg_vpc_link.
Elastic Beanstalk must be configured as a load-balanced environment with an internal ALB only. 
Instances must launch in private app subnets with no public IP assignment. The internal ALB listener should 
forward to the Spring Boot app port, default `8080`, unless overridden by variable.
---

## Security Group Intent (Minimum)

- `sg_keycloak_alb` (public):
  - Inbound: `443` from `0.0.0.0/0`
  - Inbound: `80` from `0.0.0.0/0` (optional redirect only)
  - Outbound: Keycloak container port to `sg_keycloak_tasks`

- `sg_keycloak_tasks` (private):
  - Inbound: Keycloak port from `sg_keycloak_alb` only
  - Outbound: `443` via NAT as needed

- `sg_vpc_link`:
  - Outbound: backend LB listener port to `sg_app_lb`

- `sg_app_lb` (private):
  - Inbound: from `sg_vpc_link` only
  - Outbound: app port to `sg_springboot_app`

- `sg_springboot_app` (private):
  - Inbound: app port from `sg_app_lb` only
  - Outbound: `443` to required external endpoints (via NAT), including Keycloak endpoints as needed

No direct internet ingress to Spring Boot or Keycloak tasks.

---

## Traffic Matrix (Agent Acceptance Criteria)

| Source               | Destination                |           Port/Proto | Expected |
|----------------------|----------------------------|---------------------:|----------|
| Internet             | API Gateway                |              443/TCP | Allowed  |
| Internet             | Keycloak ALB               |              443/TCP | Allowed  |
| API Gateway VPC Link | Private App LB             |           80/443 TCP | Allowed  |
| Private App LB       | Spring Boot targets        | App port (e.g. 8080) | Allowed  |
| Keycloak ALB         | Keycloak tasks             |        Keycloak port | Allowed  |
| Any public source    | Spring Boot targets direct |                  Any | Denied   |
| Any public source    | Keycloak tasks direct      |                  Any | Denied   |

---

## OIDC Notes (For Agent)
- OIDC = identity layer on top of OAuth 2.0.
- API Gateway JWT authorizer validates Keycloak-issued JWTs using Keycloak JWKS.
- Issuer and audience must match Keycloak realm/client configuration.

---

## Terraform Inputs (`variables.tf`)

| Variable                      | Description                                                                                                           |
|-------------------------------|-----------------------------------------------------------------------------------------------------------------------|
| `aws_region`                  | AWS region to deploy into                                                                                             |
| `keycloak_admin_password`     | Keycloak admin password                                                                                               |
| `keycloak_test_user_password` | Test user password. Mark variable as sensitive. Value provided in .tfvars                                             |
| `allowed_admin_cidrs` | CIDR ranges allowed to access Keycloak admin/control-plane paths                                                      |
| `create_certificate` | Whether Terraform should create and validate an ACM certificate                                                       |
| `hosted_zone_id` | Route 53 hosted zone ID for DNS validation and records                                                                |
| `keycloak_domain_name` | Public DNS name for Keycloak                                                                                          |
| `certificate_arn` | Existing ACM certificate ARN used when `create_certificate = false`                                                   |
| `app_jar_path` | Path to prebuilt Spring Boot JAR; defaults to `../backend/app.jar`; Terraform must fail clearly if jar does not exist |

---

## Terraform Outputs (`outputs.tf`)

| Output | Description |
|---|---|
| `api_gateway_url` | Public API Gateway base URL |
| `keycloak_issuer_uri` | Keycloak issuer URI for Spring Boot/API Gateway |
| `keycloak_token_endpoint` | OIDC token endpoint |
| `keycloak_jwks_uri` | JWKS URI used by API Gateway JWT authorizer |
| `keycloak_public_url` | Public Keycloak base URL (HTTPS) |

---

## Deployment Steps

### First Time Only — Bootstrap Remote State
1. `cd bootstrap && terraform init && terraform apply`
2. This creates the S3 bucket terraform state will be stored in.
3. Run once per AWS account unless fully torn down.

### Every Deployment
1. `cd terraform && terraform init`
2. `terraform plan`
3. `terraform apply`
4. Provision/update networking, Keycloak, API Gateway, and Beanstalk.
5. Verify:
   - API Gateway public endpoint responds
   - Keycloak OIDC endpoints are reachable on HTTPS
   - JWT authorizer validates tokens successfully
   - Spring Boot remains non-public

## Agent Task List (Execution Plan + Done Criteria)

### Task 1 — Build base networking
**Actions**
1. Create VPC across at least 2 AZs.
2. Create public subnets and private subnets (app + service).
3. Attach Internet Gateway.
4. Create NAT Gateway in a public subnet.
5. Configure route tables:
   - Public: `0.0.0.0/0 -> IGW`
   - Private: `0.0.0.0/0 -> NAT`

**Done when**
- Private resources have outbound internet access.
- No private subnet resource has direct public ingress.

---

### Task 2 — Define security groups and enforce least privilege
**Actions**
1. Create SGs: `sg_keycloak_alb`, `sg_keycloak_tasks`, `sg_vpc_link`, `sg_app_lb`, `sg_springboot_app`.
2. Apply only required SG-to-SG access per matrix.
3. Ensure no direct inbound from internet to Spring Boot targets or Keycloak tasks.

**Done when**
- Only API Gateway and Keycloak ALB are internet-facing.
- App and Keycloak tasks are reachable only through their load balancers.

---

### Task 3 — Deploy Keycloak (ECS Fargate, private tasks, public HTTPS entry)
**Actions**
1. Deploy Keycloak ECS service/tasks in private subnets.
2. Create public ALB for Keycloak and attach ACM certificate.
3. Enable WAF on Keycloak ALB (managed rules + rate limiting).
4. Restrict admin access via allowlisted CIDRs.
5. Load realm import for `agilenoir` with configured client/user.

**Done when**
- Token and JWKS endpoints are reachable over HTTPS.
- Admin endpoint access is CIDR-restricted.
- Keycloak tasks are not directly public.

---

### Task 4 — Configure API Gateway with JWT auth + private integration
**Actions**
1. Create HTTP API Gateway.
2. Configure JWT authorizer (issuer + audience from Keycloak realm/client).
3. Create VPC Link to private backend LB.
4. Configure routes/integration to Spring Boot private endpoint.

**Done when**
- Valid Keycloak JWT is accepted.
- Invalid/expired JWT is rejected.
- Backend is invoked only via VPC Link path.

---

### Task 5 — Output contract for consumers
**Actions**
1. Expose outputs:
   - `api_gateway_url`
   - `keycloak_issuer_uri`
   - `keycloak_token_endpoint`
   - `keycloak_jwks_uri`
   - `keycloak_public_url`
2. Confirm values are consistent with deployed hostnames/paths.

**Done when**
- Consumers can run auth + API tests using outputs only.

---

### Task 6 — Guardrails and quality checks
**Actions**
1. Confirm no hardcoded secrets in code or Terraform.
2. Confirm `terraform plan` is stable after apply (idempotent).
3. Confirm public exposure is limited to API Gateway + Keycloak ALB.

**Done when**
- Security and repeatability checks pass.
- POC architecture matches “public edge, private core”.

## Agent Prompt Mode (Compact)

Implement this POC using a **public edge, private core** architecture on AWS with Terraform.

1. Build networking in 2+ AZs: public + private subnets, IGW, NAT Gateway, route tables.
2. Keep Spring Boot and Keycloak tasks private (no direct public ingress).
3. Use the AWS managed custom domain: podsages.com
4. Expose only:
   - API Gateway public HTTPS endpoint using the custom domain api.podsages.com
   - Keycloak public HTTPS endpoint (auth.podsages.com) via ALB + ACM cert
5. Put Keycloak on ECS Fargate behind ALB; enable WAF and restrict admin routes to allowlisted CIDRs.
6. Configure API Gateway HTTP API with JWT authorizer using Keycloak issuer/audience/JWKS.
7. Integrate API Gateway to private backend via VPC Link -> private LB -> Spring Boot app.
8. Create least-privilege SG rules:
   - internet -> API Gateway 443
   - internet -> Keycloak ALB 443
   - VPC Link SG -> private app LB
   - app LB SG -> Spring Boot SG
   - keycloak ALB SG -> keycloak task SG
   - deny direct public access to app/keycloak tasks
9. Inject runtime env vars for app: `KEYCLOAK_ISSUER_URI`, `API_GATEWAY_URL`.
10. Ensure no hardcoded secrets; use variables/secrets manager/env vars.
11. Output: `api_gateway_url`, `keycloak_issuer_uri`, `keycloak_token_endpoint`, `keycloak_jwks_uri`, `keycloak_public_url`.
12. Confirm idempotency (`terraform apply` stable) and architecture compliance.
 

Definition of done: public access is limited to API Gateway + Keycloak ALB, backend is private via VPC Link path, JWT auth works with Keycloak JWKS.

## Agent Acceptance Checklist (Strict Yes/No)

Mark each item `YES` only if fully satisfied.

### A) Networking
- [ ] VPC spans at least 2 AZs.
- [ ] Public subnets exist and route `0.0.0.0/0` to Internet Gateway.
- [ ] Private subnets exist for app/services.
- [ ] NAT Gateway exists in a public subnet.
- [ ] Private subnet route tables send `0.0.0.0/0` to NAT Gateway.

### B) Public Exposure Boundaries
- [ ] API Gateway is publicly reachable on HTTPS (443).
- [ ] Keycloak is publicly reachable on HTTPS (443) via ALB.
- [ ] Spring Boot runtime is **not** directly internet reachable.
- [ ] Keycloak tasks are **not** directly internet reachable.

### C) Keycloak Security
- [ ] Keycloak runs on ECS Fargate tasks in private subnets.
- [ ] Keycloak ALB uses ACM certificate (valid TLS).
- [ ] WAF is attached to Keycloak ALB.
- [ ] Keycloak admin access is restricted to allowlisted CIDRs.
- [ ] OIDC token + JWKS endpoints are reachable publicly via HTTPS.

### D) API Gateway Integration
- [ ] API Gateway type is HTTP API.
- [ ] JWT authorizer is enabled on protected routes.
- [ ] JWT authorizer issuer matches Keycloak issuer URI.
- [ ] JWT authorizer audience matches configured client audience.
- [ ] API Gateway uses VPC Link to reach private backend LB.
- [ ] No direct public integration path to Spring Boot exists.

### E) Security Groups / Traffic Rules
- [ ] `internet -> API Gateway : 443` allowed.
- [ ] `internet -> Keycloak ALB : 443` allowed.
- [ ] `VPC Link SG -> private app LB` allowed on integration port.
- [ ] `app LB SG -> Spring Boot SG` allowed on app port.
- [ ] `keycloak ALB SG -> keycloak task SG` allowed on Keycloak port.
- [ ] Direct public ingress to Spring Boot targets denied.
- [ ] Direct public ingress to Keycloak tasks denied.

### F) App Configuration / Secrets
- [ ] Spring Boot env var `KEYCLOAK_ISSUER_URI` is set.
- [ ] Spring Boot env var `API_GATEWAY_URL` is set.
- [ ] No credentials are hardcoded in Terraform or source.
- [ ] Sensitive values are provided via variables/secret store/env vars.

### G) Outputs Contract
- [ ] Output `api_gateway_url` exists and is correct.
- [ ] Output `keycloak_issuer_uri` exists and is correct.
- [ ] Output `keycloak_token_endpoint` exists and is correct.
- [ ] Output `keycloak_jwks_uri` exists and is correct.
- [ ] Output `keycloak_public_url` exists and is correct.

### H) Terraform Quality
- [ ] `terraform init` succeeds in target environment.
- [ ] `terraform plan` succeeds with expected changes.
- [ ] `terraform apply` succeeds without manual console edits.
- [ ] Re-running `terraform apply` is idempotent (no unexpected drift).

### Final Gate
- [ ] ONLY API Gateway + Keycloak ALB are public.
- [ ] Backend path is private (`API Gateway -> VPC Link -> private LB -> app`).
- [ ] JWT validation works against Keycloak JWKS.
- [ ] POC acceptance criteria are fully met.

## Keycloak Realm Export (`realm-export.json`)

The realm export pre-configures:
- Realm: `agilenoir`
- Client: `agilenoir-api` (Direct Access Grants enabled for POC token acquisition)
- Test user: `testuser`

Import the realm without the test user password, then set the test user password using the Keycloak Admin API during deployment.

---

## Notes

- All secrets must come from Terraform variables, secret manager, or environment variables.
- Do not hardcode credentials in files.
- `terraform apply` should be idempotent.
- S3 bucket name for state must be globally unique.
- Do not delete active Terraform state objects.
- POC cost optimization: one NAT Gateway is acceptable; production should use one NAT per AZ.