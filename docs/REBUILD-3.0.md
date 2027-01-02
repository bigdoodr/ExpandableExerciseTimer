# 3.0 rebuild: session engine

Branch: `rebuild/session-engine`

## Why

The superset oddities came from how a running session was modelled. `SessionView` (1,800+ lines) walked the editor's flat exercise list with interlocking flags — `currentSet`, `isResting`, `restAdvancesWithinGroup`, `currentRestDurationOverride`, `groupRoundEndDate` — and three places worked out "what happens next" separately: the phone timer, the phone's Up Next label, and the watch's Up Next label. Each new feature (in-chain rests, Timed Supersets, whole-chain budgets) had to be added to all three, and they drifted apart.

Bugs found in the audit:

| Symptom | Cause |
|---|---|
| Watch Up Next says "Round N" during a rest *inside* a superset | The watch assumed rest only happens after a chain's last exercise. It never got `restAdvancesWithinGroup`. |
| A Timed Superset's budget keeps draining while paused (whole-chain caps fire on resume) | Pause/resume shifted `phaseEndDate` but not `groupRoundEndDate`. |
| Watch recap set counts wrong for supersets | It added up each exercise's `sets` and ignored `chainRepeatCount`. |
| Undo restores only some state | It restored index, set and active time, but not rest time, budget state or the in-chain rest flag. It also never re-synced the watch. |
| Locked phone: only the first phase end chimes; timing drifts | One notification was scheduled at a time, and on wake each new phase started from "now" instead of when the last one ended. |
| Stale Timed Superset budget on an exercise that was unlinked | The budget was read from any group head, including single exercises. |
| Pointless rest after the very last set | A trailing rest was always added when `restDuration > 0`. |
| Audio node leak | Each beep attached a new `AVAudioPlayerNode` and never detached it. |
| `ended early` recap counted "exercises completed" as index + 1 | It was rebuilt from indices instead of from what actually happened. |

## New architecture

```
Exercise list ──compile──▶ WorkoutPlan (linear steps + blocks + budget windows)
                                │
                                ▼
                         SessionEngine (pure value type; every call takes `now`)
                          ▲          │
         actions (phone/watch)       ├─▶ SessionPresentation (all labels, shared)
                                     └─▶ SessionRecap (from the set log)

SessionController (phone/Mac): clock, sounds, notifications, HealthKit, watch sync, history
WatchWorkoutEngine (watch):    rebuilds the same SessionEngine from each SessionSync
```

- **`WorkoutPlan`** (`Shared/WorkoutPlan.swift`) flattens the routine once into steps: `work`, `rest`, or `budgetRest`, the leftover-time rest a Timed Superset's budget produces. Supersets, round counts and budgets are resolved here and nowhere else.
- **`SessionEngine`** (`Shared/SessionEngine.swift`) is the state machine:
  - `tick(now:)` catches up through every phase that ended, chaining each from the previous phase's end time.
  - Pause freezes countdowns and budgets alike.
  - Undo restores a full snapshot and works for any action.
  - A set log (`SetRecord`) records what was actually done.
- **`SessionPresentation`** derives every label, so the iPhone, Mac and watch can't disagree.
- **Watch sync**: the old `.updatePhase` / `.updateWeight` / `.updateTargetReps` commands are replaced by one `.sync(SessionSync)` that carries the exercise list and the engine state.
  - The newest copy is also parked in the WatchConnectivity application context, so a watch that was asleep catches up when it reconnects.
  - The watch advances its own copy through timed phases, so it keeps counting while the phone is locked.

## Behaviour changes to know about

- During a rest, the headline shows the exercise **coming up**, not the one just finished. Up Next then looks one step further ("Then: …").
- A set cut off by a whole-chain time cap counts as skipped, not completed.
- There's no rest after the final set of the workout.
- A Timed Superset budget left on a single (unlinked) exercise is ignored.
- Notifications are scheduled for every hands-free phase end, up to the next rep-based set (maximum 24).
- **Watch and phone must be on the same build.** The command protocol changed (`.sync` replaces `.updatePhase`).

## Fitness+ Gym Strength-inspired features

- **Set logging**: rep-based sets show a reps stepper prefilled with the target. During the next rest, a "Log" card lets you correct the reps or weight of the set you just finished.
- **Last time + progression**: each exercise shows what you did last session. A double-progression hint appears too: if every set hit the top of the rep range, the hint suggests the next weight up; for bodyweight exercises it suggests one more rep.
- **Milestones** in the recap: heaviest weight yet, most reps yet, and exercises logged for the first time.
- **Workout preview** from the builder: blocks in order, supersets grouped (A/B/C), estimated time, total sets, and "Last:" for each exercise. The same view opens mid-session as **Plan**, with your position marked.
- **In-the-moment changes** (••• menu): swap an exercise (rename it for this session only), skip the rest of an exercise or superset, add a set or round, and undo.
- **Block progress strip** across the top, plus a countdown ring.
- History is stored on-device in `Application Support/WorkoutHistory.json` (capped at 500 workouts) and can be cleared in Settings.

## Training plans (Plan tab)

