# ADR 0002: eBPF tooling on the WSL2 kernel (gate result)

- Status: accepted (2026-12-10)
- Evidence: `tests/m1/` (static checks), `tests/ebpf-gate/results/` (runtime checks, part B)

## Question
Can Tetragon, Falco and later Cilium/Hubble run on this machine's kernel (WSL2 6.18.58.1-microsoft-standard,
which is also the Docker Desktop VM kernel and therefore the k3d node kernel)? Or do we need a separate Linux VM?

## What was tested
Everything ran in throwaway containers on Docker Desktop. The test workload had `--network none` and only
read files inside its own container.

| Gate | Test | Result |
|------|------|--------|
| A (M1) | BTF, kernel config, modules (`cls_bpf`, `sch_ingress`, `geneve`), bpffs, BPF LSM in the LSM list | PASS (static) |
| B1 | `bpftool feature probe kernel` | PASS: kprobe, tracing, lsm, sched_cls, cgroup_skb programs; ringbuf, lpm_trie maps; `bpf_send_signal` helper; BTF and module BTF |
| B2 | Tetragon v1.8.0 standalone: observe `cat /etc/shadow` in another container | PASS: `process_exec` events with the full command line |
| B3 | Tetragon `TracingPolicy` with a `Sigkill` action on reads of `/tmp/sentinel-canary` | PASS: the read was killed in-kernel (exit 137). Reading a control file was unaffected (exit 0) |
| B4 | Falco 0.45.2, `modern_ebpf` engine | PASS: "Opening 'syscall' source with modern BPF probe". Alerts: *Terminal shell in container* (Notice) and *Read sensitive file untrusted* (Warning) |

These are real kernel events captured by the tools, not configuration checks.

## Decision
- **No dedicated Linux VM.** Run the eBPF tools on the Docker Desktop / WSL2 kernel.
- Tetragon enforcement uses `Sigkill`. `Override` is unavailable (`CONFIG_BPF_KPROBE_OVERRIDE` is not set).
- Cilium (CNI) and Hubble go in a **separate, disposable k3d cluster** (`ebpf-lab`) for the eBPF module.
  The core `sentinel` cluster keeps flannel, so the main platform is never rebuilt for a CNI experiment.

## Known limitations found
- Falco logged `failed to determine tracepoint 'syscalls/sys_enter_connect'`: some syscall tracepoints are
  missing in the WSL kernel. Falco fell back and the tested rules fired. Network rules may be weaker. Re-test
  outbound-connection rules in M9.
- Falco could not use BPF iterators because it was not running in the root PID namespace. In Kubernetes it
  will run with `hostPID`.
- The kernel is managed by WSL (`wsl --update`). A WSL update can change eBPF behaviour. Re-run
  `tests/ebpf-gate/gate.sh` after any WSL update (it takes about 2 minutes).
