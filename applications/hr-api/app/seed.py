"""Synthetic data only (Faker, fixed seed). Idempotent: does nothing if employees already exist.

The demo identities (alice.employee, bob.manager, hr.admin, ...) are the usernames that Keycloak users
will have in M5, so the same data keeps working after the IdP swap.
"""
import logging
import random
from datetime import date, timedelta
from decimal import Decimal

from faker import Faker
from sqlalchemy import func, select

from .db import new_session
from .models import Employee, LeaveRequest

log = logging.getLogger("hr.seed")

DEPARTMENTS = ["Engineering", "Finance", "Sales", "Operations"]


def seed(n_per_team: int = 4) -> int:
    fake = Faker("en_US")
    Faker.seed(42)
    rnd = random.Random(42)
    with new_session() as s:
        if s.scalar(select(func.count()).select_from(Employee)):
            log.info("seed skipped: data present")
            return 0

        def mk(username, name, dept, title, manager=None, salary=None):
            e = Employee(username=username, full_name=name, email=f"{username}@example.com",
                         department=dept, title=title, manager_id=manager.id if manager else None,
                         salary=Decimal(salary or rnd.randrange(42_000, 95_000, 500)),
                         hired_on=date(2020, 1, 1) + timedelta(days=rnd.randrange(0, 2000)))
            s.add(e)
            s.flush()
            return e

        hr = mk("hr.admin", "Harper Reyes", "People", "HR Administrator", salary=88_000)
        bob = mk("bob.manager", "Bob Okafor", "Engineering", "Engineering Manager", manager=hr, salary=105_000)
        alice = mk("alice.employee", "Alice Martin", "Engineering", "Software Engineer", manager=bob, salary=72_000)
        mk("carol.employee", "Carol Nguyen", "Engineering", "Platform Engineer", manager=bob, salary=74_000)
        mk("dave.manager", "Dave Lindqvist", "Finance", "Finance Manager", manager=hr, salary=101_000)
        count = 5
        managers = [bob]
        for dept in DEPARTMENTS[1:]:
            mgr = mk(f"mgr.{dept.lower()}", fake.name(), dept, f"{dept} Manager", manager=hr)
            managers.append(mgr)
            count += 1
            for _ in range(n_per_team):
                first, last = fake.first_name().lower(), fake.last_name().lower()
                mk(f"{first}.{last}{rnd.randrange(10, 99)}", f"{first.title()} {last.title()}", dept,
                   fake.job()[:120], manager=mgr)
                count += 1
        s.add(LeaveRequest(employee_id=alice.id, start_date=date(2027, 1, 12), end_date=date(2027, 1, 16),
                           reason="Family trip (synthetic)"))
        s.commit()
        log.info("seeded synthetic data", extra={"fields": {"employees": count}})
        return count


if __name__ == "__main__":
    from .config import get_settings
    from .db import init_engine
    from .logging_setup import configure_logging

    configure_logging("INFO")
    s = get_settings()
    init_engine(s.database_url, s.database_url_file)
    seed()
