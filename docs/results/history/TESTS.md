# Unit-test history

From 5 December 2026, evening, every run of the suite made with [tools/test.sh](../../../tools/test.sh) is
recorded in [tests.jsonl](tests.jsonl): commit, uncommitted changes or not, passed, failed, which failed, how
long. Before that, the counts below come from the commit messages, which state the size of the suite at each
step.

| Commit | Time (EET) | What | Tests |
|---|---|---|---:|
| 57c30ae | 2026-12-05 | Phase 0 step 2: the light owner | 7 |
| 24d1f0a | 16:54 | Phase 0 step 3: simulation clock, physics, memory guard | 20 |
| 52be7dd | 17:09 | Phase 0 step 4: the hierarchy | 26 |
| 7e06ff1 | 17:27 | Phase 0 step 5: the Safety Validator | 37 |
| ac1db76 | 17:55 | Phase 0 step 6: the model budget | 42 |
| cc7642b | 18:02 | Phase 0 step 7: the metrics | 45 |
| 40521ae | 18:11 | Review corrections: owner and physics | 50 |
| 82f1875 | 18:15 | Review corrections: failure domains, store, barrier | 59 |
| 3afe549 | 18:16 | Review corrections: clock checkpoint | 61 (one failing in the full suite, see [INCIDENTS.md](INCIDENTS.md)) |
| 73d5468 | 18:17 | Review corrections: keeper race | 61 |
| 34ff185 | 18:19 | Review corrections: managers and provisioning | 67 |
| bed03b3 | 18:40 | Phase 0 step 8: the acceptance run | 68 |
| 44517cc | 19:00 | Phase 1: step cost | 68 (one failing in the full suite, see [INCIDENTS.md](INCIDENTS.md)) |
| 53adb05 | 19:11 | Phase 1: manager failover, transfers | 70 |

**eagent, the application this project builds on**, has its own suite: 652 tests passed with the changes the
experiment needed (eagent pull request #118, merge e3c6998).
