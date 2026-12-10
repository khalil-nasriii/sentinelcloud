"""HR endpoints. Authorization is enforced here, in code, for every request.

Role model:
  employee: read own profile (including own salary) and own leave; request leave
  manager:  employee rights, plus read direct reports (no salary) and decide their leave
  hr-admin: everything, including salaries, create/delete employees and the audit log
"""
from fastapi import APIRouter, Depends, HTTPException, Request, Response
from sqlalchemy import select
from sqlalchemy.orm import Session

from . import audit
from .auth import Principal, current_principal
from .db import get_db
from .models import AuditEvent, Employee, LeaveRequest
from .schemas import (AuditOut, EmployeeCreate, EmployeePublic, EmployeeWithSalary, LeaveCreate,
                      LeaveDecision, LeaveOut, SalaryUpdate)

router = APIRouter(prefix="/api/v1")


def _deny(request: Request, p: Principal, action: str, reason: str, resource: str | None = None):
    audit.record_denial(request, p, action, reason, 403, resource)
    raise HTTPException(403, "forbidden")


def _me(db: Session, p: Principal) -> Employee | None:
    return db.scalar(select(Employee).where(Employee.username == p.username))


def _require_role(request: Request, p: Principal, action: str, *roles: str) -> None:
    if not any(p.has(r) for r in roles):
        _deny(request, p, action, f"requires one of {sorted(roles)}")


def _get_employee(db: Session, emp_id: int) -> Employee:
    emp = db.get(Employee, emp_id)
    if emp is None:
        raise HTTPException(404, "not found")
    return emp


@router.get("/me", response_model=EmployeeWithSalary)
def me(request: Request, p: Principal = Depends(current_principal), db: Session = Depends(get_db)):
    _require_role(request, p, "me.read", "employee", "manager", "hr-admin")
    emp = _me(db, p)
    if emp is None:
        raise HTTPException(404, "no employee record for this identity")
    return emp


@router.get("/employees", response_model=None)
def list_employees(request: Request, p: Principal = Depends(current_principal), db: Session = Depends(get_db)):
    if p.has("hr-admin"):
        rows = db.scalars(select(Employee).order_by(Employee.id)).all()
        return [EmployeeWithSalary.model_validate(r) for r in rows]
    if p.has("manager"):
        me_ = _me(db, p)
        if me_ is None:
            return []
        rows = db.scalars(select(Employee).where(Employee.manager_id == me_.id).order_by(Employee.id)).all()
        return [EmployeePublic.model_validate(r) for r in rows]
    _deny(request, p, "employees.list", "employees may only read their own record")


@router.get("/employees/{emp_id}", response_model=None)
def get_employee(emp_id: int, request: Request, p: Principal = Depends(current_principal),
                 db: Session = Depends(get_db)):
    emp = _get_employee(db, emp_id)
    me_ = _me(db, p)
    is_self = me_ is not None and me_.id == emp.id
    if p.has("hr-admin") or is_self:
        return EmployeeWithSalary.model_validate(emp)
    if p.has("manager") and me_ is not None and emp.manager_id == me_.id:
        return EmployeePublic.model_validate(emp)  # managers never see salaries
    _deny(request, p, "employees.read", "not self, not a direct report", f"employee:{emp_id}")


@router.post("/employees", response_model=EmployeeWithSalary, status_code=201)
def create_employee(body: EmployeeCreate, request: Request, p: Principal = Depends(current_principal),
                    db: Session = Depends(get_db)):
    _require_role(request, p, "employees.create", "hr-admin")
    if db.scalar(select(Employee).where(Employee.username == body.username)):
        raise HTTPException(409, "username exists")
    emp = Employee(**body.model_dump())
    db.add(emp)
    db.commit()
    audit.record_allowed(request, p, "employees.create", f"employee:{emp.id}", username=emp.username)
    return emp


