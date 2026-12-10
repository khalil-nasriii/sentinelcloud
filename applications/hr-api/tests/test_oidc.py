"""OIDC mode, as deployed: RS256 tokens verified against a (mocked) Keycloak JWKS endpoint."""
import base64
import hashlib
import hmac
import json
import time
import uuid

import jwt
import pytest
from cryptography.hazmat.primitives.asymmetric import rsa
from fastapi.testclient import TestClient

ISSUER = "https://auth.localhost:8443/realms/sentinel"
JWKS_URL = "http://keycloak.identity.svc:8080/realms/sentinel/protocol/openid-connect/certs"


def _key():
    return rsa.generate_private_key(public_exponent=65537, key_size=2048)


@pytest.fixture(scope="module")
def idp():
    """A fake identity provider: two published signing keys (rotation), one key it never published."""
    keys = {"kid-current": _key(), "kid-previous": _key()}
    jwks = {"keys": []}
    for kid, k in keys.items():
        jwk = json.loads(jwt.algorithms.RSAAlgorithm.to_jwk(k.public_key()))
        jwks["keys"].append({**jwk, "kid": kid, "use": "sig", "alg": "RS256"})
    return {"keys": keys, "jwks": jwks, "rogue": _key()}


@pytest.fixture()
def oidc_client(idp, monkeypatch):
    monkeypatch.setenv("HR_ENV", "test")
    monkeypatch.setenv("HR_AUTH_MODE", "oidc")
    monkeypatch.setenv("HR_OIDC_ISSUER", ISSUER)
    monkeypatch.setenv("HR_OIDC_JWKS_URL", JWKS_URL)
    monkeypatch.setenv("HR_DATABASE_URL", "sqlite+pysqlite:///:memory:")
    fetched = []

    def fake_fetch(self):
        fetched.append(self.uri)
        return idp["jwks"]
    monkeypatch.setattr(jwt.PyJWKClient, "fetch_data", fake_fetch)
    from app import auth, config
    config.get_settings.cache_clear()
    auth._jwks_client.cache_clear()
    from app.db import Base, get_engine
    from app.main import create_app
    from app.seed import seed
    app = create_app()
    Base.metadata.create_all(get_engine())
    seed()
    with TestClient(app) as c:
        c.fetched = fetched
        yield c


def keycloak_token(key, username, roles, *, kid="kid-current", iss=ISSUER, aud=("hr-api", "account"),
                   ttl=300, alg="RS256", drop=()):
    now = int(time.time())
    claims = {"iss": iss, "aud": list(aud), "azp": "hr-web", "sub": str(uuid.uuid4()), "typ": "Bearer",
              "preferred_username": username, "realm_access": {"roles": list(roles)},
              "iat": now, "exp": now + ttl, "jti": uuid.uuid4().hex}
    for c in drop:
        claims.pop(c)
    return jwt.encode(claims, key, algorithm=alg, headers={"kid": kid})


def _raw_claims():
    now = int(time.time())
    return {"iss": ISSUER, "aud": "hr-api", "sub": "x", "preferred_username": "hr.admin",
            "realm_access": {"roles": ["hr-admin"]}, "iat": now, "exp": now + 300}


def _hs256_forged(rsa_key):
    """Built by hand (PyJWT refuses to do it): HMAC-SHA256 keyed with the published public key PEM."""
    from cryptography.hazmat.primitives import serialization

    def b64(b: bytes) -> str:
        return base64.urlsafe_b64encode(b).rstrip(b"=").decode()
    pem = rsa_key.public_key().public_bytes(serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo)
    signing_input = b64(json.dumps({"alg": "HS256", "typ": "JWT", "kid": "kid-current"}).encode()) + "." + \
        b64(json.dumps(_raw_claims()).encode())
    return signing_input + "." + b64(hmac.new(pem, signing_input.encode(), hashlib.sha256).digest())


def hdr(tok):
    return {"Authorization": f"Bearer {tok}"}


