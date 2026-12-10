# Structured authentication for kube-apiserver (GA since Kubernetes 1.34). Rendered by
# scripts/apiserver-config.sh into ~/.sentinelcloud/apiserver/ and mounted into the server node.
# The API server re-reads this file when it changes, so the lab CA can be added after cert-manager
# has created it, without restarting anything.
#
# Two URLs, on purpose:
#   url           what tokens carry as "iss" (browser-facing, https://localhost:8443). Inside the server
#                 node "localhost:8443" is the node itself, so it cannot be used to fetch keys.
#   discoveryURL  where the API server fetches the OpenID configuration and keys: the host alias
#                 auth.sentinel.internal -> pinned ClusterIP of Traefik (10.43.0.250:443). Keycloak
#                 answers back-channel requests with URLs for the host it was asked on.
apiVersion: apiserver.config.k8s.io/v1
kind: AuthenticationConfiguration
jwt:
  - issuer:
      url: https://localhost:8443/realms/sentinel
      discoveryURL: https://auth.sentinel.internal/realms/sentinel/.well-known/openid-configuration
      audiences: [kubernetes]                    # Keycloak client "kubernetes" adds this audience
      audienceMatchPolicy: MatchAny
__CA_BLOCK__
    claimMappings:
      username:
        claim: preferred_username
        prefix: "oidc:"                          # oidc:dana.dev can never collide with a certificate user
      groups:
        claim: groups
        prefix: "sentinel:"                      # Keycloak group "developers" -> RBAC group sentinel:developers
    claimValidationRules:
      - expression: "claims.azp == 'kubernetes'"
        message: only tokens issued to the kubernetes client are accepted
    userValidationRules:
      - expression: "!user.username.startsWith('system:')"
        message: the system prefix is reserved
      - expression: "user.groups.all(g, !g.startsWith('system:'))"
        message: system groups cannot be claimed by a token
