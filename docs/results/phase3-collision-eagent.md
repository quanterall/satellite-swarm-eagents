# Collision avoidance with eagent owners and approvals

6 December 2026, host A, under `bench/guard.sh`. Harness: `bench/collision_eagent` (the eagent set-up of
`bench/eagent_ops`). The same encounter as [phase3-collision-avoidance.md](phase3-collision-avoidance.md):
a debris object 200 m from one satellite of a cluster of 10, 24 hours ahead (2 hours in `short`), target
2,000 m, 1,000 satellites, every satellite and cluster with a full eagent instance.

## What changes with eagent in the loop

1. The cluster manager screens and plans as before, then **asks each satellite's eagent** to make its part of
   the plan ("CONJUNCTION ... burn direction=prograde duration_s=137").
2. The satellite's **agent checks its satellite** (battery, propellant, through eagent's metric store) and sends
   the burn to the satellite's API; **eagent holds the write for the owner's approval**.
3. **The operator** (scripted, by case) approves or rejects; eagent then makes the call, and the satellite's
   **Safety Validator** decides the burn.
4. **The manager checks the actual orbits** every 20 simulated minutes; a satellite short of the target with
   nothing in progress is planned again from where it is and its eagent asked again, until 30 minutes before
   the closest approach. A rejection by the owner is escalated at once; what is left at the cut-off is
   escalated.
5. **Time runs throughout** at 60x real time: every agent run and every wait for approval costs simulated time.

## Results

| Case | Model | Threatened satellite: 200 m → | Requests to its eagent | Decisions on its writes | Settled after (simulated) | What happened |
|---|---|---|---|---|---|---|
| nominal | stand-in | **2,001.5 m** | 1 | 1 approved | 0.3 h | agent sent the burn; approved 2 min later; accepted |
| short (2 h) | stand-in | **2,000.7 m** | 1 | 1 approved | 0.7 h | the same, a 34-minute burn |
| battery | stand-in | **1,993.0 m** | 4 | 1 refused by the Validator, 1 accepted | 1.3 h | the agent declined twice itself ("battery 0 Wh", "50 Wh"); sent after an hour, once recharged |
| reject | stand-in | 200 m, **escalated** | 1 | rejected | 0.3 h | the operator rejected; escalated at once, not asked again |
| late (approvals after 6 h) | stand-in | 1,898.8 m, **unresolved, escalated** | 4 | 3 approved | 23.5 h | every correction ran 6 h after it was planned; the fourth still waited at the cut-off |
| nominal | **Qwen3-Coder-Next** | **1,998.8 m** | 2 | 2 approved | 2.3 h | the first agent run took 104 s (104 simulated minutes): the burn started late; one 9 s correction |
| battery | **Qwen3-Coder-Next** | **1,973.2 m** | 38 | 4 approved | 15.7 h | see below |
| battery, after both fixes | **Qwen3-Coder-Next** | **2,006.2 m** | 3 | 2 approved | 2.0 h | first run: battery 175 Wh, declined; then the burn and a 8 s correction, each with its own new approval |

Runs: `collision-eagent-20261206-071107` (nominal), `-080259` (the other stand-in cases),
`-085052` (real model), `-20261206-091940` (real model, after the fixes). Stand-in model: a scripted answer after 200 ms (`eo_model`); real model:
Qwen3-Coder-Next through pearl, at most 4 calls in flight.

## What the real model did in the battery case

- **It applied the satellite's operating rule by itself.** Asked to burn, it read the battery at 0 Wh and sent
  `safe_hold` (the rule in its instructions: below the minimum, safe hold). Approved, the satellite went into
  safe hold, where it refuses burns. About an hour later (67 simulated minutes) it sent `resume`, also by itself.
- **Then it reported a command it had not sent.** Asked again, 36 times, it answered "the burn command is pending
  operator approval (appr_c22c52fcee1b)", with fresh readings and the new burn length but the id of a request
  decided long before, and without calling the satellite's API. The traces show the model was called each time
  (eagent's deep path): it took the claim from its conversation, where every request of the cluster manager
  shared one history. The manager, which checks the orbits rather than the answers, kept asking; two later
  burns were sent and approved, and the satellite passed at 1,973 m.
- **eagent learned those answers.** The satellite's metrics stayed in range, so the runs scored success and three
  procedures carrying the stale claim were learned.

Fixed since:
- **In eagent** (`fast_path`, PR #119): a run is not learned when its answer cites an approval id that none of
  its tool results produced, or says a change waits for approval although it made no write.
- **In the harness:** each request of the manager is its own conversation (eagent's `conversation` option), so a
  new task does not inherit the history of an earlier one.

The battery case with both fixes (`collision-eagent-20261206-091940`): the agent declined once (battery 175 Wh), then sent the burn
and an 8 s correction, each a new request with its own approval; 2,006 m, settled after 2 simulated hours
instead of 15.7.

## What this shows

- With eagent owners, avoidance works as without them when approvals come quickly: the miss is the target's.
- **The time a person or an agent takes is part of the maneuver.** An agent run of 104 s or an approval after 6
  hours means the burn starts later than planned; the plan has to allow for the expected delay, not only be
  corrected after it. A slow enough approver leaves the conjunction unresolved.
- **Check the satellites, not the agents' answers.** The real model's answer said a burn was pending when none
  was; the manager's checks of the actual orbits were what kept the case from failing.
- **An owner agent following its satellite's rules can work against the cluster's plan** (safe hold on low
  battery, then no burns). The rules an agent is given have to say which takes precedence.

## Not covered yet

- Approvals by a person (always scripted here) and approvals that expire.
- The real model in the reject, late and short cases.
- More than one threatened cluster at once, and eagent owners at 10,000 satellites in this scenario.
