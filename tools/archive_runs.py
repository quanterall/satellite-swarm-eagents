#!/usr/bin/env python3
"""Archive benchmark runs into docs/results/history, for the record and the technical report.

    tools/archive_runs.py            archive every run in runs/ not archived yet
    tools/archive_runs.py RUN_DIR    archive one run (called by each bench/*/run.sh at its end)

For each run it keeps what a report needs, not the run's data (profiles, stores, audit logs):
report.json (or the paired reports), manifest.json, the console log and metrics.jsonl, the last two
compressed. It extracts the run's main figures into history/index.jsonl and rewrites history/HISTORY.md.
Runs already archived are left as they are, so it can be run again at any time.
"""
import glob, gzip, json, os, re, shutil, sys

# The history is published with the code: the account's home directory in
# paths becomes "~" (the logs name the run directories and eagent's data).
HOME = os.path.expanduser("~").encode()


def scrub(data):
    return data.replace(HOME + b"/", b"~/").replace(HOME, b"~")

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HIST = os.path.join(REPO, "docs", "results", "history")
INDEX = os.path.join(HIST, "index.jsonl")


def load(path):
    try:
        with open(path) as f:
            return json.load(f)
    except Exception:
        return None


def commit_of(run, manifest, day, time):
    """(commit, uncommitted changes, where the commit came from)."""
    if manifest and manifest.get("commit"):
        return manifest["commit"][:7], manifest.get("uncommitted_changes"), "manifest"
    try:
        with open(os.path.join(run, "console.log"), errors="replace") as f:
            for line in f:
                m = re.match(r"==> (?:eagent )?([0-9a-f]{7})\b", line)
                if m:
                    return m.group(1), None, "console"
    except OSError:
        pass
    # runs before the manifest existed: the latest commit before the run started (it
    # may have had uncommitted changes, which are not known)
    when = f"{day[:4]}-{day[4:6]}-{day[6:]} {time[:2]}:{time[2:4]}:{time[4:]}"
    out = os.popen(f'git -C "{REPO}" log --all -1 --format=%h --before="{when}"').read().strip()
    return (out or None), None, "latest_commit_before_the_run"


def summarize(kind, r):
    """The main figures of a run, by benchmark. Unknown shapes give an empty summary."""
    if not r:
        return {}, None
    try:
        if kind == "eagent-baseline":
            return {str(s["instances"]): {"create_ms_each": round(s["create_ms_per_instance"], 3),
                                          "bytes_per_instance": round(s["per_instance_bytes"]["total"]),
                                          "monitor_checks": s["monitor_window"]["monitor_checks_in_window"],
                                          "monitor_mailbox_peak": s["monitor_window"]["eagent_monitor_queue"]}
                    for s in r["steps"]} | {"eagent": r.get("eagent_commit")}, None
        if kind == "light-owner":
            out = {}
            for s in r["steps"]:
                c = s["commands"]
                out[str(s["instances"])] = {"bytes_per_owner": round(s["per_owner_bytes"]["total"]),
                                            "telemetry_updates_per_s": round(s["telemetry_round"]["updates_per_s"]),
                                            "command_p50_us": c["latency_us"]["p50"], "command_p99_us": c["latency_us"]["p99"],
                                            "burns_verified": (s.get("burns_verified") or {}).get("burned_exactly_once"),
                                            "restart_p50_us": s["recovery"]["restart_us"]["p50"]}
            return out, None
        if kind == "simulation":
            return {str(p["instances"]): {"coast_step_p50_ms": p["coast"]["step_ms_p50"],
                                          "burn_step_p50_ms": p["burning"]["step_ms_p50"],
                                          "sim_s_per_wall_s": round(p["coast"]["sim_s_per_wall_s"])}
                    for p in r["populations"]}, None
        if kind == "hierarchy":
            return {str(p["instances"]): {"provision_ms": p["provision"]["ms"],
                                          "goal_round_ms": [round(x) for x in p["goal_round_ms"]],
                                          "step_ms": [round(x) for x in p["step_ms"]],
                                          "bytes_per_satellite": round(p["memory_per_satellite_bytes"])}
                    for p in r["populations"]}, None
        if kind == "safety":
            return {str(p["instances"]): {"burst100_per_s": round(p["burst_100pct"]["per_s"]),
                                          "burst100_p99_us": p["burst_100pct"]["latency_us"]["p99"],
                                          "validator_processing_p50_us": p["validator"]["processing_us"]["p50"]}
                    for p in r["populations"]}, None
        if kind == "model-budget":
            return {f'{x["instances"]}@{x["fraction"]}/{x.get("pattern", "spread")}':
                    {"affected": x["satellites_affected"], "questions": x["questions_asked"], "analyses": x["analyses"]}
                    for x in r["runs"]}, None
        if kind == "acceptance":
            return {"passed": r["passed"], "total": r["total"], "population": r["population"]}, r["passed"] == r["total"]
        if kind == "stability":
            return {"checks": r["checks"], "steps": r["steps"], "step_p99_ms": r["step_ms"]["p99"],
                    "memory_drift": r["memory"]["drift"], "goals": r["goals"]["count"]}, r["pass"]
    except (KeyError, TypeError, IndexError):
        pass
    return {}, None


