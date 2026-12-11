"""M7 security fix: hardening headers, X-Request-ID validation, no error detail on /readyz."""
import pytest

from app import main as app_main

EXPECTED = {
    "x-content-type-options": "nosniff",
    "cache-control": "no-store",
    "content-security-policy": "default-src 'none'; frame-ancestors 'none'",
    "x-frame-options": "DENY",
    "referrer-policy": "no-referrer",
    "strict-transport-security": "max-age=31536000",
    "cross-origin-resource-policy": "same-origin",
}


@pytest.mark.parametrize("path", ["/healthz", "/api/v1/me", "/does-not-exist"])
def test_security_headers_on_every_response(client, path):
    r = client.get(path)
    for name, value in EXPECTED.items():
        assert r.headers.get(name) == value, name


def test_plain_request_id_is_kept(client):
    assert client.get("/healthz", headers={"x-request-id": "abc-123_X.9"}).headers["x-request-id"] == "abc-123_X.9"


@pytest.mark.parametrize("bad", [
    "x" * 65,                                   # flooding the audit log
    'forged", "actor": "hr.admin',              # trying to inject JSON fields into log lines
    "a b",
    "../../etc",
])
def test_untrusted_request_id_is_replaced(client, bad):
    rid = client.get("/healthz", headers={"x-request-id": bad}).headers["x-request-id"]
    assert rid != bad and len(rid) == 32 and rid.isalnum()


def test_readyz_does_not_leak_error_type(client, monkeypatch):
    class Broken:
        def connect(self):
            raise RuntimeError("password authentication failed for user app")

    monkeypatch.setattr(app_main, "get_engine", lambda: Broken())
    r = client.get("/readyz")
    assert r.status_code == 503
    assert r.json() == {"status": "db-unavailable"}
    assert "RuntimeError" not in r.text and "password" not in r.text
