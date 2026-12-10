import pytest
from fastapi.testclient import TestClient

from tools.dev_token import generate_keypair, mint


@pytest.fixture(scope="session")
def keys(tmp_path_factory):
    priv, pub = generate_keypair()
    d = tmp_path_factory.mktemp("issuer")
    (d / "public.pem").write_bytes(pub)
    return priv, d / "public.pem"


@pytest.fixture()
def client(keys, monkeypatch):
    _, pub_path = keys
    monkeypatch.setenv("HR_ENV", "test")
    monkeypatch.setenv("HR_AUTH_MODE", "dev-jwt")
    monkeypatch.setenv("HR_DEV_JWT_PUBLIC_KEY_FILE", str(pub_path))
    monkeypatch.setenv("HR_DATABASE_URL", "sqlite+pysqlite:///:memory:")
    from app import auth, config
    config.get_settings.cache_clear()
    auth._dev_public_key.cache_clear()
    from app.db import Base, get_engine
    from app.main import create_app
    from app.seed import seed
    app = create_app()
    Base.metadata.create_all(get_engine())
    seed()
    with TestClient(app) as c:
        yield c


@pytest.fixture()
def token(keys):
    priv, _ = keys

    def _make(username: str, *roles: str, **kw) -> dict:
        return {"Authorization": f"Bearer {mint(priv, username, list(roles), **kw)}"}
    return _make
