# M4 evidence

| File | What it proves | Result |
|------|----------------|--------|
| `netpol-enforcement-probe.txt` | k3s kube-router really enforces NetworkPolicy (deny, allow, egress deny), checked before relying on it | PASS |
| `tofu-apply-baseline.txt` | default-deny + DNS in 5 namespaces, RBAC personas (OpenTofu stage 10) | applied |
| `netpol.sh` → `netpol.txt` | DNS works. Lateral movement and internet egress are blocked. Required paths still work. Spoofed X-Forwarded-For is ignored | 15/15 PASS |
| `e2e-dev-after-netpol.txt` | M3 end-to-end tests still pass behind default-deny | 15/15 PASS |
| `persistence-after-netpol.txt`, `persistence-prod.sh` → `persistence-prod.txt` | the DB primary recovers (CNPG still reaches the API server) and data is unchanged, in dev and prod | PASS (28–29 s) |
| `tofu-apply-kyverno.txt` | Kyverno chart 3.10.0 installed in its own PSA-restricted namespace with a quota | applied (71 s) |
| `policyreports-audit-before-fix.txt` | first scan. **Note:** this apply was actually Deny, because the original `make policies` sed did not match kustomize's output (bug fixed, now uses yq) | 0 violations |
| `policies-apply-audit.txt`, `audit-mode-and-generate-check.txt` | real Audit mode: a bad pod is admitted and reported. A new namespace gets generated policies, and a deleted one is re-created | PASS |
| `policyreports-audit.txt` | background scan of existing workloads in Audit mode | 66 pass, 0 fail |
| `policies-apply-enforce.txt` | all six ValidatingPolicies switched to Deny | applied |
| `kyverno-test.txt` | offline `kyverno test` suite (36 fixtures). A mutation check showed it fails when an expectation is wrong | 36/36 PASS |
| `admission.sh` → `admission.txt` | live admission with the exact rejection messages, and a compliant pod admitted and Ready | 12/12 PASS |
| `personas.txt`, `rbac-matrix.sh` → `rbac-matrix.txt` | 7-day client-cert personas. Expected-vs-actual can-i matrix plus real Forbidden errors | 38/38 PASS |
| `regression.txt` | everything restarted under Enforce, all suites re-run, no OpenTofu drift, RAM | see the note below |

**Note on `regression.txt`:**
- Its "persistence (production)" lines came from the M3 script, which reads data through the API with a dev token.
  Production rejects that token (401), so it compared two identical errors. That result is **void** and was replaced
  by `persistence-prod.sh`, which compares the data in PostgreSQL.
- The single admission failure (11/12) in that run came from the previous run's test namespace still terminating.
  The script now waits for it to be gone; two back-to-back runs then gave 12/12.
