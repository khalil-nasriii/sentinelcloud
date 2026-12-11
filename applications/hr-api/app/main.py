import logging
import re
import time
import uuid

from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest
from sqlalchemy import text

from .api import router
from .config import get_settings
from .db import get_engine, init_engine
from .docs_ui import DOCS_CSP, is_docs_path, register_docs
from .logging_setup import configure_logging

log = logging.getLogger("hr.http")

HTTP_REQUESTS = Counter("hr_http_requests_total", "HTTP requests", ["method", "route", "status"])
HTTP_LATENCY = Histogram("hr_http_request_duration_seconds", "HTTP latency", ["method", "route"])

# M7 security fix. A client-supplied X-Request-ID was echoed into every log line and response unchecked:
# anyone could forge or flood audit-log fields. Only a short, plain ID is accepted now; anything else is replaced.
_REQUEST_ID = re.compile(r"[A-Za-z0-9._-]{1,64}")
# Hardening headers for a JSON API: nothing may be rendered, framed or loaded from its responses.
SECURITY_HEADERS = {
    "x-content-type-options": "nosniff",
    "cache-control": "no-store",
    "content-security-policy": "default-src 'none'; frame-ancestors 'none'",
    "x-frame-options": "DENY",
    "referrer-policy": "no-referrer",
    "strict-transport-security": "max-age=31536000",
    "cross-origin-resource-policy": "same-origin",
}


def create_app() -> FastAPI:
    settings = get_settings()
    configure_logging(settings.log_level)
    init_engine(settings.database_url, settings.database_url_file)
    if settings.seed_on_start:
        from .seed import seed
        seed()

    docs_enabled = settings.env != "production"
    # FastAPI's own /docs is off everywhere: it loads Swagger UI from a CDN. docs_ui serves a self-hosted copy.
    app = FastAPI(title="SentinelCloud HR API", version="0.5.2", docs_url=None, redoc_url=None,
                  openapi_url="/openapi.json" if docs_enabled else None)
    app.include_router(router)
    register_docs(app, docs_enabled)

    @app.middleware("http")
    async def observe(request: Request, call_next):
        rid = request.headers.get("x-request-id", "")
        if not _REQUEST_ID.fullmatch(rid):
            rid = uuid.uuid4().hex
        request.state.request_id = rid
        start = time.perf_counter()
        try:
            response = await call_next(request)
        except Exception:
            log.exception("unhandled error", extra={"fields": {"request_id": rid, "path": request.url.path}})
            response = JSONResponse({"detail": "internal error"}, status_code=500)
        route = getattr(request.scope.get("route"), "path", "unmatched")
        elapsed = time.perf_counter() - start
        HTTP_REQUESTS.labels(request.method, route, str(response.status_code)).inc()
        HTTP_LATENCY.labels(request.method, route).observe(elapsed)
        response.headers["x-request-id"] = rid
        response.headers.update(SECURITY_HEADERS)
        if docs_enabled and is_docs_path(request.url.path):
            response.headers["content-security-policy"] = DOCS_CSP
        if route not in ("/healthz", "/readyz", "/metrics"):
            principal = getattr(request.state, "principal", None)
            log.info("request", extra={"fields": {
                "request_id": rid, "method": request.method, "route": route, "status": response.status_code,
                "duration_ms": round(elapsed * 1000, 1), "user": principal.username if principal else None}})
        return response

    @app.get("/healthz", include_in_schema=False)
    def healthz():
        return {"status": "ok"}

    @app.get("/readyz", include_in_schema=False)
    def readyz():
        try:
            with get_engine().connect() as conn:
                conn.execute(text("SELECT 1"))
        except Exception as exc:  # noqa: BLE001
            # The exception type stays in the log; the unauthenticated probe endpoint no longer reveals it.
            log.warning("readiness: database unavailable", extra={"fields": {"error": type(exc).__name__}})
            return JSONResponse({"status": "db-unavailable"}, status_code=503)
        return {"status": "ready"}

    @app.get("/metrics", include_in_schema=False)
    def metrics():
        return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)

    return app
