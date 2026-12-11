# M9 evidence: runtime security and incident response

All runs on 2026-12-11 against the k3d cluster `sentinel`. Nothing below is edited by hand except the `###`
comment lines in `apply.txt`.

| File | What it shows |
|---|---|
| `ram.txt` | RAM before M9 and after (Falco ~70 MiB per node, audit shipper 66 MiB, lab target 8 MiB; WSL 6498 -> 7086 MiB) |
| `apply.txt` | every OpenTofu apply of M9, the three failed attempts and why |
| `rules.txt` | `promtool check` + `promtool test` (alerts) + Falco rule validation: all pass |
| `runtime-first-run.txt` | first live run: **31 passed, 4 failed** |
| `runtime-second-run.txt` | after the fixes: **36 passed, 0 failed** |
| `incident-INC-2026-12-11-01.txt` | raw investigation queries, the Git fix and the verification for the worked incident |
| `noise-review.txt` | Falco events outside the simulation in 40 minutes after tuning: none |
| `token-policy-rollout.txt` | follow-up 3: `restrict-sa-token-automount` offline tests (8/8), applied in Audit, policy reports for every existing pod (all pass), switched to Deny with `make policies`, whole offline suite 44/44 |
| `token-policy.txt` | follow-up 3 live: server-side dry runs, **7 passed, 0 failed** |
| `breakglass.txt` | follow-up 4 live: exec with admin.pat's certificate counted and `BreakGlassExec` in Alertmanager (receiver `security`); exec with a ServiceAccount token not counted: **8 passed, 0 failed** |
| `breakglass-cold.txt` | follow-up 4 again after the admin.pat alert had resolved (> 6 minutes without use) |
| `regression-followups.txt` | after both follow-ups: M4 admission 12/12, M5 developer secrets 14/14 (first attempt 1/14: I ran it without the Keycloak token kubeconfig it needs; the script now says so instead of failing 13 checks), M7 40/40, M8 23/23, `make validate` |
| `breakglass-invalid-runs.txt` | the four earlier runs of `breakglass.sh` and why each was wrong (see failures 8-10) |

Scripts: `rules.sh` (offline), `runtime.sh` (live, runs `attack-sim.sh`), `incident.sh` (investigate / remediate /
verify for the incident record), `token-policy.sh` and `breakglass.sh` (live, incident follow-ups 3 and 4).
`make test-m9` runs `rules.sh` and `runtime.sh`.

## What `runtime.sh` checks (36)
- **Kyverno exception boundary (12)**: exceptions enabled and honoured only in namespace `kyverno`; exactly one
  exception; developers and analysts cannot create one; server-side dry-runs: SA `falco` with read-only hostPath
  and cap BPF admitted; the same pod with SA `default`, a writable hostPath, `privileged`, `hostPID`, cap
  `NET_ADMIN`, or in namespace `security` refused.
- **Falco deployment (7)**: 3 ready, one per node, no privileged container, no hostPID/hostNetwork, every `/host`
  mount read-only, modern eBPF probe in the log, audit shipper ready on the server node.
- **Detections in Loki (8)**: each of the four rules exactly once for `lab-target` (no duplicates from the other
  two instances), no "Read sensitive file" for the refused read, pod and image metadata present, no copies of the
  events without pod metadata.
- **Metrics and alerts (7)**: 3 Falco scrape targets up, 6 `runtime.falco` rules loaded, the four Falco alerts in
  Alertmanager with receiver `security`, FalcoDown not firing.
- **API audit log (2)**: the exec recorded with the user, the token's 403 on Secrets recorded.

## Failures found, and what changed
1. **Alerts never fired for a first detection** (first run, 4 failures). All four detections were in Loki, but
   Alertmanager had none. Falco creates a rule's counter at its first match with value 1; `increase()` needs an
   earlier sample, so it returned nothing. Fix: count new series too
   (`increase(X[5m]) > 0 or (X unless X offset 5m)`), plus a promtool test with a series that starts at 1.
   The first version of the fix (without the inner `> 0`) still failed that new test, because `or` matches by
   label set and the `0` from `increase()` hid the new series. Second version passes.
