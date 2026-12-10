from datetime import date, datetime
from decimal import Decimal
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, model_validator


class EmployeePublic(BaseModel):
    model_config = ConfigDict(from_attributes=True)
    id: int
    username: str
    full_name: str
    email: str
    department: str
    title: str
    manager_id: int | None
    hired_on: date


class EmployeeWithSalary(EmployeePublic):
    salary: Decimal


class EmployeeCreate(BaseModel):
    username: str = Field(pattern=r"^[a-z][a-z0-9._-]{2,63}$")
    full_name: str = Field(min_length=2, max_length=128)
    email: str = Field(pattern=r"^[^@\s]+@[^@\s]+\.[a-z]{2,}$", max_length=128)
    department: str = Field(max_length=64)
    title: str = Field(max_length=128)
    manager_id: int | None = None
    salary: Decimal = Field(gt=0, le=1_000_000)
    hired_on: date


class SalaryUpdate(BaseModel):
    salary: Decimal = Field(gt=0, le=1_000_000)


class LeaveCreate(BaseModel):
    start_date: date
    end_date: date
    reason: str = Field(min_length=3, max_length=256)

    @model_validator(mode="after")
    def _order(self) -> "LeaveCreate":
        if self.end_date < self.start_date:
            raise ValueError("end_date before start_date")
        return self


class LeaveDecision(BaseModel):
    decision: Literal["approved", "rejected"]


class LeaveOut(BaseModel):
    model_config = ConfigDict(from_attributes=True)
    id: int
    employee_id: int
    start_date: date
    end_date: date
    reason: str
    status: str
    decided_by: str | None
    created_at: datetime


class AuditOut(BaseModel):
    model_config = ConfigDict(from_attributes=True)
    id: int
    ts: datetime
    request_id: str
    actor: str
    roles: list
    action: str
    resource: str
    outcome: str
    details: dict
