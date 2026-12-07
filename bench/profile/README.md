# Profiling a clock step

Two scripts used to find where a step's time goes. They are not benchmarks: run them by hand, under the
memory guard.

```
cd satellite-swarm-eagents && rebar3 compile && erlc -o /tmp bench/profile/*.erl
. bench/guard.sh
SSE_MEM_MAX_GB=2 guarded_run erl -noshell -pa /tmp -pa _build/default/lib/*/ebin +P 2000000 -eval 'prof:main().'
SSE_MEM_MAX_GB=3 guarded_run erl -noshell -pa /tmp -pa _build/default/lib/*/ebin +P 2000000 -eval 'acc:main().'
```

- **`prof`:** 10,000 satellites with their managers; `eprof` over five steps on the cluster managers, on the
  clock and steppers, and on 300 owners.
- **`acc`:** 100,000 satellites; microstate accounting (`msacc`) over five steps: how the schedulers spend
  the time.
