# syntax=docker/dockerfile:1
# Multi-stage build. The runtime stage has no compiler, no pip and no shell tools beyond the slim base.
# Base pinned by digest (python:3.14.11-slim-trixie, 2026-12-10). Python 3.14 is one minor behind 3.15
# for mature binary wheels.
ARG PYTHON_IMAGE=python:3.14.11-slim-trixie@sha256:4f5e968fa5626f4e8cd05b669f930d985d25643c98017d71e4a013f42c5debe0

FROM ${PYTHON_IMAGE} AS builder
ENV PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1
RUN python -m venv /venv
# requirements.txt is a lock file: every package, transitive ones included, is pinned with its sha256
# (generated from requirements.in by `make lock`). --require-hashes refuses any download whose hash differs,
# and --no-deps refuses anything the lock does not list.
COPY requirements.txt /tmp/requirements.txt
RUN /venv/bin/pip install --require-hashes --no-deps -r /tmp/requirements.txt

# Same dependencies minus the installer: pip/setuptools are not needed at runtime (Trivy flagged setuptools).
FROM builder AS venv-clean
RUN /venv/bin/pip uninstall -y pip setuptools

FROM builder AS test
COPY requirements-dev.txt /tmp/requirements-dev.txt
RUN /venv/bin/pip install --require-hashes --no-deps -r /tmp/requirements-dev.txt
WORKDIR /src
COPY . .
RUN /venv/bin/ruff check app tools tests && /venv/bin/pytest -p no:cacheprovider

FROM ${PYTHON_IMAGE} AS runtime
LABEL org.opencontainers.image.title="sentinelcloud-hr-api" \
      org.opencontainers.image.source="https://github.com/OWNER/sentinelcloud" \
      org.opencontainers.image.licenses="MIT"
ENV PATH=/venv/bin:$PATH \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1
RUN python -m pip uninstall -y pip setuptools \
 && groupadd --system --gid 10001 app && useradd --system --uid 10001 --gid app --no-create-home app
COPY --from=venv-clean /venv /venv
WORKDIR /srv
COPY --chown=root:root app ./app
COPY --chown=root:root migrations ./migrations
COPY --chown=root:root alembic.ini ./
USER 10001:10001
EXPOSE 8000
# X-Forwarded-* headers are trusted only from FORWARDED_ALLOW_IPS (read by uvicorn). The image default trusts
# nobody but localhost; the Helm chart sets the pod network, and a NetworkPolicy lets only Traefik connect.
ENV FORWARDED_ALLOW_IPS=127.0.0.1
# No shell form, so signals reach uvicorn directly.
ENTRYPOINT ["uvicorn", "app.main:create_app", "--factory", "--host", "0.0.0.0", "--port", "8000", "--no-server-header", "--proxy-headers"]
