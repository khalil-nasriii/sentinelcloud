import logging
import time
import uuid

from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest
from sqlalchemy import text

from .api import router
from .config import get_settings
from .db import get_engine, init_engine
from .logging_setup import configure_logging

log = logging.getLogger("hr.http")

HTTP_REQUESTS = Counter("hr_http_requests_total", "HTTP requests", ["method", "route", "status"])
HTTP_LATENCY = Histogram("hr_http_request_duration_seconds", "HTTP latency", ["method", "route"])


def create_app() -> FastAPI:
    settings = get_settings()
    configure_logging(settings.log_level)
    init_engine(settings.database_url, settings.database_url_file)
    if settings.seed_on_start:
        from .seed import seed
        seed()

    app = FastAPI(title="SentinelCloud HR API", version="0.5.0",
                  docs_url=None if settings.env == "production" else "/docs",
                  redoc_url=None, openapi_url=None if settings.env == "production" else "/openapi.json")
    app.include_router(router)

    @app.middleware("http")
    async def observe(request: Request, call_next):
        rid = request.headers.get("x-request-id") or uuid.uuid4().hex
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
        response.headers["x-content-type-options"] = "nosniff"
        response.headers["cache-control"] = "no-store"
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
            return JSONResponse({"status": "db-unavailable", "error": type(exc).__name__}, status_code=503)
        return {"status": "ready"}

    @app.get("/metrics", include_in_schema=False)
    def metrics():
        return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)

    return app
