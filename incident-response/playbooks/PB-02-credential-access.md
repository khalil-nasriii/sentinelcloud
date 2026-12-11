# PB-02: Credential access in a container

| | |
|---|---|
| Alert | `FalcoSecurityEvent` (warning) with `rule_name` = Search Private Keys or Passwords, Read sensitive file untrusted, Find AWS Credentials, Directory traversal monitored file read |
| Typical causes | an intruder hunting for keys, tokens and password files; rarely, a backup or audit tool |

## 1. Triage
1. Falco event: pod, command line (`find ... -name id_rsa`, `grep -r "BEGIN PRIVATE"`, `cat /etc/shadow`), UID.
2. Was there a shell before it (PB-01)? The same pod's Falco events in the previous minutes answer that.
3. **Blind spot to keep in mind**: *Read sensitive file untrusted* fires only on a **successful** open. A pod
   running as non-root (all SentinelCloud workloads) that tries `cat /etc/shadow` is refused by the kernel and
   raises nothing (shown in INC-2026-12-11-01). The search itself (`find`, `grep`) is what you will see.

## 2. Investigate
- What could the process actually read? `kubectl get pod <pod> -o yaml`: mounted Secrets, projected
  ServiceAccount token, Vault Agent files (`/vault/secrets` in hr-api).
- Was anything found used? Look for the next steps:
  - the pod's ServiceAccount in the API audit log: `{job="kube-audit"} |= "system:serviceaccount:<ns>:<sa>"`
  - database logins from unexpected places (CNPG logs in Loki: `{namespace="<ns>", app="hr-db"}`)
  - Vault audit (M5) for the role of that pod.

## 3. Contain
- Rotate whatever the pod could read **before** finishing the investigation:
  - Vault dynamic DB credentials: revoke the lease (`vault lease revoke -prefix database/creds/<role>`), the
    Agent fetches new ones.
  - ServiceAccount tokens are bound to the pod: deleting the pod invalidates them.
  - Static secrets (lab: none in Git) would be rotated at the source.
- Isolate the workload (see PB-01, step 3).

## 4. Remediate (through Git)
Remove what the workload did not need: token mounts (`automountServiceAccountToken: false` on the pod; Kyverno
`restrict-sa-token-automount` refuses application pods without it since INC-2026-12-11-01), Secret volumes,
tools in the image (`find`, shells) through a slimmer base image, and commit.

## 5. Verify and record
As PB-01, steps 5 and 6.
