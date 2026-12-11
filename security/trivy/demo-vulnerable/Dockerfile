# syntax=docker/dockerfile:1
# DELIBERATELY VULNERABLE TEST IMAGE: never deploy, never push.
# Purpose: prove that the security gate (scripts/trivy-gate.sh) blocks an image with fixable HIGH/CRITICAL
# vulnerabilities. CI builds it in the "gate-must-block" job and FAILS if the gate lets it through.
#
# It is the HR API's own base image plus two old, inert Python libraries with published, FIXED CVEs.
# Nothing imports or runs them: the container only sleeps. The libraries are just files Trivy can find.
#   urllib3 1.24.1 -> CVE-2019-11324 and others (fixed in 1.24.2+)
#   jinja2  2.10   -> CVE-2019-10906 sandbox escape and others (fixed in 2.10.1+)
# Kyverno would also refuse it in the cluster: it is not from an allowed registry and has no signature.
ARG PYTHON_IMAGE=python:3.14.11-slim-trixie@sha256:4f5e968fa5626f4e8cd05b669f930d985d25643c98017d71e4a013f42c5debe0
FROM ${PYTHON_IMAGE}
LABEL org.opencontainers.image.title="sentinelcloud-gate-demo-vulnerable" \
      org.opencontainers.image.description="Intentionally vulnerable. Gate test only. Do not deploy."
RUN pip install --no-cache-dir --no-deps urllib3==1.24.1 jinja2==2.10 \
 && useradd --system --uid 10001 --no-create-home demo
USER 10001
ENTRYPOINT ["sleep", "infinity"]
