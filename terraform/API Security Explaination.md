# URIs resulting from terraform plan
Here is a breakdown of those URIs in the context of Spring Boot and Keycloak.

## The Big Picture
In a secure Spring Boot application, you generally don't want to handle passwords or user data yourself. Instead, you delegate that to an Identity Provider (IdP) like Keycloak.

When a user tries to access your API, your Spring Boot app needs to:
1. Trust the user's login token (JWT).
2. Validate that the token was actually signed by Keycloak (not a hacker).
3. Know who the user is and what they are allowed to do.

These URIs are the "map" your Spring Boot app uses to do that.

---

1. keycloak_issuer_uri
   https://auth.podluminary.com/realms/agilenoir

•   What it is: This is the Issuer Identifier. It is a unique string that identifies who issued the token.
•   Why you care:

    *   Trust Anchor: When your Spring Boot app receives a token, it checks the iss (issuer) claim inside the token. It must match this URI exactly. If it doesn't, the token is rejected immediately.
    *   Discovery: This is the base URL used to find other configuration details (like the JWKS URI) automatically.
•   Spring Boot Config: Usually set as spring.security.oauth2.resourceserver.jwt.issuer-uri.

2. keycloak_jwks_uri
   https://auth.podluminary.com/realms/agilenoir/protocol/openid-connect/certs

•   What it is: This is the JSON Web Key Set (JWKS) endpoint. It contains the public keys used to sign tokens.
•   Why you care:

       Validation: Tokens are signed with a private key (kept secret by Keycloak). Your Spring Boot app uses the public* key from this endpoint to verify the signature.
    *   Security: This ensures the token hasn't been tampered with. If someone changes the user's role in the token, the signature will break, and your app will reject it.
    *   Key Rotation: Keycloak may rotate keys. This endpoint always provides the current valid keys.
•   Spring Boot Config: Spring Boot usually fetches this automatically if you provide the issuer-uri, but you can override it here if needed.

3. keycloak_public_url
   https://auth.podluminary.com

•   What it is: The base domain of your Keycloak server.
•   Why you care:

    *   Redirects: If you are using Authorization Code Flow (where users log in via a browser), Keycloak will redirect the user's browser back to your Spring Boot app. This URL is used to construct those redirect URIs.
    *   Admin Console: This is where you log in to manage users, clients, and realms.
    *   CORS: You may need to add this to your Spring Boot's CORS (Cross-Origin Resource Sharing) configuration if your frontend is hosted elsewhere.

4. keycloak_token_endpoint
   https://auth.podluminary.com/realms/agilenoir/protocol/openid-connect/token

•   What it is: The URL where you exchange credentials for tokens.
•   Why you care:

       Machine-to-Machine Auth: If your Spring Boot app needs to call another* API on behalf of itself (not a user), it uses this endpoint to get an access token using a client_id and client_secret.
    *   User Login (Indirectly): In some flows, the frontend sends credentials here, but in standard Spring Boot OAuth2 Resource Server setups, you usually don't call this directly. Instead, Spring Boot validates tokens it receives.
•   Spring Boot Config: You typically don't configure this directly in a Resource Server. It's more relevant if you are building an OAuth2 Client (where your app logs in users).

---

## How They Work Together in Spring Boot

Here’s a typical flow:

1. User logs in via Keycloak (using keycloak_public_url).
2. Keycloak sends a JWT token to your Spring Boot API.
3. Spring Boot checks the iss claim in the token against keycloak_issuer_uri. ✅ Match.
4. Spring Boot fetches the public keys from keycloak_jwks_uri.
5. Spring Boot uses the public key to verify the token's signature. ✅ Valid.
6. Spring Boot extracts the user's roles/permissions from the token and allows/denies access.

## Quick Spring Boot Configuration Example

spring:
security:
oauth2:
resourceserver:
jwt:
issuer-uri: https://auth.podluminary.com/realms/agilenoir
### Spring Boot will automatically fetch the JWKS URI from the issuer

Key Takeaway for You
•   Issuer URI = "Who issued this?"
•   JWKS URI = "Here are the keys to verify the signature."
•   Public URL = "Where is the Keycloak server?"
•   Token Endpoint = "Where do we get tokens (for machine auth)."

For a standard secure API, you mostly need the Issuer URI and JWKS URI 
(which Spring Boot gets automatically from the issuer). 
The Public URL is important for redirects and CORS. The Token Endpoint will be useful for machine-to-machine 
authentication which will be necessary for our automated API tests.