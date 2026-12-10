# Host inspection and M1 baseline (verified 2026-12-10)

## Hardware
| Item | Value |
|------|-------|
| CPU | Intel Core i5-13400F (13th gen), 10 cores, 16 threads |
| RAM | 32 GB (2 x 16 GB DDR at 2133 MHz; XMP appears to be off) |
| Disk | MSI M450 1 TB NVMe SSD, healthy, about 579 GB free on C: |
| GPU | NVIDIA RTX 5060 Ti (not used by the platform) |
| OS | Windows 11 Pro 10.0.26300 |

The original brief assumed an HDD. The disk is actually an NVMe SSD, so no upgrade is needed.

## WSL2 and Docker
| Check | Result |
|-------|--------|
| WSL | 3.0.5.0, kernel 6.18.58.1-microsoft-standard-WSL2 |
| Distro | Ubuntu 24.04.5 LTS, WSL version 2 |
| .wslconfig | memory=20GB, processors=12, swap=8GB (verified: nproc=12, 19 GiB RAM, 8 GiB swap) |
| Docker | Docker Desktop 4.85.0, engine 29.6.2, WSL integration with Ubuntu-24.04 |
| Single daemon | no dockerd inside Ubuntu; the docker service is inactive |
| Smoke test | `docker run --rm hello-world` passes |

**Why one daemon:** running docker-ce inside Ubuntu alongside Docker Desktop would mean two image caches,
two networks, and k3d clusters that are invisible from one side. Docker Desktop's WSL integration exposes
a single engine to both Windows and Ubuntu.

## eBPF readiness (static checks only; no eBPF programs loaded yet)
| Requirement | Result |
|-------------|--------|
| BTF (`/sys/kernel/btf/vmlinux`) | present, also visible from inside containers |
| CONFIG_BPF / BPF_SYSCALL / BPF_JIT / CGROUP_BPF | y |
| CONFIG_DEBUG_INFO_BTF | y |
| CONFIG_KPROBES / FTRACE_SYSCALLS | y |
| CONFIG_BPF_LSM | y, and "bpf" is in the default CONFIG_LSM list with no `lsm=` override on the kernel command line |
| cgroup v2 | mounted |
| bpffs | mounted in the Docker Desktop VM (`/sys/fs/bpf`) |
| cls_bpf, sch_ingress, geneve, algif_hash | modules; all load successfully in the Docker VM |
| CONFIG_VXLAN | y |
| CONFIG_BPF_KPROBE_OVERRIDE | **not set**: Tetragon's `Override` action is unavailable; use `Sigkill` |

**Conclusion:** the WSL2 kernel meets the static requirements for Falco modern_ebpf, Tetragon and Cilium.
It is not yet proven: eBPF monitoring counts as working only after real kernel events are captured
(this happens in the eBPF module).

Raw evidence: `tests/m1/m1-validation.txt`, `tests/m1/m1-modcheck.txt`.