2. **Duplicate events without pod metadata** (first run, noise listing). *Fileless execution* and *Search Private
   Keys* do not use the `container` macro that de-duplicates across the three instances on one kernel, so the two
   other instances reported each event again with `k8s.ns.name = null`. Fix: a condition appended to the 25
   upstream rules (`this_node_or_host`). A new check now asserts zero such copies.
3. **The simulation ran as `system:admin`** (first run), because it looked for a persona kubeconfig under a
   name that does not exist. It now uses the break-glass certificate of `admin.pat`, so the audit log names a
   person as it would in a real incident.
4. **The kube-audit exec listing included the test's own probe pod**: filtered on `objectRef.name`.
5. **Remediation verified too early** (incident record §5): Argo CD reported *Synced* 3 s after the push while the
   old pod was still running; the first verification inspected it and printed "token readable". `incident.sh`
   now waits for the new pod; the re-run is in the same evidence file, below a note.
6. During deployment (`apply.txt`): the Kyverno exception was first written with controller paths
   (`object.spec.template.spec`), which Kyverno could not evaluate; the audit shipper's filter used a Go template
   that the Alloy chart's `tpl` executed. Both rewritten; the failed Helm release was imported into OpenTofu.
7. Tooling, not product: the Edit tool used from Windows drops the exec bit of shell scripts; `chmod +x` again
   before running (`tests/m9/*.sh`).
8. **`breakglass.sh`, runs 1 and 2: false results.** Queries went through `kubectl exec` into the Prometheus
   container (no `wget` there) and printed nothing; one check reported a *pass* because `jq length` of an error
   string is not 0. Rewritten with a probe pod, as `runtime.sh` does (the API-server service proxy is blocked by
   the NetworkPolicies, which is correct). Lesson: a check must compare against parsed data, not "non-empty".
9. **Run 3: 7/8.** The counter was read 13 s after the exec, before the next 30 s scrape; the alert it found
   was still firing from an earlier exec. The test now waits for the counter to go up, then looks for the alert.
10. **Run 4: 3/8.** The previous run's probe pod was still terminating and was deleted under the new run. The test
   now waits until the old probe is gone.

Incident follow-ups (both done after the M9 commit):
- **3, Kyverno `restrict-sa-token-automount`**: pods in production, development and sec-lab must set
  `automountServiceAccountToken: false` on the pod, except ServiceAccount `hr-db` (CloudNativePG needs the API).
  A projected token for another audience (the Vault Agent's) is allowed. Audit first: every existing pod passed,
  so it went straight to Deny.
- **4, `BreakGlassExec`**: the audit shipper counts exec/attach/port-forward authenticated by an X.509 client
  certificate (`user.extra["authentication.kubernetes.io/credential-id"]` starts with `X509SHA256=`) into
  `loki_process_custom_breakglass_exec_total{user, subresource}`; Prometheus scrapes it (new ServiceMonitor and
  NetworkPolicies on port 12345 only from Prometheus). Keycloak users (`oidc:`) and ServiceAccounts are never
  counted. Expected noise: the lab's own test scripts exec with the k3d admin kubeconfig, so `user="system:admin"`
  fires during every test run.

## Not tested / known limits
- The TOCTOU-mitigation tracepoints are missing on this kernel (Falco start log); no race test was attempted.
- Falco alerting latency was measured once (32 s from first event to Alertmanager), not as a distribution.
- `FalcoDown` is covered by promtool unit tests only (Falco was not stopped live). `FalcoEventsDropped` has no
  test: no drops occurred (`falcosecurity_scap_n_drops_total` stayed 0) and there is no unit test for it yet.