@router.put("/employees/{emp_id}/salary", response_model=EmployeeWithSalary)
def update_salary(emp_id: int, body: SalaryUpdate, request: Request, p: Principal = Depends(current_principal),
                  db: Session = Depends(get_db)):
    _require_role(request, p, "salary.update", "hr-admin")
    emp = _get_employee(db, emp_id)
    me_ = _me(db, p)
    if me_ is not None and me_.id == emp.id:
        _deny(request, p, "salary.update", "separation of duties: cannot change own salary", f"employee:{emp_id}")
    old = emp.salary
    emp.salary = body.salary
    db.commit()
    audit.record_allowed(request, p, "salary.update", f"employee:{emp_id}", old=str(old), new=str(body.salary))
    return emp


@router.delete("/employees/{emp_id}", status_code=204)
def delete_employee(emp_id: int, request: Request, p: Principal = Depends(current_principal),
                    db: Session = Depends(get_db)):
    _require_role(request, p, "employees.delete", "hr-admin")
    emp = _get_employee(db, emp_id)
    db.delete(emp)
    db.commit()
    audit.record_allowed(request, p, "employees.delete", f"employee:{emp_id}", username=emp.username)
    return Response(status_code=204)


@router.get("/leave-requests", response_model=list[LeaveOut])
def list_leave(request: Request, p: Principal = Depends(current_principal), db: Session = Depends(get_db)):
    _require_role(request, p, "leave.list", "employee", "manager", "hr-admin")
    q = select(LeaveRequest).order_by(LeaveRequest.id)
    if not p.has("hr-admin"):
        me_ = _me(db, p)
        if me_ is None:
            return []
        ids = [me_.id]
        if p.has("manager"):
            ids += list(db.scalars(select(Employee.id).where(Employee.manager_id == me_.id)))
        q = q.where(LeaveRequest.employee_id.in_(ids))
    return db.scalars(q).all()


@router.post("/leave-requests", response_model=LeaveOut, status_code=201)
def create_leave(body: LeaveCreate, request: Request, p: Principal = Depends(current_principal),
                 db: Session = Depends(get_db)):
    _require_role(request, p, "leave.create", "employee", "manager", "hr-admin")
    me_ = _me(db, p)
    if me_ is None:
        raise HTTPException(404, "no employee record for this identity")
    lr = LeaveRequest(employee_id=me_.id, **body.model_dump())
    db.add(lr)
    db.commit()
    return lr


@router.post("/leave-requests/{leave_id}/decision", response_model=LeaveOut)
def decide_leave(leave_id: int, body: LeaveDecision, request: Request, p: Principal = Depends(current_principal),
                 db: Session = Depends(get_db)):
    lr = db.get(LeaveRequest, leave_id)
    if lr is None:
        raise HTTPException(404, "not found")
    me_ = _me(db, p)
    resource = f"leave:{leave_id}"
    if me_ is not None and lr.employee_id == me_.id:
        _deny(request, p, "leave.decide", "cannot decide own leave request", resource)
    is_manager_of = p.has("manager") and me_ is not None and lr.employee.manager_id == me_.id
    if not (p.has("hr-admin") or is_manager_of):
        _deny(request, p, "leave.decide", "not the requester's manager", resource)
    if lr.status != "pending":
        raise HTTPException(409, f"already {lr.status}")
    lr.status = body.decision
    lr.decided_by = p.username
    db.commit()
    audit.record_allowed(request, p, "leave.decide", resource, decision=body.decision)
    return lr


@router.get("/admin/audit-log", response_model=list[AuditOut])
def read_audit_log(request: Request, limit: int = 100, p: Principal = Depends(current_principal),
                   db: Session = Depends(get_db)):
    _require_role(request, p, "audit.read", "hr-admin")
    limit = max(1, min(limit, 500))
    rows = db.scalars(select(AuditEvent).order_by(AuditEvent.id.desc()).limit(limit)).all()
    audit.record_allowed(request, p, "audit.read", "audit_log", limit=limit)
    return rows
