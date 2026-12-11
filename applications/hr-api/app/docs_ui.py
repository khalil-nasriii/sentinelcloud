"""Interactive API page (Swagger UI) for non-production environments.

FastAPI's built-in /docs page loads Swagger UI from cdn.jsdelivr.net and starts it with an inline script; the
app's Content-Security-Policy (default-src 'none') blocks both, so the page rendered blank. Here the Swagger UI
files are shipped inside the image (app/static/swagger-ui, see README there) and started from a static file, so
the page needs no third-party host and no inline script. Only /docs and /docs/static/* get a relaxed policy that
allows this app's own scripts, styles and API calls; every other response keeps the strict API policy.
Production registers none of this: /docs, /docs/static/* and /openapi.json stay 404 there.
"""
from pathlib import Path

from fastapi import FastAPI
from fastapi.responses import HTMLResponse
from fastapi.staticfiles import StaticFiles

STATIC_DIR = Path(__file__).parent / "static" / "swagger-ui"
DOCS_PATH = "/docs"
STATIC_PATH = "/docs/static"
DOCS_CSP = ("default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; "
            "connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")

_PAGE = """<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{title} - API docs</title>
  <link rel="stylesheet" href="{static}/swagger-ui.css">
</head>
<body>
  <div id="swagger-ui"></div>
  <script src="{static}/swagger-ui-bundle.js"></script>
  <script src="{static}/swagger-init.js"></script>
</body>
</html>
"""


def is_docs_path(path: str) -> bool:
    return path == DOCS_PATH or path.startswith(STATIC_PATH + "/")


def register_docs(app: FastAPI, enabled: bool) -> None:
    if not enabled:
        return
    page = _PAGE.format(title=app.title, static=STATIC_PATH)

    @app.get(DOCS_PATH, include_in_schema=False)
    def docs() -> HTMLResponse:
        return HTMLResponse(page)

    app.mount(STATIC_PATH, StaticFiles(directory=STATIC_DIR), name="docs-static")