def test_keycloak_token_accepted_and_roles_mapped(oidc_client, idp):
    k = idp["keys"]["kid-current"]
    tok = keycloak_token(k, "hr.admin", ["hr-admin", "employee", "mfa-required"])
    r = oidc_client.get("/api/v1/admin/audit-log", headers=hdr(tok))
    assert r.status_code == 200
    assert oidc_client.fetched == [JWKS_URL]  # keys come from the in-cluster JWKS URL


def test_employee_forbidden_on_admin_endpoint(oidc_client, idp):
    k = idp["keys"]["kid-current"]
    tok = keycloak_token(k, "alice.employee", ["employee", "default-roles-sentinel", "offline_access"])
    assert oidc_client.get("/api/v1/me", headers=hdr(tok)).status_code == 200
    assert oidc_client.get("/api/v1/admin/audit-log", headers=hdr(tok)).status_code == 403


def test_previous_signing_key_still_valid(oidc_client, idp):
    tok = keycloak_token(idp["keys"]["kid-previous"], "alice.employee", ["employee"], kid="kid-previous")
    assert oidc_client.get("/api/v1/me", headers=hdr(tok)).status_code == 200


@pytest.mark.parametrize("case", ["wrong-issuer", "wrong-audience", "expired", "unknown-kid",
                                  "rogue-key-known-kid", "no-username", "no-exp", "alg-none", "hs256-confusion"])
def test_rejected_tokens(oidc_client, idp, case):
    k = idp["keys"]["kid-current"]
    tok = {
        "wrong-issuer": lambda: keycloak_token(k, "hr.admin", ["hr-admin"], iss="https://evil.example/realms/sentinel"),
        "wrong-audience": lambda: keycloak_token(k, "hr.admin", ["hr-admin"], aud=("account",)),
        "expired": lambda: keycloak_token(k, "hr.admin", ["hr-admin"], ttl=-120),
        "unknown-kid": lambda: keycloak_token(idp["rogue"], "hr.admin", ["hr-admin"], kid="kid-unknown"),
        "rogue-key-known-kid": lambda: keycloak_token(idp["rogue"], "hr.admin", ["hr-admin"]),
        "no-username": lambda: keycloak_token(k, "hr.admin", ["hr-admin"], drop=("preferred_username",)),
        "no-exp": lambda: keycloak_token(k, "hr.admin", ["hr-admin"], drop=("exp",)),
        "alg-none": lambda: jwt.encode(_raw_claims(), None, algorithm="none", headers={"kid": "kid-current"}),
        # Classic confusion attack: HS256 "signed" with public key material as the shared secret.
        "hs256-confusion": lambda: _hs256_forged(idp["keys"]["kid-current"]),
    }[case]()
    assert oidc_client.get("/api/v1/admin/audit-log", headers=hdr(tok)).status_code == 401


def test_unknown_roles_are_ignored(oidc_client, idp):
    k = idp["keys"]["kid-current"]
    tok = keycloak_token(k, "alice.employee", ["superuser", "security-analyst"])  # no HR role at all
    assert oidc_client.get("/api/v1/me", headers=hdr(tok)).status_code == 403


def test_database_url_file_is_read_per_connection(tmp_path, monkeypatch):
    """Vault rotates credentials by rewriting the file: a new connection must use the new content."""
    from app import db
    f = tmp_path / "db"
    seen = []
    monkeypatch.setattr(db.psycopg, "connect", lambda dsn: seen.append(dsn) or object())
    connect = db.file_creator(str(f))
    f.write_text("postgresql://v-hr-api-AAA:pw1@hr-db-rw:5432/app?sslmode=require\n")
    connect()
    f.write_text("postgresql://v-hr-api-BBB:pw2@hr-db-rw:5432/app?sslmode=require\n")
    connect()
    assert [s.split("@")[0].split("//")[1].split(":")[0] for s in seen] == ["v-hr-api-AAA", "v-hr-api-BBB"]
