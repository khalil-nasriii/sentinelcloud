import time

import jwt
import pytest

from tools.dev_token import generate_keypair, mint

ALICE = ("alice.employee", "employee")
CAROL = ("carol.employee", "employee")
BOB = ("bob.manager", "manager", "employee")
DAVE = ("dave.manager", "manager", "employee")
HR = ("hr.admin", "hr-admin", "employee")


def emp_id(client, token, username):
    rows = client.get("/api/v1/employees", headers=token(*HR)).json()
    return next(r["id"] for r in rows if r["username"] == username)


# ---------- health and metrics ----------
def test_health_ready_metrics(client):
    assert client.get("/healthz").json() == {"status": "ok"}
    assert client.get("/readyz").status_code == 200
    assert "hr_http_requests_total" in client.get("/metrics").text


# ---------- authentication ----------
def test_no_token_401(client):
    r = client.get("/api/v1/me")
    assert r.status_code == 401 and r.headers["www-authenticate"] == "Bearer"


def test_token_signed_by_unknown_key_401(client):
    other_priv, _ = generate_keypair()
    r = client.get("/api/v1/me", headers={"Authorization": f"Bearer {mint(other_priv, *ALICE[:1], ['employee'])}"})
    assert r.status_code == 401


def test_expired_token_401(client, token):
    assert client.get("/api/v1/me", headers=token(*ALICE, ttl=-120)).status_code == 401


def test_wrong_audience_401(client, token):
    assert client.get("/api/v1/me", headers=token(*ALICE, audience="other-app")).status_code == 401


def test_alg_none_rejected(client):
    forged = jwt.encode({"iss": "https://dev-issuer.sentinelcloud.local", "aud": "hr-api", "sub": "x",
                         "preferred_username": "hr.admin", "realm_access": {"roles": ["hr-admin"]},
                         "iat": int(time.time()), "exp": int(time.time()) + 60}, None, algorithm="none")
    assert client.get("/api/v1/admin/audit-log", headers={"Authorization": f"Bearer {forged}"}).status_code == 401


def test_unknown_roles_are_ignored(client, token):
    # A token claiming a role the app does not know gives no extra rights.
    assert client.get("/api/v1/admin/audit-log", headers=token("alice.employee", "superuser")).status_code == 403


# ---------- authorization matrix ----------
@pytest.mark.parametrize("who,expected", [(ALICE, 403), (BOB, 403), (HR, 200)])
def test_admin_audit_log_matrix(client, token, who, expected):
    assert client.get("/api/v1/admin/audit-log", headers=token(*who)).status_code == expected


@pytest.mark.parametrize("who,expected", [(ALICE, 403), (BOB, 200), (HR, 200)])
def test_list_employees_matrix(client, token, who, expected):
    assert client.get("/api/v1/employees", headers=token(*who)).status_code == expected


def test_me_shows_own_salary(client, token):
    r = client.get("/api/v1/me", headers=token(*ALICE))
    assert r.status_code == 200 and r.json()["username"] == "alice.employee" and "salary" in r.json()


def test_manager_sees_reports_without_salary(client, token):
    rows = client.get("/api/v1/employees", headers=token(*BOB)).json()
    assert {r["username"] for r in rows} == {"alice.employee", "carol.employee"}
    assert all("salary" not in r for r in rows)


def test_employee_cannot_read_colleague(client, token):
    carol = emp_id(client, token, "carol.employee")
    assert client.get(f"/api/v1/employees/{carol}", headers=token(*ALICE)).status_code == 403


def test_manager_cannot_read_other_team(client, token):
    alice = emp_id(client, token, "alice.employee")
    assert client.get(f"/api/v1/employees/{alice}", headers=token(*DAVE)).status_code == 403


@pytest.mark.parametrize("who,expected", [(ALICE, 403), (BOB, 403), (HR, 200)])
def test_salary_update_matrix(client, token, who, expected):
    alice = emp_id(client, token, "alice.employee")
    r = client.put(f"/api/v1/employees/{alice}/salary", json={"salary": "75000"}, headers=token(*who))
    assert r.status_code == expected


