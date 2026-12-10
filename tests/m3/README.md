# M3 evidence

| File | What it proves | Result |
|------|----------------|--------|
| `pytest-and-lint.txt` | ruff and 29 unit tests (auth, role matrix, audit, migrations) inside the pinned build image | PASS |
| `make-up-platform.txt` | OpenTofu stage 20: cert-manager, lab CA, CNPG | PASS |
| `helm-lint.txt`, `helm-guardrails.txt` | chart lints. It refuses `dev-jwt` in production, `latest`, and a missing tag | PASS |
| `build-push.txt` | multi-stage build, push to 127.0.0.1:5001 | PASS |
| `trivy-image-before-fix.txt` → `trivy-image.txt` | Python packages went from 3 findings (setuptools, 1 HIGH) to 0 after removing pip/setuptools. OS packages: 47 HIGH, 0 CRITICAL, none with a fix available yet (Debian trixie). Recorded, not blocking (M6 adds the CI gate) | recorded |
| `deploy-dev.txt`, `deploy-prod.txt` | Helm install/upgrade with `--wait` | PASS |
| `e2e.sh` → `e2e-dev.txt` | TLS verified against the lab CA, health, 401/403 matrix, no salaries for managers, audit rows and JSON log | 15/15 PASS |
| `audit-append-only.txt` | DELETE / UPDATE / TRUNCATE on `audit_log` are rejected by the trigger | PASS |
| `persistence.sh` → `persistence-dev.txt` | data unchanged after deleting the API pod and the PostgreSQL primary pod, same PVC | PASS (DB back in 28 s) |
| `prod-security-ram.txt` | prod: dev tokens get 401, docs disabled, PDB, PSA restricted, uid 10001, read-only FS, no SA token, quotas, RAM | PASS |

Re-run: `tests/m3/e2e.sh` and `tests/m3/persistence.sh` (with `NS=development`).
