"""Pluggable authentication. The API trusts only signed JWTs, never identity headers.

Both modes verify the same thing (RS256 signature, issuer, audience, expiry) and read roles from the
Keycloak claim layout (realm_access.roles). Swapping dev-jwt for Keycloak in M5 is therefore a
configuration change, not a code change.
"""
from dataclasses import dataclass
from functools import lru_cache

import jwt
from fastapi import Depends, HTTPException, Request
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer

from .config import Settings, get_settings

KNOWN_ROLES = {"employee", "manager", "hr-admin"}
_bearer = HTTPBearer(auto_error=False)


@dataclass(frozen=True)
class Principal:
    username: str
    roles: frozenset[str]
    subject: str

    def has(self, role: str) -> bool:
        return role in self.roles


class AuthError(Exception):
    def __init__(self, reason: str):
        self.reason = reason


@lru_cache
def _dev_public_key(path: str) -> str:
    with open(path, encoding="utf-8") as fh:
        return fh.read()


@lru_cache
def _jwks_client(url: str) -> jwt.PyJWKClient:
    return jwt.PyJWKClient(url, cache_keys=True, lifespan=300)


def verify_token(token: str, settings: Settings) -> Principal:
    if settings.auth_mode == "dev-jwt":
        if not settings.dev_jwt_public_key_file:
            raise AuthError("dev-jwt mode without a public key")
        key = _dev_public_key(settings.dev_jwt_public_key_file)
        issuer = settings.dev_jwt_issuer
    else:  # oidc
        if not (settings.oidc_jwks_url and settings.oidc_issuer):
            raise AuthError("identity provider not configured")
        try:
            key = _jwks_client(settings.oidc_jwks_url).get_signing_key_from_jwt(token).key
        except jwt.PyJWTError as exc:
            raise AuthError(f"jwks: {exc}") from exc
        issuer = settings.oidc_issuer
    try:
        claims = jwt.decode(
            token,
            key,
            algorithms=["RS256"],  # never accept 'none' or HS256 with a public key
            audience=settings.oidc_audience,
            issuer=issuer,
            options={"require": ["exp", "iat", "iss", "aud", "sub"]},
            leeway=30,
        )
    except jwt.PyJWTError as exc:
        raise AuthError(str(exc)) from exc
    username = claims.get("preferred_username")
    if not username:
        raise AuthError("token has no preferred_username")
    roles = frozenset(r for r in claims.get("realm_access", {}).get("roles", []) if r in KNOWN_ROLES)
    return Principal(username=username, roles=roles, subject=claims["sub"])


def current_principal(
    request: Request,
    creds: HTTPAuthorizationCredentials | None = Depends(_bearer),
    settings: Settings = Depends(get_settings),
) -> Principal:
    from .audit import record_denial  # local import avoids a cycle

    if creds is None or creds.scheme.lower() != "bearer":
        record_denial(request, None, "authenticate", "missing bearer token", status=401)
        raise HTTPException(401, "authentication required", headers={"WWW-Authenticate": "Bearer"})
    try:
        principal = verify_token(creds.credentials, settings)
    except AuthError as exc:
        record_denial(request, None, "authenticate", f"invalid token: {exc.reason}", status=401)
        raise HTTPException(401, "invalid token", headers={"WWW-Authenticate": "Bearer"}) from exc
    request.state.principal = principal
    return principal
