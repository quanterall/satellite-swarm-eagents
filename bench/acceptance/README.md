# Phase 0 acceptance (specification §20.2)

```
bench/acceptance/run.sh               # 1,000 satellites, 12 simulated hours
bench/acceptance/run.sh 200 6
```

The eight acceptance tests run as one scenario. It runs twice from scratch, and the second run is compared
with the first (test 8). The scenario is `apps/swarm/test/swarm_acceptance.erl`. A smaller run of it (200
satellites) is part of the test suite (`swarm_acceptance_test`). It runs under [bench/guard.sh](../guard.sh)
and writes `runs/acceptance-<time>/report.json`, with each test's pass or fail and its evidence.
