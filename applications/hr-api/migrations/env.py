from alembic import context
from sqlalchemy import text

from app.config import get_settings
from app.db import Base, build_engine
from app import models  # noqa: F401  (register tables)

target_metadata = Base.metadata
MIGRATION_LOCK_ID = 727_001  # pg_advisory_lock key: replicas starting together migrate one at a time


def run_migrations_online() -> None:
    settings = get_settings()
    engine = build_engine(settings.database_url, settings.database_url_file)
    with engine.connect() as conn:
        is_pg = conn.dialect.name == "postgresql"
        if is_pg:
            conn.execute(text("SELECT pg_advisory_lock(:k)"), {"k": MIGRATION_LOCK_ID})
            conn.commit()
        try:
            context.configure(connection=conn, target_metadata=target_metadata)
            with context.begin_transaction():
                context.run_migrations()
            conn.commit()
        finally:
            if is_pg:
                conn.execute(text("SELECT pg_advisory_unlock(:k)"), {"k": MIGRATION_LOCK_ID})
                conn.commit()


run_migrations_online()
