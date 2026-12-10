"""DEVELOPMENT ONLY: create a dev-issuer key pair and mint test JWTs.

The private key lives outside the repository (default ~/.sentinelcloud/dev-issuer/). Only the public key
is given to the cluster. This tool is not copied into the container image. Keycloak replaces it in M5.

  python -m tools.dev_token init
  python -m tools.dev_token mint alice.employee employee
  python -m tools.dev_token mint hr.admin hr-admin --ttl 600
"""
import argparse
import os
import sys
import time
import uuid
from pathlib import Path

import jwt
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import rsa

DEFAULT_DIR = Path(os.environ.get("SENTINEL_DEV_ISSUER_DIR", Path.home() / ".sentinelcloud" / "dev-issuer"))
ISSUER = "https://dev-issuer.sentinelcloud.local"


def generate_keypair() -> tuple[bytes, bytes]:
    key = rsa.generate_private_key(public_exponent=65537, key_size=3072)
    priv = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                             serialization.NoEncryption())
    pub = key.public_key().public_bytes(serialization.Encoding.PEM,
                                        serialization.PublicFormat.SubjectPublicKeyInfo)
    return priv, pub


def mint(private_pem: bytes, username: str, roles: list[str], ttl: int = 900,
         audience: str = "hr-api", issuer: str = ISSUER) -> str:
    now = int(time.time())
    claims = {"iss": issuer, "aud": audience, "sub": str(uuid.uuid5(uuid.NAMESPACE_DNS, username)),
              "preferred_username": username, "realm_access": {"roles": roles},
              "iat": now, "nbf": now, "exp": now + ttl, "jti": uuid.uuid4().hex}
    return jwt.encode(claims, private_pem, algorithm="RS256")


def main() -> None:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("init")
    m = sub.add_parser("mint")
    m.add_argument("username")
    m.add_argument("roles", nargs="+")
    m.add_argument("--ttl", type=int, default=900)
    args = ap.parse_args()
    priv_path, pub_path = DEFAULT_DIR / "private.pem", DEFAULT_DIR / "public.pem"
    if args.cmd == "init":
        if priv_path.exists():
            print(f"exists: {priv_path}", file=sys.stderr)
            return
        DEFAULT_DIR.mkdir(parents=True, exist_ok=True)
        os.chmod(DEFAULT_DIR, 0o700)
        priv, pub = generate_keypair()
        priv_path.write_bytes(priv)
        os.chmod(priv_path, 0o600)
        pub_path.write_bytes(pub)
        print(f"created {priv_path} (0600) and {pub_path}", file=sys.stderr)
    else:
        print(mint(priv_path.read_bytes(), args.username, args.roles, args.ttl))


if __name__ == "__main__":
    main()