def archive(run):
    name = os.path.basename(run.rstrip("/"))
    if name == "metrics-pair":          # made by hand without a timestamp: its first run's
        name = "metrics-pair-20261205-180116"
    m = re.match(r"(.+)-(\d{8})-(\d{6})$", name)
    if not m:
        return None
    kind, day, time = m.groups()
    dest = os.path.join(HIST, name)
    if os.path.exists(os.path.join(dest, ".archived")):
        return None
    os.makedirs(dest, exist_ok=True)
    reports = sorted(glob.glob(os.path.join(run, "*.json")))
    for f in reports:
        with open(f, "rb") as i, open(os.path.join(dest, os.path.basename(f)), "wb") as o:
            o.write(scrub(i.read()))
    for f in ("console.log", "metrics.jsonl"):
        src = os.path.join(run, f)
        if os.path.exists(src):
            with open(src, "rb") as i, gzip.open(os.path.join(dest, f + ".gz"), "wb") as o:
                o.write(scrub(i.read()))
    for f in glob.glob(os.path.join(run, "*.jsonl")):          # metrics-pair's snapshots
        if os.path.basename(f) != "metrics.jsonl":
            with open(f, "rb") as i, gzip.open(os.path.join(dest, os.path.basename(f) + ".gz"), "wb") as o:
                o.write(scrub(i.read()))
    manifest = load(os.path.join(run, "manifest.json"))
    report = load(os.path.join(run, "report.json"))
    commit, dirty, source = commit_of(run, manifest, day, time)
    summary, passed = summarize(kind, report)
    entry = {"run": name, "benchmark": kind, "date": f"{day[:4]}-{day[4:6]}-{day[6:]}",
             "time": f"{time[:2]}:{time[2:4]}:{time[4:]}", "commit": commit, "commit_source": source,
             "uncommitted_changes": dirty,
             "host": (manifest or {}).get("host"), "guard": (manifest or {}).get("guard"),
             "report": bool(report) or kind == "metrics-pair", "pass": passed, "summary": summary,
             "files": sorted(os.listdir(dest))}
    with open(INDEX, "a") as f:
        f.write(json.dumps(entry) + "\n")
    open(os.path.join(dest, ".archived"), "w").close()
    return entry


def write_markdown():
    entries = [json.loads(l) for l in open(INDEX)] if os.path.exists(INDEX) else []
    entries.sort(key=lambda e: (e["date"], e["time"]))
    lines = ["# Run history", "",
             "Every benchmark run of this project, in order, generated by `tools/archive_runs.py` from",
             "[index.jsonl](index.jsonl). Each run's directory holds its raw report, manifest (from 5 December 2026,",
             "evening), console log and metrics. Runs that ended without a report are listed in",
             "[INCIDENTS.md](INCIDENTS.md); unit-test runs in [TESTS.md](TESTS.md).", "",
             "| Date | Time | Benchmark | Commit | Report | Pass | Main figures |", "|---|---|---|---|---|---|---|"]
    for e in entries:
        figs = json.dumps(e["summary"], separators=(",", ":"))
        if len(figs) > 300:
            figs = figs[:297] + "..."
        p = {True: "pass", False: "FAIL", None: ""}[e.get("pass")]
        mark = {"manifest": "", "console": "", "latest_commit_before_the_run": "≤"}.get(e.get("commit_source"), "")
        lines.append(f'| {e["date"]} | {e["time"]} | {e["benchmark"]} | {mark}{e["commit"] or "?"}'
                     f'{"+" if e.get("uncommitted_changes") else ""} | [{"yes" if e["report"] else "no"}]({e["run"]}/) | {p} | `{figs}` |')
    lines += ["", "- `+` after the commit: the run was made with uncommitted changes in the working tree.",
              "- `≤` before the commit: a run from before the manifest existed; the commit is the latest one before the run",
              "  started, and the working tree may have had uncommitted changes.",
              "- Times are the host's local time (EET, UTC+2)."]
    with open(os.path.join(HIST, "HISTORY.md"), "w") as f:
        f.write("\n".join(lines) + "\n")


def main():
    os.makedirs(HIST, exist_ok=True)
    runs = sys.argv[1:] or sorted(glob.glob(os.path.join(REPO, "runs", "*")))
    new = [e for e in (archive(r) for r in runs if os.path.isdir(r)) if e]
    write_markdown()
    print(f"archived {len(new)} run(s); history: {os.path.relpath(HIST, REPO)}")


if __name__ == "__main__":
    main()
