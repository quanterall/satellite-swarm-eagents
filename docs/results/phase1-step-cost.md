# Phase 1: where a clock step's time goes

**5 December 2026**, host A beside the federation's models, under the memory guard. Scripts:
[bench/profile](../../bench/profile).

After the corrections, a clock step with summaries at 100,000 satellites took 160-198 ms, against 81-110 ms
before ([phase0-corrections.md](phase0-corrections.md)). This is why.

## Profiles

**`eprof`, 10,000 satellites, five steps:**
- **Owners:** about 17 µs of CPU per owner per step. Most is real work: orbit propagation (`norm`, `dot`,
  `stumpff`), hibernating and waking (about 2 µs), the result checks, the summary, the metrics counters.
  The mean altitude for the summary was computed three times.
- **Steppers:** per-owner ETS lookups on the first attempt, and the partition table's name built with
  `list_to_atom(integer_to_list(N))` on every call. Owners did the same for their store table on every
  write.
- **Cluster managers:** for every summary, the times waiting were listed and filtered, and empty alert-kind
  maps were merged.

**Microstate accounting, 100,000 satellites, five steps (134 ms each):**

| Normal schedulers (20) | Share |
|---|---:|
| running code | 66% |
| garbage collection | 11% |
| other | 8% |
| auxiliary work | 4% |
| idle | 11% |

## What it means

**The step is CPU-bound and evenly spread.** The 20 schedulers are 89% busy, with no idle core waiting on a
serial process. A step costs about 24 µs of CPU per satellite, all included: the owner, its stepper, its
managers, the store, garbage collection. The corrections added real work:
- the store's snapshots;
- the result and input checks;
- the per-owner barrier;
- the procedure check;
- the altitude in the summaries.

That cost grows linearly. At that rate, 1,000,000 satellites would take about 1.3 s per 30-second step on 20
cores, about 23 times faster than real time.

**Removed anyway, as waste:**
- table names and the partition count are precomputed once (`persistent_term`);
- the stepper's first attempt sends straight from the member list;
- the altitude is computed once per summary;
- managers skip the older-time flush and empty merges.

With these, the 100,000-satellite step measured 153-194 ms, against 160-198 ms. That is within this shared
host's noise (7-17% between identical runs), so the gain is small. Garbage collection (11%) is the next
candidate.
