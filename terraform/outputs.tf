output "api_gateway_url" {
  value       = module.api_gateway.api_gateway_url
  description = "Public API Gateway base URL"
}

output "api_custom_domain_url" {
  value       = module.api_gateway.api_custom_domain_url
  description = "Public API Gateway custom domain URL"
}

output "keycloak_public_url" {
  value       = module.keycloak.keycloak_url
  description = "Public Keycloak base URL (HTTPS)"
}

output "keycloak_issuer_uri" {
  value       = "${module.keycloak.keycloak_url}/realms/agilenoir"
  description = "Keycloak issuer URI for Spring Boot/API Gateway"
}

output "keycloak_token_endpoint" {
  value       = "${module.keycloak.keycloak_url}/realms/agilenoir/protocol/openid-connect/token"
  description = "OIDC token endpoint"
}

output "keycloak_jwks_uri" {
  value       = "${module.keycloak.keycloak_url}/realms/agilenoir/protocol/openid-connect/certs"
  description = "JWKS URI used by API Gateway JWT authorizer"
}
