"""The migration chain itself must apply cleanly (unit tests use create_all, so test Alembic separately)."""
import subprocess
import sys

from sqlalchemy import create_engine, inspect


def test_alembic_upgrade_head(tmp_path, monkeypatch):
    db = tmp_path / "m.db"
    url = f"sqlite+pysqlite:///{db}"
    monkeypatch.setenv("HR_DATABASE_URL", url)
    from app import config
    config.get_settings.cache_clear()
    r = subprocess.run([sys.executable, "-m", "alembic", "upgrade", "head"], capture_output=True, text=True,
                       env={"HR_DATABASE_URL": url, "PATH": ""}, cwd=".")
    assert r.returncode == 0, r.stderr
    tables = set(inspect(create_engine(url)).get_table_names())
    assert {"employees", "leave_requests", "audit_log", "alembic_version"} <= tables
