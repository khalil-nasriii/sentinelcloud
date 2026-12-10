"""Audit trail: an append-only table plus a structured log line for each event."""
import logging

from fastapi import Request
from prometheus_client import Counter

from .auth import Principal
from .db import new_session
from .models import AuditEvent

log = logging.getLogger("hr.audit")

AUTHZ_DENIALS = Counter("hr_authz_denials_total", "Authentication/authorization denials", ["status", "action"])
PRIVILEGED_ACTIONS = Counter("hr_privileged_actions_total", "Audited privileged actions", ["action"])


def _write(request: Request, principal: Principal | None, action: str, resource: str,
           outcome: str, details: dict) -> None:
    actor = principal.username if principal else "anonymous"
    roles = sorted(principal.roles) if principal else []
    request_id = getattr(request.state, "request_id", "-")
    client = request.client.host if request.client else "-"
    details = {**details, "client": client, "method": request.method, "path": request.url.path}
    log.info("audit", extra={"fields": {"event": "audit", "actor": actor, "roles": roles, "action": action,
                                        "resource": resource, "outcome": outcome, "request_id": request_id,
                                        **details}})
    # Separate session and transaction, so a denial is recorded even when the request itself fails.
    with new_session() as s:
        s.add(AuditEvent(request_id=request_id, actor=actor, roles=roles, action=action,
                         resource=resource, outcome=outcome, details=details))
        s.commit()


def record_allowed(request: Request, principal: Principal, action: str, resource: str, **details) -> None:
    PRIVILEGED_ACTIONS.labels(action).inc()
    _write(request, principal, action, resource, "allowed", details)


def record_denial(request: Request, principal: Principal | None, action: str, reason: str,
                  status: int = 403, resource: str | None = None) -> None:
    AUTHZ_DENIALS.labels(str(status), action).inc()
    _write(request, principal, action, resource or request.url.path, "denied",
           {"reason": reason, "status": status})
