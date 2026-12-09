#!/usr/bin/env python3
"""scale_run.py REPO RUNDIR POPULATION RATE WALL_S: eSE in Starlink's shape against eSE's own layout at the same size
(comparison A, bench/external_comparison/starlink/README.md). For each layout a local eSE (no token, port 18620),
the constellation scenario at POPULATION satellites and RATE times real time for WALL_S seconds of wall time; then its
metrics series (/metrics: rate held, memory, processes, scheduler run queue, messages) summarised in RUNDIR/report.json."""
import json, os, signal, subprocess, sys, time, urllib.request
repo, rundir, pop, rate, wall = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5])
U = "http://127.0.0.1:18620/v1"
get = lambda p: json.load(urllib.request.urlopen(U + p, timeout=30))
def post(p, body):
    req = urllib.request.Request(U + p, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(req, timeout=120))
def median(xs):
    xs = sorted(x for x in xs if isinstance(x, (int, float)))
    return xs[len(xs) // 2] if xs else None
results = {}
for layout in ("default", "starlink-2026-12-08"):
    env = dict(os.environ, SWARM_API_AUTH="off", SWARM_API_PORT="18620", SWARM_API_DATA_DIR=os.path.join(rundir, "store"))
    ebin = [os.path.join(repo, "_build/default/lib", d, "ebin") for d in os.listdir(os.path.join(repo, "_build/default/lib"))]
    eng = subprocess.Popen(["erl", "-noshell", "+P", "4000000", "-pa", *ebin, "-eval",
                            "{ok,_} = application:ensure_all_started(swarm_api), receive after infinity -> ok end."],
                           env=env, stdout=open(os.path.join(rundir, f"engine-{layout}.log"), "w"), stderr=subprocess.STDOUT)
    try:
        for _ in range(60):
            try: get("/health"); break
            except Exception: time.sleep(1)
        t0 = time.time()
        post("/runs", {"scenario_id": "constellation", "params": {"population": pop, "rate": rate, "layout": layout}})
        rid = get("/runs")["runs"][0]["run_id"]
        while get(f"/runs/{rid}/status")["state"] != "running" and time.time() - t0 < 300:
            time.sleep(1)
        provisioned = time.time() - t0
        time.sleep(wall)
        st = get(f"/runs/{rid}/status")
        m = get(f"/runs/{rid}/metrics")
        n = len(m.get("t_sim_ns", []))
        last = lambda k: (m.get(k) or [None])[-1]
        results[layout] = {
            "population": st.get("population"), "sim_hours": st["sim_time_ns"] / 3.6e12, "rate_now": st.get("sim_rate"),
            "rate_median": median(m.get("sim_rate", [])[n // 4:]),           # the first quarter excluded (start-up)
            "memory_total_mb_last": (last("memory_total_bytes") or 0) / 1e6,
            "memory_per_agent_bytes_median": median(m.get("memory_per_agent_bytes", [])[n // 4:]),
            "processes_last": last("process_count"), "run_queue_median": median(m.get("run_queue", [])[n // 4:]),
            "advance_msgs_per_s_median": median(m.get("msgs_per_s.advance", [])[n // 4:]),
            "samples": n, "wall_s": wall, "provisioning_wall_s": provisioned}
        post(f"/runs/{rid}/stop", {})
    finally:
        eng.send_signal(signal.SIGTERM); eng.wait(timeout=60)
    time.sleep(3)
json.dump({"population": pop, "rate": rate, "wall_s": wall, "layouts": results}, open(os.path.join(rundir, "report.json"), "w"), indent=1)
for k, r in results.items():
    print(f"{k:22s} {r['sim_hours']:6.1f} h simulated in {wall} s | rate median {r['rate_median'] and round(r['rate_median'])}x of {rate}x | "
          f"memory {r['memory_total_mb_last']:.0f} MB, {r['memory_per_agent_bytes_median'] and round(r['memory_per_agent_bytes_median'])} B/agent | "
          f"processes {r['processes_last']} | run queue {r['run_queue_median']} | provisioned in {r['provisioning_wall_s']:.0f} s")