def test_hr_cannot_raise_own_salary(client, token):
    me = emp_id(client, token, "hr.admin")
    r = client.put(f"/api/v1/employees/{me}/salary", json={"salary": "999999"}, headers=token(*HR))
    assert r.status_code == 403


def test_create_and_delete_employee_hr_only(client, token):
    body = {"username": "eve.temp", "full_name": "Eve Temp", "email": "eve.temp@example.com",
            "department": "Sales", "title": "Contractor", "salary": "50000", "hired_on": "2026-12-01"}
    assert client.post("/api/v1/employees", json=body, headers=token(*BOB)).status_code == 403
    r = client.post("/api/v1/employees", json=body, headers=token(*HR))
    assert r.status_code == 201
    assert client.delete(f"/api/v1/employees/{r.json()['id']}", headers=token(*ALICE)).status_code == 403
    assert client.delete(f"/api/v1/employees/{r.json()['id']}", headers=token(*HR)).status_code == 204


def test_input_validation(client, token):
    body = {"username": "Bad Name!", "full_name": "x", "email": "nope", "department": "d", "title": "t",
            "salary": "-1", "hired_on": "2026-12-01"}
    assert client.post("/api/v1/employees", json=body, headers=token(*HR)).status_code == 422


# ---------- leave workflow ----------
def test_leave_workflow(client, token):
    r = client.post("/api/v1/leave-requests", headers=token(*ALICE),
                    json={"start_date": "2027-03-01", "end_date": "2027-03-03", "reason": "Conference"})
    assert r.status_code == 201
    lid = r.json()["id"]
    assert client.post(f"/api/v1/leave-requests/{lid}/decision", json={"decision": "approved"},
                       headers=token(*ALICE)).status_code == 403  # own request
    assert client.post(f"/api/v1/leave-requests/{lid}/decision", json={"decision": "approved"},
                       headers=token(*DAVE)).status_code == 403  # not her manager
    r = client.post(f"/api/v1/leave-requests/{lid}/decision", json={"decision": "approved"}, headers=token(*BOB))
    assert r.status_code == 200 and r.json()["status"] == "approved" and r.json()["decided_by"] == "bob.manager"
    assert client.post(f"/api/v1/leave-requests/{lid}/decision", json={"decision": "rejected"},
                       headers=token(*BOB)).status_code == 409


def test_leave_dates_validated(client, token):
    r = client.post("/api/v1/leave-requests", headers=token(*ALICE),
                    json={"start_date": "2027-03-05", "end_date": "2027-03-01", "reason": "Backwards"})
    assert r.status_code == 422


# ---------- audit trail ----------
def test_denials_and_privileged_actions_are_audited(client, token):
    client.get("/api/v1/admin/audit-log", headers=token(*ALICE))  # denied
    alice = emp_id(client, token, "alice.employee")
    client.put(f"/api/v1/employees/{alice}/salary", json={"salary": "80000"}, headers=token(*HR))
    rows = client.get("/api/v1/admin/audit-log", headers=token(*HR)).json()
    denied = [r for r in rows if r["actor"] == "alice.employee" and r["outcome"] == "denied"]
    assert denied and denied[0]["action"] == "audit.read" and denied[0]["details"]["status"] == 403
    upd = [r for r in rows if r["action"] == "salary.update"]
    assert upd and upd[0]["details"]["new"] == "80000"


# ---------- configuration guard ----------
def test_production_refuses_dev_auth(monkeypatch):
    from app.config import Settings
    with pytest.raises(ValueError, match="must be 'oidc'"):
        Settings(env="production", auth_mode="dev-jwt")


def test_cnpg_uri_is_rewritten_for_psycopg():
    from app.config import Settings
    s = Settings(database_url="postgresql://app:x@hr-db-rw:5432/app")
    assert s.database_url.startswith("postgresql+psycopg://")
