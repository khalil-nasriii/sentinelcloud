# PB-04: A workload contacted the Kubernetes API

| | |
|---|---|
| Alert | `FalcoApiContactFromWorkload` (warning) |
| Falco rule | Contact K8S API Server From Container (Notice), tuned in `security/falco/sentinel-rules.yaml` |
| Expected sources (not alerted) | platform namespaces (kube-system, kyverno, cert-manager, cnpg-system, monitoring, gitops, security) and the CloudNativePG instance manager |

Application pods do not call the API: hr-api runs with `automountServiceAccountToken: false`, and since
INC-2026-12-11-01 Kyverno (`restrict-sa-token-automount`) refuses any pod in production, development or sec-lab
that would get an API token, except the CloudNativePG instances (ServiceAccount `hr-db`). A connection from
anywhere else means a stolen or unexpected token is being tried.

## 1. Triage
1. Falco event: pod, process, destination (`fd.name`, e.g. `10.42.2.55:54046->10.43.0.1:443`).
   The rule fires on the `connect()` itself: a connection that a NetworkPolicy then blocks still alerts
   (shown in the INC-2026-12-11-01 verification). That is intended: the attempt is the signal.
2. Audit log: did a request arrive, with which identity, and what was the answer?
   ```logql
   {job="kube-audit"} |= "system:serviceaccount:<namespace>:"
   ```
   403 = the identity had no rights (damage limited); 200 = assume the data in that response is disclosed.

## 2. Investigate
- `kubectl auth can-i --list -n <ns> --as=system:serviceaccount:<ns>:<sa>`: what the token could do.
- Which NetworkPolicy allowed the connection (`kubectl -n <ns> get netpol`)? By default every namespace denies
  egress except DNS (stage 10).
- What came before (PB-01: shell? PB-02: token read?).

## 3. Contain and remediate (through Git)
- Delete the pod (its projected token dies with it).
- In Git: `automountServiceAccountToken: false` on the ServiceAccount **and** the pod template, remove any
  egress rule to the API server, and remove RoleBindings the workload does not need. Commit, push, wait for the
  new pod. (In the application namespaces Kyverno already refuses a pod template without the pod-level setting;
  if a token was mounted anyway, check the policy is in `Deny` mode and whether the ServiceAccount is on its
  allow-list.)

## 4. Verify and record
No token in the new pod (`ls /var/run/secrets/kubernetes.io/serviceaccount` fails), TCP to the API blocked,
audit log quiet for that ServiceAccount. Record as in PB-01.
