from functools import lru_cache

from pydantic import field_validator, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    """All configuration comes from environment variables. Nothing secret has a default."""

    model_config = SettingsConfigDict(env_prefix="HR_", case_sensitive=False)

    env: str = "development"  # development | production | test
    database_url: str = "sqlite+pysqlite:///:memory:"
    # When set, the connection string is read from this file for every NEW connection (Vault Agent
    # renders short-lived credentials there and rewrites it on rotation). Takes precedence over database_url.
    database_url_file: str = ""

    # Authentication is pluggable:
    #   oidc    -> verify RS256 JWTs against the issuer's JWKS (Keycloak). Used in every deployed environment.
    #   dev-jwt -> verify RS256 JWTs against a static public key (local unit tests only; refused in production).
    auth_mode: str = "oidc"
    oidc_issuer: str = ""
    oidc_jwks_url: str = ""
    oidc_audience: str = "hr-api"
    dev_jwt_public_key_file: str = ""
    dev_jwt_issuer: str = "https://dev-issuer.sentinelcloud.local"

    seed_on_start: bool = False
    log_level: str = "INFO"

    @field_validator("database_url")
    @classmethod
    def _psycopg_driver(cls, v: str) -> str:
        # CNPG publishes postgresql://...; SQLAlchemy needs the psycopg (v3) driver name.
        if v.startswith("postgresql://"):
            return "postgresql+psycopg://" + v[len("postgresql://"):]
        return v

    @model_validator(mode="after")
    def _guard_production(self) -> "Settings":
        # Security control: the development auth stub can never be switched on in production.
        if self.env == "production" and self.auth_mode != "oidc":
            raise ValueError("HR_AUTH_MODE must be 'oidc' when HR_ENV=production")
        if self.auth_mode not in {"oidc", "dev-jwt"}:
            raise ValueError(f"unknown HR_AUTH_MODE {self.auth_mode!r}")
        return self


@lru_cache
def get_settings() -> Settings:
    return Settings()
