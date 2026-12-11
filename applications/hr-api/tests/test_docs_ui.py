"""Self-hosted Swagger UI: works under a CSP without third-party hosts, and production does not serve it."""
import re

from fastapi import FastAPI
from fastapi.testclient import TestClient

from app.docs_ui import DOCS_CSP, register_docs
from tests.test_security_headers import EXPECTED


def test_docs_page_uses_only_local_files(client):
    r = client.get("/docs")
    assert r.status_code == 200 and r.headers["content-type"].startswith("text/html")
    assert "http://" not in r.text and "https://" not in r.text      # no CDN, no third-party host
    assert re.search(r"<script>[^<]", r.text) is None                 # no inline script
    assert r.headers["content-security-policy"] == DOCS_CSP
    for src in re.findall(r'(?:src|href)="([^"]+)"', r.text):
        assert client.get(src).status_code == 200, src


def test_docs_csp_is_strict():
    assert "'unsafe-inline'" not in DOCS_CSP and "'unsafe-eval'" not in DOCS_CSP and "*" not in DOCS_CSP
    assert "default-src 'none'" in DOCS_CSP and "frame-ancestors 'none'" in DOCS_CSP


def test_static_files_get_docs_csp_and_hardening_headers(client):
    r = client.get("/docs/static/swagger-ui-bundle.js")
    assert r.status_code == 200
    assert r.headers["content-security-policy"] == DOCS_CSP
    for name in ("x-content-type-options", "x-frame-options", "cross-origin-resource-policy"):
        assert r.headers[name] == EXPECTED[name]


def test_other_paths_keep_the_api_policy(client):
    for path in ("/openapi.json", "/docsx", "/docs-static/x.js", "/api/v1/me"):
        r = client.get(path, follow_redirects=False)
        assert r.headers["content-security-policy"] == EXPECTED["content-security-policy"], path


def test_no_path_traversal_out_of_static(client):
    # httpx normalises a literal "../", so the traversal is sent encoded, as an attacker would.
    for path in ("/docs/static/%2e%2e/main.py", "/docs/static/..%2fmain.py",
                 "/docs/static/%2e%2e%2f%2e%2e%2fapp/config.py"):
        r = client.get(path)
        assert r.status_code == 404, path


def test_disabled_registers_nothing():
    app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
    register_docs(app, enabled=False)
    with TestClient(app) as c:
        for path in ("/docs", "/docs/static/swagger-ui-bundle.js", "/openapi.json"):
            assert c.get(path).status_code == 404, path
