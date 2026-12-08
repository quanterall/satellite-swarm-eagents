# Incidents, withdrawn results and failed runs

Everything that went wrong in the project's test runs, in order, with what was learned and changed. A
technical report should be able to cite this as freely as the successes. Times are the host's local time
(EET, UTC+2), 5 December 2026.

| Time | Run | What happened | Cause | What changed |
|---|---|---|---|---|
| 16:04-16:10 | [simulation-20261205-160430](simulation-20261205-160430/) | The simulation benchmark, at 100,000 and then 1,000,000 satellites, **froze host A**. The host rebooted; its journal ends at 15:51, with no out-of-memory record. | The owners kept each physics step's garbage in their heaps: about 32 KB each in the simulation, against 3.4 KB at rest. At 1,000,000 that is about 32 GB, and host A had about 18 GB free beside the federation's models. Its memory is unified with the GPU's, so it stalled instead of killing the process. | Owners hibernate after each step (about 4 KB again). Every benchmark runs under `bench/guard.sh`: a hard memory cap, a reserve for the host's services, and a watchdog. Larger runs are sized from a 10,000 measurement first. 1,000,000-scale simulations wait for the dedicated host ([phase0-simulation.md](../phase0-simulation.md)). |
| after the reboot | | The federation task runner on host A accepts tasks but runs none (L1 check "3 tiny tasks" fails). | Not established. It may have started before its rootless Docker socket was ready. | Reported to the owner; a restart needs their word. Not related to this project's code. |
| 17:30 | step-2 command results | **Withdrawn** after an external review: the light-owner benchmark's burns had no direction or duration, and the owner of that time accepted them without starting a burn. The published command latencies measured no-op commands. | A benchmark payload that did not match the owner's command schema, and no check of the command's effect. | Benchmark burns are real, and their effect is verified: exact propellant use, a duplicate on repeat, no second effect. Figures re-measured ([phase0-corrections.md](../phase0-corrections.md)). |
| 18:20 | [light-owner-20261205-182023](light-owner-20261205-182023/) | The corrected light-owner benchmark **hung** at 10,000 and was stopped. | The 10,000 step re-sampled satellites the 1,000 step had burned, with the same command keys. They were correctly answered as duplicates, and the benchmark's assertion crashed its client processes. | Command keys include the population; the check measures propellant used during the verification. |
| 19:13 | [stability-20261205-191315](stability-20261205-191315/) | The first stability trial (2,000 satellites, 2 minutes) **failed**: memory grew 17% in a minute, and the step p99 grew from 19 to 75 ms. | The command ledger kept every outcome until its command's deadline, and the trial's goals had one-year deadlines. The per-step prune then scanned an ever-growing ledger. | A command horizon: owners refuse deadlines beyond `command_horizon_s` (1 h), so the ledger stays bounded and exactly-once holds. Pruning every 10 steps. The trial then passed ([stability-20261205-191650](stability-20261205-191650/)). |

## A finding of the power model (Phase 2)

With power and thermal in the physics, the acceptance scenario's station-keeping stopped converging: the
satellites' solar power about balances their compute payload, so a 0.2 N thruster (2.9 kW) could not be paid
for, and the Safety Validator refused the burns (`insufficient_power`). The model was right; the scenario was
not physical. The payload now pauses during burns (`shed_payload_during_burn`), and the acceptance scenario
uses a 0.1 N thruster over 24 simulated hours. All tests pass again
([acceptance run](HISTORY.md), 5 December 2026, evening).

## Phase 2's 100,000-satellite exit-gate runs, stopped by the memory guard

Twice, at 22:33 and 22:44, the 100,000-satellite, 60-minute run with procedures was stopped by the guard's
watchdog: the host's available memory fell below the 4 GB reserve kept for the federation's services, with
the run at 3.81 GB and then 3.46 GB. Nothing else on the host was affected. Between the two, each owner's
in-memory cache of recent outcomes went from 16 entries to 4 (about 2.4 KB less per owner; the store's ledger
answers duplicates). The run does not fit on host A beside the full stack with this reserve. It waits for the
dedicated host, or for a window with some of host A's services stopped.

## Test-suite runs committed with a failure

Three times a commit was made while the full suite had one failing test that passed when run alone. All three were
real defects, found and fixed in the next commit:

| Commit | Suite | Failing test | Cause | Fixed in |
|---|---|---|---|---|
| 3afe549 | 60 of 61 | `owner_supervisor_loss_loses_nobody` | the keeper quarantined satellites while their supervisor was restarting | 73d5468 |
| 44517cc | 67 of 68 | `owner_supervisor_loss_loses_nobody` | the test waited for the old owners, still alive for a moment, instead of the restarted ones | 808c6a0 |
| 545f293 | 78 of 79 | `safety_violation_disables_at_once` (intermittent) | the procedure registry wrote a new status to its table before republishing the snapshot satellites read: a disabled version could still run for a moment | the commit after 545f293 |


## 2026-12-06 08:46: a real-model run stopped by the watchdog, our own doing

`collision-eagent-20261206-083028` (collision avoidance with eagent owners, Qwen3-Coder-Next through pearl,
nominal and battery cases) was stopped by `bench/guard.sh`'s watchdog: the host's free memory fell below
the 4 GB reserve. The run itself peaked at 0.29 GB. The cause was ours: the engine's Docker image was built
(`deploy/engine.sh`) while the run was going, against the rule of one heavy job at a time. The nominal case
had finished (threatened satellite's miss 1,988.7 m, in the console log); its report and the battery case
were lost. Both were run again with nothing beside them.

An earlier stop the same morning (`collision-eagent-20261206-071202`, 07:5x, stand-in model, peak 0.30 GB)
was also the watchdog: no build of ours was running then; the cause was another service on the host.

## 7 December 2026: the J2 model, and an empty release

- **The first J2 model was wrong** (found by the PQCF check, [verification-pqcf.md](../verification-pqcf.md)): 820 km
  off along the track after a day; published in 0.2.0 and 0.3.0. Its results were measured again with the full force
  (0.3.1). Lesson: a model consistent with itself is not therefore correct; check physics against an independent
  reference before publishing results that depend on it.
- **An empty release on GitHub, for about two minutes** (21:44 EET). Publishing 0.3.2, the export refused to run:
  the PQCF gate, run just before, had changed tracked files of this archive. The publishing commands, typed inline,
  went on regardless: they committed the removal of every file and pushed it as GitHub's `main`, tagged `v0.3.2`. Found
  at once by the check after the push (the README not served). Repaired: the archive's changes set aside, the export
  made on a clean tree, a commit restoring the 540 files pushed on top, the tag `v0.3.2` moved to it. The empty
  commit stays in GitHub's history beneath it. Changed: `tools/publish/publish.sh`, which refuses a dirty tree, a
  failed or empty export, or one with more than 10% fewer files than GitHub has, and pushes only with `--push`; and the
  gate's own archive no longer counts as uncommitted code in its manifest.
