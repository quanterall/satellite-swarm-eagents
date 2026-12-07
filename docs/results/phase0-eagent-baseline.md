# Phase 0, step 1: the full eagent instance, as released

**Measured 5 December 2026** on eagent 0.3.1 (commit 8d1f9a4). One node, Erlang/OTP 27, 20 schedulers.
The host was an NVIDIA DGX Spark (GB10, 20 Arm cores, 128 GB unified memory) serving the federation's models
during the run. Harness: [bench/eagent_baseline](../../bench/eagent_baseline). Raw reports:
[data/](data/).

**The case measured is the quiet one.** Every instance has six ranged metrics, one in-range sample of each and
its monitor running every minute. No alert opens, no model is asked and no procedure runs. These figures are
the floor of what an instance costs, not a workload.

## Results

| Instances | Create, ms each | Memory per instance | of which ETS | of which processes | Disk per instance | One scan of all instances | Monitor checks in the window | Peak monitor mailbox | Peak processes | Peak scheduler use | Node memory |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 100 | 0.17 | 4.2 KB | 3.1 KB | 0.6 KB | 881 B | 0.3 ms | 100 of 100 | 1 | 212 | 0.1% | 111 MB |
| 1,000 | 0.18 | 7.0 KB | 3.5 KB | 3.1 KB | 881 B | 2.3 ms | 1,000 of 1,000 | 0 | 213 | 0.1% | 151 MB |
| 10,000 | 0.74 | 3.2 KB | 1.6 KB | 1.4 KB | 881 B | 50 ms | 10,000 of 10,000 | 9,951 | 213 | 0.8% | 248 MB |
| 100,000 | **8.9** | 9.0 KB | 1.5 KB | 7.3 KB | 881 B | **648 ms** | 100,000 of 100,000 | **50,795** | **37,689** | **72%** | 1.12 GB |

- **The window** was 70 s at 100 and 1,000, and 90 s at 10,000 and 100,000. "Memory per instance" is the growth
  of `erlang:memory(total)` after a full garbage collection, divided by the instances. At 100,000 it includes
  the monitor's queued messages, which is why the process share grows.
- **Agent processes:** each started agent is one process of 4,040 bytes. Starting one took 0.5 ms at 1,000
  instances and **13 ms at 100,000** (1,000 agents started in 13.3 s).

## What it shows

**Memory is not the limit.** An instance costs 3–9 KB in the node and 881 bytes on disk. At that rate 1,000,000
instances need roughly 10 GB, which fits on one DGX Spark beside its models. This corrects the project's first
review of eagent (docs/DECISIONS.md), which expected the resident cost to be the problem.

**Four algorithms are the limit.** All four grow with the population, and each one is in a single process:

1. **Creating an instance is O(N).** `device_profiles` finds the new instance's dependents with
   `eagent_owners:related/2`, which scans every profile. Creating N instances is therefore O(N²): 0.17 ms each
   at 100, 8.9 ms each at 100,000. Creating 100,000 took 13.4 minutes, one core at 100%. At 1,000,000 it
   would take about a day.
2. **Starting an agent is O(N).** Building its prompt merges all profiles (`with_peers/1`) and scans them for
   related owners: 13 ms per agent at 100,000.
3. **The monitor's tick wakes every instance at once.** Every 30 s, every instance that is due starts a check in
   the same moment: 37,689 processes at the peak. Each check reports back to the single `eagent_monitor`
   process, whose mailbox reached 50,795 messages and scheduler use 72%. All checks still completed within
   the window, but this exceeds the specification's queue bound (10,000 messages, §23.5) and is the first thing
   that will fail as load grows.
4. **The monitor lists and fetches every instance on every tick**, through `device_profiles`: 648 ms per scan
   at 100,000, every 30 s. At 1,000,000 it would be about 6.5 s per tick.

## What changes in eagent

These are eagent changes, made in eagent's repository and measured again with this harness:

- **Index dependents** in `device_profiles`: keep a reverse map of `depends_on`, updated on put and delete,
  so creating an instance is O(1) in the population.
- **Prompt from the instance's own relations**: look up only the related owners, not a merge of all profiles.
- **Spread the monitor's checks**: give each instance its own phase within its period, so the load is even
  over time; report results in batches; and keep the schedule in the monitor, not a full scan per tick.
- **Then measure the light satellite owner** (Phase 0, step 2) against the corrected full instance.

The aim is that the same harness shows O(1) creation, a flat mailbox and an even check load at 100,000,
and then a measured 1,000,000.

## After the eagent fixes (eagent e3c6998, 5 December 2026)

The four fixes above are in eagent's `main` (pull request #118, merge e3c6998). The same harness, same host. The 1,000 to 100,000 run was made from the branch's working tree just before its commit db909ab, which is
why its report names the previous commit. The two 1,000,000 runs name db909ab.

| Instances | Create, ms each | Creating all | Memory per instance | Monitor checks in the window | Peak monitor mailbox | Peak processes | Peak scheduler use | Node memory |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1,000 | 0.16 | 0.2 s | 4.8 KB | 1,000 of 1,000 (90 s) | 0 | 213 | 0.2% | 0.15 GB |
| 10,000 | 0.21 | 2 s | 4.2 KB | 10,000 of 10,000 (90 s) | 0 | 218 | 0.3% | 0.24 GB |
| 100,000 | 0.30 | 27 s | 4.1 KB | 100,000 of 100,000 (90 s) | 1,638 | 1,622 | 1.1% | 1.0 GB |
| 1,000,000 | 0.33 | 5.4 min | 5.2 KB | **585,000** of 1,000,000 (120 s) | 5,000 | 4,991 | 7.1% | 7.4 GB |
| 1,000,000, 20,000 starts per tick | 0.35 | 5.8 min | 5.4 KB | **1,000,000** of 1,000,000 (120 s) | **20,000** | 20,102 | 10.4% | 10.8 GB |

- **Agent processes:** starting 1,000 agents took 29 ms at 100,000 instances and 35 ms at 1,000,000.
  Before the fixes, it took 13.3 s at 100,000.
- **Creating an instance** no longer depends on the population: 0.16 ms at 1,000, 0.33 ms at 1,000,000.
  Before the fixes, it was 8.9 ms at 100,000, and 1,000,000 would have taken about a day.

**1,000,000 instances run on one node, in about 5 GB.** Two limits remain, both in the monitor's settings
rather than in its design:

- **With the default cap** of 5,000 check starts per one-second tick, the monitor makes about 4,900 checks per
  second. Checking every instance every minute at 1,000,000 needs 16,700 per second, so each instance is
  checked about every 3.4 minutes instead. The CPU is not the limit: peak scheduler use was 7%.
- **With the cap at 20,000**, it keeps up: every instance was checked within the window. But each tick then
  starts its checks in one burst, and the monitor's mailbox peaks at 20,000 messages. That is twice the
  specification's bound (§23.5). The next eagent change: a shorter tick (for example 250 ms) with the same
  starts per second, so each burst is a quarter of the size.

**Listing every instance is still O(N):** `list_profiles` plus a fetch of each took 7.6-8.7 s at 1,000,000.
The monitor no longer does it, but the dashboard's and API's instance lists do. They need paging before an
operator opens them at this scale.
