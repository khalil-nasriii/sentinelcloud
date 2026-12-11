#!/usr/bin/env python3
"""Provision the synthetic users of realm "sentinel" (lab data, @example.com).

Realm configuration is OpenTofu (stage 40). People are data, so they are provisioned here, the way an
HR feed or SCIM would do it. Idempotent: users that exist are left alone (partialImport, SKIP).

Random passwords and TOTP seeds are written ONLY to ~/.sentinelcloud/keycloak/users.json (0600).
Needs: KEYCLOAK_URL (default http://127.0.0.1:18080, a port-forward), KEYCLOAK_USER, KEYCLOAK_PASSWORD.
"""
import base64
import json
import os
import secrets
import string
import sys
import urllib.parse
import urllib.request
from pathlib import Path

URL = os.environ.get("KEYCLOAK_URL", "http://127.0.0.1:18080")
REALM = "sentinel"
STORE = Path.home() / ".sentinelcloud" / "keycloak" / "users.json"

# username: (first, last, realm roles, groups). Usernames match the HR app's synthetic employees.
USERS = {
    "alice.employee": ("Alice", "Martin", ["employee"], []),
    "carol.employee": ("Carol", "Nguyen", ["employee"], []),
    "bob.manager": ("Bob", "Okafor", ["manager"], []),
    "dave.manager": ("Dave", "Lindqvist", ["manager"], []),
    "hr.admin": ("Harper", "Reyes", ["hr-admin"], []),
    "dana.dev": ("Dana", "Developer", [], ["developers"]),
    "sam.analyst": ("Sam", "Analyst", [], ["security-analysts"]),
    "pat.admin": ("Pat", "Platform", [], ["platform-admins"]),
}
# Self-service on the account page (/realms/sentinel/account/): see and edit one's own profile, password and
# authenticator. partialImport does not add the realm's default roles, so without these two the account console
# gets 401 from its own API. Deliberately not the whole default-roles composite: that would add offline_access.
ACCOUNT_ROLES = ["view-profile", "manage-account"]
MFA_ROLES = {"manager", "hr-admin", "security-analyst"}
MFA_GROUPS = {"security-analysts", "platform-admins"}


def password() -> str:
    # Satisfies the realm policy: upper, lower, digit, special, length >= 12.
    alphabet = string.ascii_letters + string.digits
    core = "".join(secrets.choice(alphabet) for _ in range(20))
    return core + secrets.choice(string.ascii_uppercase) + secrets.choice(string.digits) + "!" + secrets.choice(string.ascii_lowercase)


def call(method: str, path: str, token: str | None = None, data=None, form=None):
    headers = {}
    body = None
    if form is not None:
        body = urllib.parse.urlencode(form).encode()
        headers["Content-Type"] = "application/x-www-form-urlencoded"
    elif data is not None:
        body = json.dumps(data).encode()
        headers["Content-Type"] = "application/json"
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(URL + path, data=body, method=method, headers=headers)
    with urllib.request.urlopen(req, timeout=30) as r:
        raw = r.read()
        return json.loads(raw) if raw else None


def main() -> None:
    admin = call("POST", "/realms/master/protocol/openid-connect/token", form={
        "grant_type": "password", "client_id": "admin-cli",
        "username": os.environ["KEYCLOAK_USER"], "password": os.environ["KEYCLOAK_PASSWORD"]})["access_token"]

    STORE.parent.mkdir(parents=True, exist_ok=True)
    os.chmod(STORE.parent, 0o700)
    store = json.loads(STORE.read_text()) if STORE.exists() else {}

    reps = []
    for username, (first, last, roles, groups) in USERS.items():
        entry = store.get(username)
        if entry is None:
            entry = {"password": password(), "roles": roles, "groups": groups}
            if MFA_ROLES & set(roles) or MFA_GROUPS & set(groups):
                raw = "".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(20))
                # Keycloak keeps the raw secret; authenticator apps (and oathtool) take its Base32 form.
                entry["totp_secret"] = raw
                entry["totp_base32"] = base64.b32encode(raw.encode()).decode().rstrip("=")
            store[username] = entry
        creds = [{"type": "password", "value": entry["password"], "temporary": False}]
        if "totp_secret" in entry:
            creds.append({
                "type": "otp", "userLabel": "lab-seeded",
                "secretData": json.dumps({"value": entry["totp_secret"]}),
                "credentialData": json.dumps({"subType": "totp", "digits": 6, "counter": 0, "period": 30,
                                              "algorithm": "HmacSHA1"}),
            })
        reps.append({"username": username, "enabled": True, "emailVerified": True,
                     "firstName": first, "lastName": last, "email": f"{username}@example.com",
                     "realmRoles": roles, "clientRoles": {"account": ACCOUNT_ROLES},
                     "groups": [f"/{g}" for g in groups], "credentials": creds})

    # Write the secrets file before Keycloak gets the users, so a crash never leaves unknown passwords.
    fd = os.open(STORE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as fh:
        json.dump(store, fh, indent=2)
    os.chmod(STORE, 0o600)

    res = call("POST", f"/admin/realms/{REALM}/partialImport", admin,
               {"ifResourceExists": "SKIP", "users": reps})
    print(f"users: added={res.get('added')} skipped={res.get('skipped')} (secrets in {STORE}, mode 0600)")

    # Users that already existed were skipped above: give them the account roles too (adding is idempotent).
    base = f"/admin/realms/{REALM}"
    account = call("GET", f"{base}/clients?clientId=account", admin)[0]["id"]
    wanted = [r for r in call("GET", f"{base}/clients/{account}/roles", admin) if r["name"] in ACCOUNT_ROLES]
    fixed = 0
    for username in USERS:
        uid = call("GET", f"{base}/users?username={urllib.parse.quote(username)}&exact=true", admin)[0]["id"]
        have = {r["name"] for r in call("GET", f"{base}/users/{uid}/role-mappings/clients/{account}", admin)}
        missing = [r for r in wanted if r["name"] not in have]
        if missing:
            call("POST", f"{base}/users/{uid}/role-mappings/clients/{account}", admin, missing)
            fixed += 1
    print(f"account roles {'+'.join(ACCOUNT_ROLES)}: added to {fixed} existing user(s)")


if __name__ == "__main__":
    try:
        main()
    except urllib.error.HTTPError as e:
        sys.exit(f"HTTP {e.code}: {e.read().decode()[:500]}")
