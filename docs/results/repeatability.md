# Repeatable runs

8 December 2026, host A, through the engine's interface. Code: `swarm_clock` (step hooks, the published time),
`swarm_formations` and `swarm_conj` (`at/1`), run parameter `repeatable`.

## The problem

The clock itself is deterministic: every satellite steps to the same multiples of 30 s behind a barrier, and the
acceptance scenario run twice is bit-identical (DET-001). The formation and conjunction managers were not part of
that. They acted on a timer of half a second of **wall** time, reading the clock at whatever simulated time it had
reached, and their burns were commanded from there. How far the simulation had moved between two ticks depended on
the host's load, so the same parameters gave different runs. Two runs of the same misfire case had peaks of 353 m
and 654 m.

## The change

- **Step hooks.** A clock may be given `on_step` hooks. After each step and its scheduled events they run in the
  clock's process with the step's time, and time waits until they are done.
- **Repeatable runs.** With `repeatable: true` the managers are those hooks. The conjunction manager works at every
  step. The formation manager works every 300 simulated seconds, which is what the wall timer gives at 600x. The wall
  timer then does nothing.
- **The published time.** The clock now publishes its committed time in a table, and `swarm_clock:now/0` reads it
  without a call. Code that runs inside the clock (an event or a hook) may ask for the time; a call would wait on
  itself.
- **Default.** On since 8 December 2026 (the user's decision, after this page). With `repeatable: false` the clock
  never waits for the managers, as before.
- **Owner agents.** With eagent owners (the stand-in or a real model) the agents' runs take wall time outside the
  clock, so those runs repeat only as far as the agents do. Checked: a formation with eagent owners and a relocation
  needing every owner's consent runs in repeatable mode at 600x, the consent completing, and passes.

## Measured

Three formations of ten beside 1,000 satellites under J2 and drag, a misfire on the first, 600x, to 10 simulated
hours. Compared sample by sample (each formation's error and separation every 10 simulated minutes):

| | Two runs, idle host | Idle against loaded (12 busy processes on 20 cores) |
|---|---|---|
| `repeatable: true` | 180 of 180 samples identical; misfire peak 685.7 m both | 180 of 180 identical |
| `repeatable: false` | 182 of 183 identical, 3 mm apart at most (idle, the ticks fall alike) | 42 samples at common times (the rest taken at different times), 9 of them different, up to 4.1 m; misfire peak 504.7 m against 500.6 m by 5.7 h |

Collision scenario, 1,000 satellites, six objects at 200 m, 6 h warning, J2 and drag, 600x, `repeatable: true`, run
twice: the same six events, resolved at the same misses to the millimetre (2,197.602 to 2,200.890 m) with the same
delta-v. Because a plan takes no simulated time in this mode, the burns need no lead: 0.036–0.042 m/s, against
0.047–0.143 m/s without it ([phase5](phase5-perturbations.md#collision-avoidance-on-the-same-physics-8-december-2026)).
The cost: while it plans, the clock waits, and those 7 simulated hours took 89 s of wall time (about 280x, not 600x).

The same collision case with the wall timer is not only unrepeatable but, on a loaded host, unreliable. A plan takes
seconds of wall time, up to an hour of simulated time at 600x. Burns then need a long lead, and a late plan may have
no maneuver left. Host A at a load average of 25–35 on 20 cores (other services), runs alternating between this
branch and main (125fb73):

| Six objects, J2 and drag, 600x, wall timer | Runs with conjunctions left unresolved | Unresolved, of 24 |
|---|---|---|
| main | 2 of 4 | 4 |
| this branch, `repeatable: false` | 3 of 4 | 5 |
| this branch, `repeatable: true` (load 20–23) | 0 of 2, identical to the idle runs | 0 |

Earlier on the same day, at lower load, main passed 4 of 4 and this branch 2 of 4 such runs. Taken together, this
branch's wall-timer mode left conjunctions unresolved in 5 of 8 runs and main in 2 of 8. Runs this few can't tell a
real difference from the load (which no run controls), and none was found in the code; it is not ruled out.

Speed of the formation scenario (100 formations of ten, 1,000 satellites, J2 and drag, 600x, to 5 simulated hours):

| | Before the fix below | After |
|---|---|---|
| `repeatable: true` | 137 s wall (about 130x) | 33 s (about 550x) |
| `repeatable: false` | 40 s, but only 7 history samples in 5 h | 34 s, 27 samples |

## A slowdown from the previous change, found here

With #49 the separation check of the formations' history samples also used the perturbed motion. It propagated both
satellites afresh for every pair and every minute of the interval, so one sample of 100 formations took **4.1 s** of
wall time. With the wall timer the clock did not wait for it, so the samples just came less often (7 in 5 hours instead
of 31). In repeatable mode the clock waited, and the whole run ran at 130x. Each satellite's trajectory over the
interval is now computed once per sample: 0.37 s. The separations and errors of a repeatable run are identical before
and after the fix, in all 3,100 samples.

## Not yet

- **The managers' wall-time mode** stays as it was: as repeatable as the host's load allows.
