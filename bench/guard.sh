# bench/guard.sh — sourced by every bench/*/run.sh.
#
# A benchmark must never take memory the host's other services need. On
# 2026-12-05 a 1,000,000-satellite run on host A, beside the federation's
# models, used the host's last free memory and the host froze. Since then
# every benchmark node runs under three guards:
#
#   1. A hard cap. The node runs in a systemd scope with MemoryMax and no
#      swap: past the cap, the kernel kills the benchmark, nothing else.
#        SSE_MEM_MAX_GB   the cap (default 4)
#   2. A reserve. The run starts only if the host has the cap plus the
#      reserve available (MemAvailable), so the services keep the reserve
#      even with the benchmark at its cap.
#        SSE_RESERVE_GB   memory kept free for everything else (default 4)
#   3. A watchdog. Every 0.5 s it reads MemAvailable; below the reserve, from
#      whatever cause, it stops the benchmark's scope and says so.
#
# guarded_run COMMAND... runs the command under all three and, at the end,
# prints the scope's peak memory (memory.peak, sampled every 0.5 s) as "guard: peak ... GB".

SSE_MEM_MAX_GB="${SSE_MEM_MAX_GB:-4}"
SSE_RESERVE_GB="${SSE_RESERVE_GB:-4}"

mem_available_gb() { awk '/^MemAvailable:/ {printf "%d", $2 / 1048576}' /proc/meminfo; }

guarded_run() {
    local unit="sse-bench-$$-$RANDOM" avail need
    avail=$(mem_available_gb)
    need=$((SSE_MEM_MAX_GB + SSE_RESERVE_GB))
    if (( avail < need )); then
        echo "guard: refusing to start: ${avail} GB available, the run needs its cap ${SSE_MEM_MAX_GB} GB" \
             "plus the reserve ${SSE_RESERVE_GB} GB = ${need} GB" >&2
        return 3
    fi
    echo "guard: cap ${SSE_MEM_MAX_GB} GB, reserve ${SSE_RESERVE_GB} GB, ${avail} GB available, scope ${unit}"
    local cg="/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/app.slice/${unit}.scope"
    local peakfile
    peakfile=$(mktemp)
    (   # the watchdog; it also keeps the scope's peak, which goes with the scope when it ends
        for _ in $(seq 50); do [ -d "$cg" ] && break; sleep 0.1; done
        while [ -d "$cg" ]; do
            cat "$cg/memory.peak" > "$peakfile" 2>/dev/null || true
            if (( $(mem_available_gb) < SSE_RESERVE_GB )); then
                echo "guard: host memory below the reserve (${SSE_RESERVE_GB} GB): stopping the benchmark" >&2
                systemctl --user kill --signal=KILL "${unit}.scope"
                break
            fi
            sleep 0.5
        done
    ) &
    local watchdog=$! rc=0 peak
    systemd-run --user --scope -q --unit="$unit" \
        -p MemoryMax="${SSE_MEM_MAX_GB}G" -p MemorySwapMax=0 "$@" || rc=$?
    kill "$watchdog" 2>/dev/null || true
    peak=$(cat "$peakfile" 2>/dev/null || true)
    rm -f "$peakfile"
    [ -n "$peak" ] && awk -v p="$peak" 'BEGIN {printf "guard: peak %.2f GB (sampled every 0.5 s)\n", p / 1073741824}'
    (( rc == 137 )) && echo "guard: the benchmark was killed at its memory cap or by the watchdog" >&2
    return $rc
}

# write_manifest RUN_DIR: the benchmark manifest (specification §22.2, Appendix F)
# written into every run: which host, which build, under which guard.
write_manifest() {
    local dir="$1" repo
    repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    python3 - "$dir/manifest.json" "$repo" "$SSE_MEM_MAX_GB" "$SSE_RESERVE_GB" <<'PY'
import json, os, platform, subprocess, sys, datetime
out, repo, cap, reserve = sys.argv[1:5]
def sh(*c):
    try: return subprocess.run(c, capture_output=True, text=True, timeout=30).stdout.strip()
    except Exception: return None
# the paths that differ from the commit (git status --porcelain: "XY path"), the run archive left out
changed = [l.split(None, 1)[-1] for l in (sh("git", "-C", repo, "status", "--porcelain", "--untracked-files=no") or "").splitlines()
           if l.strip() and not l.split(None, 1)[-1].startswith("docs/results/history/")]
cpu = {}
models = []
for l in (sh("lscpu") or "").splitlines():
    k, _, v = l.partition(":")
    cpu.setdefault(k.strip(), v.strip())
    if k.strip() == "Model name":
        models.append(v.strip())        # a big.LITTLE CPU lists each core type
osr = {}
try:
    for l in open("/etc/os-release"):
        k, _, v = l.strip().partition("=")
        osr[k] = v.strip('"')
except OSError:
    pass
mem_kb = next((int(l.split()[1]) for l in open("/proc/meminfo") if l.startswith("MemTotal:")), None)
avail_kb = next((int(l.split()[1]) for l in open("/proc/meminfo") if l.startswith("MemAvailable:")), None)
m = {
  "written_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
  "host": os.environ.get("SSE_HOST_LABEL", "host-a"),     # a label, not the machine name (published)
  "cpu_models": models, "cpus": os.cpu_count(),
  "ram_gib": round(mem_kb / 1048576, 1) if mem_kb else None,
  "ram_available_gib_at_start": round(avail_kb / 1048576, 1) if avail_kb else None,
  "load_average_at_start": os.getloadavg(),
  "os": osr.get("PRETTY_NAME"), "kernel": platform.release(), "arch": platform.machine(),
  "erlang_otp": sh("erl", "-noshell", "-eval", 'io:format("~s", [erlang:system_info(otp_release)]), halt().'),
  "commit": sh("git", "-C", repo, "rev-parse", "HEAD"),
  # what differs from the commit, the run archive itself (docs/results/history) left out: a run
  # whose code was committed reads false, and the paths say what was not
  "uncommitted_paths": changed,
  "uncommitted_changes": bool(changed),
  "guard": {"mem_max_gb": float(cap), "reserve_gb": float(reserve)},
  "shared_host_note": "host A also serves the federation's models during these runs",
}
json.dump(m, open(out, "w"), indent=1)
PY
}
