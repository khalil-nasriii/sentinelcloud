from collections.abc import Callable, Iterator
from pathlib import Path

import psycopg
from sqlalchemy import create_engine
from sqlalchemy.engine import Engine
from sqlalchemy.orm import DeclarativeBase, Session, sessionmaker
from sqlalchemy.pool import StaticPool


class Base(DeclarativeBase):
    pass


_engine: Engine | None = None
_SessionLocal: sessionmaker[Session] | None = None

# Pooled connections are recycled well inside the shortest credential TTL. A connection whose login was
# revoked is detected by pre-ping and replaced, and every new connection reads the current file.
POOL_RECYCLE_SECONDS = 60


def file_creator(path: str) -> Callable[[], psycopg.Connection]:
    """DB-API connect function that reads the connection string at connect time, not at start-up."""
    def _connect() -> psycopg.Connection:
        dsn = Path(path).read_text(encoding="utf-8").strip()
        return psycopg.connect(dsn)
    return _connect


def build_engine(url: str, url_file: str = "") -> Engine:
    if url_file:
        return create_engine("postgresql+psycopg://", creator=file_creator(url_file),
                             pool_pre_ping=True, pool_recycle=POOL_RECYCLE_SECONDS, pool_size=5, max_overflow=2)
    kwargs: dict = {"pool_pre_ping": True}
    if url.startswith("sqlite"):
        # In-memory SQLite for unit tests: one shared connection.
        kwargs = {"connect_args": {"check_same_thread": False}, "poolclass": StaticPool}
    return create_engine(url, **kwargs)


def init_engine(url: str, url_file: str = "") -> Engine:
    global _engine, _SessionLocal
    _engine = build_engine(url, url_file)
    _SessionLocal = sessionmaker(bind=_engine, expire_on_commit=False)
    return _engine


def get_engine() -> Engine:
    assert _engine is not None, "init_engine() not called"
    return _engine


def new_session() -> Session:
    assert _SessionLocal is not None, "init_engine() not called"
    return _SessionLocal()


def get_db() -> Iterator[Session]:
    session = new_session()
    try:
        yield session
    finally:
        session.close()
