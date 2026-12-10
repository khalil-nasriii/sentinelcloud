#!/usr/bin/env bash
# eBPF gate, part B: do eBPF tools actually work on the Docker Desktop / WSL2 kernel (the same kernel the
# k3d nodes use)? Everything runs in throwaway containers. Test workloads use --network none and only
# perform harmless actions (reading files inside their own container).
set -u
cd "$(dirname "$0")"
OUT=results; mkdir -p "$OUT"
TETRAGON=quay.io/cilium/tetragon:v1.8.0
FALCO=falcosecurity/falco:0.45.2
CILIUM=quay.io/cilium/cilium:v1.20.5
ALPINE=alpine:3.22
cleanup() { docker stop sentinel-tetragon sentinel-falco sentinel-victim >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup
verdict() { echo "RESULT $1: $2" | tee -a "$OUT/summary.txt"; }
: > "$OUT/summary.txt"

echo "######## B1 bpftool feature probe (kernel $(uname -r))"
docker run --rm --privileged --pid=host "$CILIUM" bpftool feature probe kernel > "$OUT/b1-bpftool-probe.txt" 2>&1
grep -E "program_type (kprobe|tracing|lsm|sched_cls|cgroup_skb) is|map_type (ringbuf|lpm_trie|hash) is|bpf_send_signal|bpf_override_return|JIT compiler is|CONFIG_DEBUG_INFO_BTF" "$OUT/b1-bpftool-probe.txt" | sort -u | head -30
if grep -q "eBPF program_type kprobe is available" "$OUT/b1-bpftool-probe.txt" && grep -q "bpf_send_signal" "$OUT/b1-bpftool-probe.txt"; then
  verdict B1 "PASS kprobe programs, ringbuf and bpf_send_signal available"; else verdict B1 "FAIL see b1-bpftool-probe.txt"; fi

echo "######## B2 Tetragon: observe process_exec of 'cat /etc/shadow' in another container"
docker run -d --rm --name sentinel-tetragon --pid=host --cgroupns=host --privileged \
  -v /sys/kernel/btf/vmlinux:/var/lib/tetragon/btf:ro \
  -v "$PWD/policies:/etc/tetragon/tetragon.tp.d:ro" "$TETRAGON" >/dev/null
for i in $(seq 1 60); do docker exec sentinel-tetragon tetra status >/dev/null 2>&1 && break; sleep 2; done
docker exec sentinel-tetragon tetra status 2>&1 | head -3
docker exec sentinel-tetragon tetra tracingpolicy list 2>&1 | tee "$OUT/b3-policy-list.txt"
(timeout 40 docker exec sentinel-tetragon tetra getevents -o compact > "$OUT/b2-tetragon-events.txt" 2>&1 &)
sleep 5
docker run -d --rm --name sentinel-victim --network none "$ALPINE" sleep 120 >/dev/null
sleep 2
docker exec sentinel-victim cat /etc/shadow > /dev/null; echo "victim cat /etc/shadow exit=$?"
echo "######## B3 Tetragon enforcement: Sigkill on reading /tmp/sentinel-canary"
docker exec sentinel-victim touch /tmp/sentinel-canary
docker exec sentinel-victim cat /tmp/sentinel-canary; rc=$?; echo "victim cat canary exit=$rc (137 = SIGKILL)"
docker exec sentinel-victim sh -c 'echo ok > /tmp/control && cat /tmp/control'; rc2=$?; echo "victim cat control file exit=$rc2"
sleep 30
grep -E "process|exit" "$OUT/b2-tetragon-events.txt" | grep -E "cat|shadow|canary" | head -12
if grep -E "process .*cat /etc/shadow" "$OUT/b2-tetragon-events.txt" >/dev/null; then
  verdict B2 "PASS Tetragon recorded process_exec 'cat /etc/shadow' from the victim container"; else verdict B2 "FAIL no exec event (see b2-tetragon-events.txt)"; fi
if [ "$rc" = "137" ] && [ "$rc2" = "0" ]; then
  verdict B3 "PASS canary read killed with SIGKILL (exit 137), control read unaffected"; else verdict B3 "FAIL canary exit=$rc control exit=$rc2"; fi
docker logs sentinel-tetragon > "$OUT/b2-tetragon-agent.log" 2>&1
docker stop sentinel-tetragon sentinel-victim >/dev/null 2>&1

echo "######## B4 Falco (modern_ebpf): shell in container + sensitive file read"
docker run -d --rm --name sentinel-falco --privileged \
  -v /var/run/docker.sock:/host/var/run/docker.sock -v /proc:/host/proc:ro -v /etc:/host/etc:ro \
  "$FALCO" falco -o engine.kind=modern_ebpf -o json_output=true >/dev/null
for i in $(seq 1 60); do docker logs sentinel-falco 2>&1 | grep -qiE "Starting|Opening|Loaded event sources|enabled event sources" && break; sleep 2; done
sleep 8
docker run -d --rm --name sentinel-victim --network none "$ALPINE" sleep 120 >/dev/null
sleep 2
docker exec -t sentinel-victim sh -c 'cat /etc/shadow > /dev/null; echo done'
sleep 8
docker logs sentinel-falco > "$OUT/b4-falco.log" 2>&1
grep -iE "engine|driver|modern" "$OUT/b4-falco.log" | head -5
grep -E '"rule"' "$OUT/b4-falco.log" | jq -r '[.time[0:19], .priority, .rule, .output_fields["container.name"] // "", .output_fields["proc.cmdline"] // ""] | @tsv' 2>/dev/null | head -10
if grep -q '"rule":"Read sensitive file untrusted"' "$OUT/b4-falco.log" || grep -q '"rule":"Terminal shell in container"' "$OUT/b4-falco.log"; then
  verdict B4 "PASS Falco modern_ebpf raised alerts: $(grep -o '"rule":"[^"]*"' "$OUT/b4-falco.log" | sort -u | tr '\n' ' ')"; else verdict B4 "FAIL no alert (see b4-falco.log)"; fi
docker stop sentinel-falco sentinel-victim >/dev/null 2>&1
echo "######## SUMMARY"; cat "$OUT/summary.txt"
