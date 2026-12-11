# PB-01: Interactive shell in a container

| | |
|---|---|
| Alert | `FalcoShellInContainer` (warning, category security); `BreakGlassExec` (warning) when the exec used a client certificate |
| Falco rule | Terminal shell in container (Notice) |
| Typical causes | an admin debugging (break-glass), stolen kubeconfig, an attacker with code execution spawning a TTY |
| Worked example | [INC-2026-12-11-01](../incidents/INC-2026-12-11-01.md) |

Nobody has a routine reason to open a shell in production: developers have no `pods/exec` anywhere (M5) and
platform admins use it only as break-glass. **Every occurrence is investigated.**

`BreakGlassExec` comes from the API audit log, not from Falco: it fires for any exec, attach or port-forward
made with an X.509 client certificate (the persona certificates or the k3d admin kubeconfig) instead of a
Keycloak login, even when the command is not a shell or Falco is down. Its `user` label is the certificate's
name. `system:admin` is the k3d admin kubeconfig that the lab's own test scripts use: during a test run that
alert is expected; outside one it is not. Start at step 1.2 with the user from the label.

## 1. Triage (first 5 minutes)
1. Grafana *SentinelCloud / Security investigation*, panel **Falco events**: which pod, which node, which
   command (`proc.cmdline`), which UID.
2. Panel **Kubernetes API audit**: find the `exec` on that pod at the same second. It names the user and their
   groups, and the source IP.
   ```logql
   {job="kube-audit", subresource="exec"} |= "<pod>"
   ```
3. Ask the named person (out of band) whether it was them, and why. Break-glass use must have a ticket.
   - Yes, with a reason: record it, close as *authorised*, continue with step 6 anyway (break-glass review).
   - No answer or no: treat as compromise, continue.

## 2. Investigate
- Everything the same pod did afterwards (Falco), in time order:
  ```logql
  {namespace="runtime-security", container="falco", rule=~".+"} |= "<pod>"
  ```
  Look for the follow-ups this playbook family covers: credential search (PB-02), memory execution (PB-03),
  API calls with the pod token (PB-04).
- Everything the same user did in the API (all namespaces):
  ```logql
  {job="kube-audit"} |= "\"username\":\"<user>\""
  ```
- If the exec came from a ServiceAccount (`system:serviceaccount:...`), the token was stolen from a workload:
  find which pod holds that ServiceAccount.

## 3. Contain
- **Credential**: if a person's credential is misused, disable the user in Keycloak (ends sessions within 5
  minutes, M5). A break-glass certificate cannot be revoked by Kubernetes: rotate the k3s client CA only in a real
  cluster; in this lab, regenerate personas (`make personas`) and treat the old file as burned.
- **Workload**: isolate without destroying evidence. Apply a deny-all NetworkPolicy to the pod's labels
  (already the default; remove any extra allow rule), and scale the owner to 0 only after collecting what you
  need (`kubectl logs`, `kubectl get pod -o yaml`).

## 4. Remediate (through Git)
Fix the root cause in Git, never with `kubectl edit` (Argo CD would revert it, and the fix would not be
reviewed). Typical fixes: remove a token mount, an over-broad NetworkPolicy, an image with a shell it does not
need. The new pod replaces the one the intruder used.

## 5. Recover and verify
- Argo CD *Synced/Healthy* at the fix commit, the **new** pod running (check the pod name: Synced alone does not
  mean the old pod is gone).
- Re-run the step that worked for the intruder and show that it no longer does.

## 6. Record
Incident file in `incident-response/incidents/` (template: the worked example): timeline from Falco + audit,
decision, Git commit, verification, follow-ups.