- **Model** (`Shared/TrainingPlan.swift`, unit-tested):
  - A `TrainingPlan` holds workouts rotated in order across chosen weekdays, for 4, 6 or 12 weeks, or any length from 1 to 24 (4 by default). Two workouts on Mon/Wed/Fri give A B A / B A B.
  - Sessions are computed, not stored. A finished workout is credited to its session through `CompletedWorkout.planSession`.
- **Weekly wave**: Week 1 Base → Week 2 Build (top of rep range) → Week 3 Overload (+1 set or round) → Week 4 Deload (−1 set, about 10% lighter).
  - Longer plans repeat those four weeks. Lengths that aren't a multiple of four reshape the last block (`WeekPhase.schedule`), so every plan of 4 weeks or more ends on a Deload: 6 weeks is Base, Build, Overload, Build, Overload, Deload.
  - Weights for the week after a Deload come from before it (`TrainingPlan.lastPerformance`), not from the light week.
  - Built-in programs that have their own progression turn the wave off.
  - So does a plan with more routines than training days, because its workouts change from week to week. It runs a whole number of times through its routines and ends on the last one: 12 routines at 4 days a week is 3 weeks. Older plans are fitted the same way when loaded.
- **Adapts to logs**: before each session, weights carry forward from your last logged sets, and double-progression hints are applied.
  - The "Training Note" on the Up Next card explains what changed and why.
- **Three ways to create a plan**:
  - **Build One**: goal (strength / muscle / general), equipment (bodyweight / dumbbells / gym), training days, and 5 or 7 exercises. 2–3 days gives full body A/B, 4 days upper/lower, 5 or more push/pull/legs.
  - **Programs**: Perfect Home Workout (beginner / advanced), Classic 5×5, or Perfect PPL Split.
  - **My Routines**: rotate saved routines, choosing the length (weeks, or times through a longer series) and whether the wave applies.
- **Start** loads the adjusted session into the Exercises tab. From there, Preview and Start work as usual.

## New built-in routines (researched in the built-in browser)

| Routine | Source |
|---|---|
| Perfect Chest / Back / Shoulder / Leg / Biceps Workout | learn.athleanx.com free articles: summary tables, plus the leg summary image |
| Perfect Home Workout A & B, Beginner & Advanced (16 one-minute exercises, no rest; 4-week A/B calendar) | learn.athleanx.com one-month home plan |
| Classic 5×5 A / B | stronglifts.com quick-start guide |
| Bodyweight Recommended Routine (pairs plus core triplet, progression-based) | r/bodyweightfitness wiki mirror |
| 6-Minute Bodyweight Chest | learn.athleanx.com |

Notes:

- athleanx.com's paid programs are behind a paywall. Only free articles were used, and each routine credits its source and links back to it (like the existing PPL routines).
- reddit.com is blocked in the built-in browser, so the Recommended Routine came from the community's GitHub mirror.
- The Perfect Triceps workout's summary is an image I couldn't find, so it wasn't added.

## Tests

`ExerciseTimerTests/SessionEngineTests.swift` (36 tests, including 9 for training plans) covers:

- plan shapes
- background catch-up
- pausing during countdowns and budgets
- whole-chain caps cutting mid-round
- per-round leftover rest
- superset round looping
- undo
- add round / skip block
- set logging and early end
- notification projection
- phone/watch label parity
- progression and history

The engine files are plain Foundation. These tests were run on Swift 6.1 (Linux) against the same source files.

## Added after 3.0

- **Untimed rest** (`SessionEngine.startOpenRest` / `endOpenRest`): stored as `SessionState.openRestStart`, not as a plan step. During a set, the set's clock waits; during a planned rest, it replaces the countdown. It counts as rest in the recap. A Timed Superset's budget keeps running, and a whole-chain cap still ends the chain.
- **Count-up timer** (`Exercise.showsSetTimer`): shows `phaseElapsed`, the same figure logged as `SetRecord.activeDuration`.
- **Exercise history** (`Shared/ExerciseHistory.swift`, `ExerciseHistoryView.swift`): matches by name, including other names in the exercise file.
- **Timers and the Fitness Focus**: `startWatchApp(with:)` is the only way to open the watch app, so a plain timer uses it too. It passes `timerLaunchConfiguration`, and the watch then never creates an `HKWorkoutSession`. Don't prepare one for timers: watchOS treats it as a workout. With no session, watchOS suspends the watch app when the wrist drops, so timers start on the iPhone without waiting for the watch, the watch joins from the parked `SessionSync` (which carries `kind`), and `WatchTimerAlerts` schedules local notifications for the wrist taps. The iPhone schedules the same `SessionAlert`s under the same identifiers. Don't swap in an extended runtime session: its types are for self care, mindfulness, physical therapy and alarms.
- **Touch Lock** (watch): the locked screen has to fit a 40 mm watch without scrolling. An app can't block the system's notification swipe.
- `SessionMoreMenu` is `Equatable` on purpose: rebuilding an open menu on every clock tick made it miss taps.

## Not built yet (ideas)

- Watch: log reps with the Digital Crown before confirming, and add an Undo button. The `.undo` command already exists.
- Plan: reminders/notifications on training days; swapping a plan day; carrying over a missed week.
- An on-device Foundation Models "training note": a pre-workout preview and a post-workout summary of progression.
- Equipment tags on exercises, plus "similar exercise" suggestions for Swap.
- Live Activity / Dynamic Island countdown, driven by `SessionEngine.nextEventDate`.
