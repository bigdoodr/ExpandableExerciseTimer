import Testing
import Foundation
@testable import ExerciseTimer

// Pure engine tests: every call takes an explicit `now`, so these run instantly and exactly.

private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

private func timed(_ name: String, sets: Int = 1, duration: TimeInterval = 30, rest: TimeInterval = 0, linked: Bool = false) -> Exercise {
    var e = Exercise()
    e.name = name
    e.isTimeBased = true
    e.sets = sets
    e.exerciseDuration = duration
    e.restDuration = rest
    e.isSupersetContinuation = linked
    return e
}

private func reps(_ name: String, sets: Int = 1, reps: Int? = 10, rest: TimeInterval = 0, linked: Bool = false, weight: Double? = nil) -> Exercise {
    var e = Exercise()
    e.name = name
    e.isTimeBased = false
    e.sets = sets
    e.targetReps = reps
    e.restDuration = rest
    e.isSupersetContinuation = linked
    e.weight = weight
    return e
}

private func shape(_ plan: WorkoutPlan, _ exercises: [Exercise]) -> [String] {
    plan.steps.map { step in
        switch step.kind {
        case .work: return "\(exercises[step.exerciseIndex].name)\(step.round)"
        case .rest: return "R\(Int(step.duration ?? 0))"
        case .budgetRest: return "B"
        }
    }
}

@MainActor
struct WorkoutPlanTests {
    @Test func loneExerciseRestsBetweenSetsButNotAfterTheWorkout() {
        let ex = [timed("A", sets: 3, rest: 10), timed("B", sets: 2, rest: 5)]
        #expect(shape(WorkoutPlan(exercises: ex), ex) == ["A1", "R10", "A2", "R10", "A3", "R10", "B1", "R5", "B2"])
    }

    @Test func supersetRunsOneOfEachPerRound() {
        var a = reps("A", rest: 0)
        a.chainRepeatCount = 3
        let ex = [a, reps("B", rest: 60, linked: true), reps("C", sets: 1)]
        #expect(shape(WorkoutPlan(exercises: ex), ex) == ["A1", "B1", "R60", "A2", "B2", "R60", "A3", "B3", "R60", "C1"])
    }

    @Test func memberRestInsideSupersetIsHonored() {
        var a = reps("A", rest: 15)
        a.chainRepeatCount = 2
        let ex = [a, reps("B", rest: 0, linked: true)]
        #expect(shape(WorkoutPlan(exercises: ex), ex) == ["A1", "R15", "B1", "A2", "R15", "B2"])
    }

    @Test func staleBudgetOnUnlinkedExerciseIsIgnored() {
        var a = reps("A", sets: 2)
        a.groupTimeBudget = 300
        let plan = WorkoutPlan(exercises: [a])
        #expect(plan.windows.isEmpty)
    }

    @Test func perRoundBudgetCreatesWindowPerRoundWithLeftoverRest() {
        var a = reps("A")
        a.chainRepeatCount = 2
        a.groupTimeBudget = 60
        let ex = [a, reps("B", linked: true), reps("C")]
        let plan = WorkoutPlan(exercises: ex)
        #expect(shape(plan, ex) == ["A1", "B1", "B", "A2", "B2", "B", "C1"])
        #expect(plan.windows.count == 2)
        #expect(plan.windows.allSatisfy { !$0.isHardCap })
    }
}

@MainActor
struct SessionEngineTests {
    @Test func timersAdvanceAndCatchUpAfterBackgrounding() {
        let ex = [timed("A", sets: 2, duration: 30, rest: 10), timed("B", duration: 20)]
        var engine = SessionEngine(exercises: ex, now: t0)
        // Phone was locked for 5 minutes: every phase must still be accounted for exactly.
        let events = engine.tick(now: at(300))
        #expect(events.contains(.finished))
        #expect(engine.state.finishedAt == at(30 + 10 + 30 + 10 + 20))
        let recap = engine.recap(now: at(300))
        #expect(recap.setsCompleted == 3)
        #expect(recap.activeTime == 80)
        #expect(recap.restTime == 20)
        #expect(recap.completedNaturally)
    }

    @Test func partialCatchUpLandsMidPhase() {
        let ex = [timed("A", sets: 2, duration: 30, rest: 10)]
        var engine = SessionEngine(exercises: ex, now: t0)
        engine.tick(now: at(35))
        #expect(engine.currentStep?.kind == .rest)
        #expect(engine.timeRemaining(at: at(35)) == 5)
    }

    @Test func pauseFreezesCountdown() {
        var engine = SessionEngine(exercises: [timed("A", duration: 30)], now: t0)
        engine.pause(now: at(10))
        engine.tick(now: at(100))
        #expect(!engine.state.isFinished)
        #expect(engine.timeRemaining(at: at(100)) == 20)
        engine.resume(now: at(100))
        engine.tick(now: at(119))
        #expect(!engine.state.isFinished)
        engine.tick(now: at(120))
        #expect(engine.state.isFinished)
        #expect(engine.recap(now: at(120)).activeTime == 30)
    }

    @Test func pauseFreezesTimedSupersetBudget() {
        var a = reps("A")
        a.chainRepeatCount = 5
        a.groupTimeBudget = 60
        a.groupTimeBudgetScope = .wholeChain
        var engine = SessionEngine(exercises: [a, reps("B", linked: true), reps("C")], now: t0)
        engine.pause(now: at(10))
        engine.resume(now: at(200))           // 190s paused
        engine.tick(now: at(240))             // 50s of real budget used
        #expect(engine.currentExercise?.name == "A")
        #expect(engine.windowTimeRemaining(at: at(240)) == 10)
        engine.tick(now: at(250))             // budget exhausted → chain ends, C starts
        #expect(engine.currentExercise?.name == "C")
        #expect(engine.state.records.filter(\.skipped).count == 10) // A1 was cut off, plus the 9 never reached
    }

    @Test func hardCapEndsChainMidRound() {
        var a = reps("A")
        a.chainRepeatCount = 3
        a.groupTimeBudget = 30
        a.groupTimeBudgetScope = .wholeChain
        var engine = SessionEngine(exercises: [a, reps("B", linked: true), timed("C")], now: t0)
        engine.completeSet(now: at(10))       // A1
        engine.completeSet(now: at(20))       // B1
        engine.tick(now: at(31))              // mid A2 → capped
        #expect(engine.currentExercise?.name == "C")
        #expect(engine.state.phaseStart == at(30))
        #expect(engine.recap(now: at(31)).setsCompleted == 2)
    }

    @Test func perRoundLeftoverBecomesRest() {
        var a = reps("A")
        a.chainRepeatCount = 2
        a.groupTimeBudget = 60
        var engine = SessionEngine(exercises: [a, reps("B", linked: true), reps("C")], now: t0)
        engine.completeSet(now: at(15))
        engine.completeSet(now: at(40))
        #expect(engine.currentStep?.kind == .budgetRest)
        #expect(engine.timeRemaining(at: at(40)) == 20)
        engine.tick(now: at(60))
        #expect(engine.currentExercise?.name == "A")
        #expect(engine.currentStep?.round == 2)
        // Over-time round: no leftover rest, straight on to C.
        engine.completeSet(now: at(100))
        engine.completeSet(now: at(140))
        #expect(engine.currentExercise?.name == "C")
    }

    @Test func supersetRoundsLoopCorrectlyAcrossManyCompletes() {
        var a = reps("A", rest: 0)
        a.chainRepeatCount = 3
        var engine = SessionEngine(exercises: [a, reps("B", rest: 30, linked: true), reps("C")], now: t0)
        var seen: [String] = []
        var now = 0.0
        while let step = engine.currentStep {
            now += 5
            if step.kind == .work {
                seen.append("\(engine.currentExercise!.name)\(step.round)")
                engine.completeSet(now: at(now))
            } else {
                engine.skip(now: at(now))
            }
        }
        #expect(seen == ["A1", "B1", "A2", "B2", "A3", "B3", "C1"])
    }

    @Test func undoRestoresPositionAndRemovesTheLoggedSet() {
        var a = reps("A", rest: 20)
        a.chainRepeatCount = 2
        var engine = SessionEngine(exercises: [a, reps("B", rest: 60, linked: true)], now: t0)
        engine.completeSet(now: at(10))
        #expect(engine.currentStep?.kind == .rest)
        #expect(engine.state.records.count == 1)
        let undone = engine.undo(now: at(12))
        #expect(undone)
        #expect(engine.currentExercise?.name == "A")
        #expect(engine.currentStep?.kind == .work)
        #expect(engine.state.records.isEmpty)
        // And the flow continues correctly afterwards (old bug: stale "rest within group" flag).
        engine.completeSet(now: at(20))
        engine.skip(now: at(21))
        #expect(engine.currentExercise?.name == "B")
        engine.completeSet(now: at(30))
        engine.skip(now: at(31))
        #expect(engine.currentExercise?.name == "A")
        #expect(engine.currentStep?.round == 2)
    }

    @Test func undoAfterFinishingReopensWorkout() {
        var engine = SessionEngine(exercises: [reps("A")], now: t0)
        engine.completeSet(now: at(10))
        #expect(engine.state.isFinished)
        let undone = engine.undo(now: at(11))
        #expect(undone)
        #expect(!engine.state.isFinished)
        #expect(engine.currentExercise?.name == "A")
    }

    @Test func addRoundToSupersetKeepsYourPlace() {
        var a = reps("A")
        a.chainRepeatCount = 2
        var engine = SessionEngine(exercises: [a, reps("B", linked: true)], now: t0)
        engine.completeSet(now: at(5))
        #expect(engine.currentExercise?.name == "B")
        engine.addSetToCurrentBlock(now: at(6))
        #expect(engine.currentExercise?.name == "B")
        #expect(engine.currentStep?.round == 1)
        #expect(engine.currentStep?.roundCount == 3)
        #expect(engine.plan.workStepCount == 6)
    }

    @Test func skipBlockJumpsPastRemainingSets() {
        let ex = [reps("A", sets: 4, rest: 60), reps("B")]
        var engine = SessionEngine(exercises: ex, now: t0)
        engine.completeSet(now: at(10))
        engine.skipBlock(now: at(12))
        #expect(engine.currentExercise?.name == "B")
        let recap = engine.recap(now: at(12))
        #expect(recap.setsCompleted == 1)
        #expect(recap.setsSkipped == 3)
    }

    @Test func loggedRepsAndWeightAreRecorded() {
        var engine = SessionEngine(exercises: [reps("Bench", sets: 2, reps: 8, weight: 135)], now: t0)
        engine.completeSet(now: at(30), reps: 6)
        let first = engine.state.records[0]
        #expect(first.reps == 6)
        #expect(first.weight == 135)
        engine.amendRecord(id: first.id, reps: 7, weight: 130)
        #expect(engine.state.records[0].reps == 7)
        #expect(engine.state.records[0].weight == 130)
    }

    @Test func endingEarlyCountsPartialTimeButNotTheSet() {
        var engine = SessionEngine(exercises: [timed("A", sets: 2, duration: 60), timed("B")], now: t0)
        engine.tick(now: at(60))
        engine.end(now: at(90))
        let recap = engine.recap(now: at(90))
        #expect(!recap.completedNaturally)
        #expect(recap.setsCompleted == 1)
        #expect(recap.activeTime == 90)
        #expect(recap.exercisesPerformed == 1)
        #expect(recap.totalSets == 3)
    }

    @Test func midSessionWeightEditKeepsPlace() {
        var engine = SessionEngine(exercises: [reps("A", sets: 3, weight: 50)], now: t0)
        engine.completeSet(now: at(10))
        engine.updateExercise(at: 0) { $0.weight = 55; $0.sets = 99 }
        #expect(engine.exercises[0].weight == 55)
        #expect(engine.exercises[0].sets == 3) // structural fields go through dedicated actions
        #expect(engine.currentStep?.round == 2)
    }
}

@MainActor
struct SessionPresentationTests {
    @Test func upNextDuringWithinSupersetRestNamesNextMember() {
        var a = reps("Bench", rest: 15)
        a.chainRepeatCount = 2
        var engine = SessionEngine(exercises: [a, reps("Row", linked: true)], now: t0)
        engine.completeSet(now: at(10))
        // Rest: headline is what's coming (Row), progress refers to it too.
        #expect(engine.headlineExerciseIndex() == 1)
        #expect(engine.progressLabel(kind: .workout) == "Round 1 of 2")
        #expect(engine.upNextText(kind: .workout, now: at(10)).hasPrefix("Then: Bench – Round 2"))
    }

    @Test func watchMirrorDerivesIdenticalLabels() throws {
        var a = reps("Bench", rest: 0)
        a.chainRepeatCount = 3
        var phone = SessionEngine(exercises: [a, reps("Row", rest: 45, linked: true)], now: t0)
        phone.completeSet(now: at(20))
        let sync = SessionSync(workoutID: UUID(), revision: 1, engine: phone, kind: .workout)
        #expect(sync.setsCompleted == 1)
        #expect(sync.state.records.count == 1)
        let decoded = try JSONDecoder().decode(SessionSync.self, from: JSONEncoder().encode(sync))
        let watch = SessionEngine(exercises: decoded.exercises, state: decoded.state)
        #expect(watch.upNextText(kind: .workout, now: at(25)) == phone.upNextText(kind: .workout, now: at(25)))
        #expect(watch.progressLabel(kind: .workout) == phone.progressLabel(kind: .workout))
        #expect(watch.timeRemaining(at: at(25)) == phone.timeRemaining(at: at(25)))
    }
}

@MainActor
struct ProgressionTests {
    private func performance(reps: [Int], weight: Double?) -> LastPerformance {
        LastPerformance(date: t0, sets: reps.enumerated().map { i, r in
            SetRecord(exerciseID: UUID(), exerciseIndex: 0, exerciseName: "Bench", round: i + 1, reps: r,
                      weight: weight, weightUnit: .lbs, activeDuration: 30, skipped: false, completedAt: t0)
        })
    }

    @Test func hittingTopOfRangeSuggestsMoreWeight() {
        var bench = reps("Bench", sets: 3, reps: 8, weight: 135)
        bench.targetRepsMax = 10
        #expect(Progression.hint(for: bench, last: performance(reps: [10, 10, 10], weight: 135)) == .increaseWeight(to: 140, unit: .lbs))
        #expect(Progression.hint(for: bench, last: performance(reps: [10, 9, 8], weight: 135)) == nil)
        #expect(Progression.hint(for: bench, last: performance(reps: [9, 7, 6], weight: 135)) == .repeatWeight)
    }

    @Test func bodyweightProgressesByReps() {
        let pushups = reps("Push-ups", sets: 3, reps: 15)
        #expect(Progression.hint(for: pushups, last: performance(reps: [15, 15, 15], weight: nil)) == .increaseReps(to: 16))
    }

    @Test func noHintWhenWeightAlreadyChanged() {
        let bench = reps("Bench", sets: 3, reps: 8, weight: 145)
        #expect(Progression.hint(for: bench, last: performance(reps: [8, 8, 8], weight: 135)) == nil)
    }

    @Test func historyFindsLastPerformanceByNameAndSpotsPRs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = WorkoutHistoryStore(directory: dir)
        let old = CompletedWorkout(date: t0, kind: .workout, routineName: nil, duration: 600, completedNaturally: true,
                                   records: performance(reps: [8, 8], weight: 135).sets)
        store.add(old)
        let bench = reps("bench ", sets: 2, reps: 8, weight: 135)
        #expect(store.lastPerformance(of: bench)?.summary == "2×8 @ 135 lbs")

        let reloaded = WorkoutHistoryStore(directory: dir)
        #expect(reloaded.workouts.count == 1)

        var heavier = performance(reps: [6], weight: 145).sets
        heavier[0].completedAt = at(86_400)
        let new = CompletedWorkout(date: at(86_400), kind: .workout, routineName: nil, duration: 300, completedNaturally: true, records: heavier)
        let milestones = Milestones.find(in: new, history: reloaded.workouts)
        #expect(milestones.map(\.kind) == [.heaviestWeight])
    }
}

@MainActor
struct ProjectionTests {
    /// The notification scheduler walks a copy of the engine forward; it must see every
    /// hands-free phase end and stop at the first rep-based set.
    @Test func projectionListsHandsFreePhaseEndsUntilManualSet() {
        let ex = [timed("Plank", sets: 2, duration: 30, rest: 15), reps("Squat", rest: 0)]
        var projection = SessionEngine(exercises: ex, now: t0)
        var fires: [Date] = []
        while let fire = projection.nextEventDate {
            fires.append(fire)
            projection.tick(now: fire)
        }
        #expect(fires == [at(30), at(45), at(75), at(90)])
        #expect(projection.currentExercise?.name == "Squat")
    }

    @Test func projectionIncludesHardCapDuringManualWork() {
        var a = reps("A")
        a.chainRepeatCount = 3
        a.groupTimeBudget = 120
        a.groupTimeBudgetScope = .wholeChain
        let engine = SessionEngine(exercises: [a, reps("B", linked: true), reps("C")], now: t0)
        #expect(engine.nextEventDate == at(120))
    }
}

@MainActor
struct TrainingPlanTests {
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    /// Monday 2026-11-30, 00:00 UTC.
    private var monday: Date { utc.date(from: DateComponents(year: 2026, month: 11, day: 30))! }

    @Test func sessionsAlternateWorkoutsAcrossWeeksLikeABA_BAB() {
        let plan = PlanGenerator.make(.init(goal: .muscle, equipment: .dumbbells, weekdays: [2, 4, 6], length: .short, startDate: monday))
        let sessions = plan.sessions(calendar: utc)
        #expect(sessions.count == 12)
        #expect(sessions.map(\.workoutIndex).prefix(6) == [0, 1, 0, 1, 0, 1])
        #expect(sessions.map(\.week) == [1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4])
        #expect(utc.component(.weekday, from: sessions[1].date) == 4) // Wednesday
        #expect(sessions.last!.date == utc.date(byAdding: .day, value: 25, to: monday))
        #expect(plan.workouts.map(\.name) == ["Full Body A", "Full Body B"])
        #expect(plan.workouts[0].exercises.count == 5)
    }

    @Test func splitFollowsDaysPerWeek() {
        let four = PlanGenerator.make(.init(weekdays: [2, 3, 5, 6], startDate: monday))
        #expect(four.workouts.map(\.name) == ["Upper", "Lower"])
        let five = PlanGenerator.make(.init(weekdays: [2, 3, 4, 5, 6], startDate: monday))
        #expect(five.workouts.map(\.name) == ["Push", "Pull", "Legs"])
    }

    @Test func strengthPlanIsFiveByFiveOnMainLifts() {
        let plan = PlanGenerator.make(.init(goal: .strength, equipment: .fullGym, weekdays: [2, 4, 6], length: .long, startDate: monday))
        let a = plan.workouts[0].exercises
        #expect(a[0].sets == 5 && a[0].targetReps == 5 && a[0].targetRepsMax == nil)
        #expect(a[3].sets == 3 && a[3].targetReps == 8 && a[3].targetRepsMax == 10)
    }

    @Test func weeklyWaveAdjustsSetsRepsAndDeloadWeight() {
        var bench = reps("Bench", sets: 3, reps: 8, weight: 100)
        bench.targetRepsMax = 12
        let plan = TrainingPlan(name: "T", startDate: monday, weekdays: [2], workouts: [PlanWorkout(name: "A", exercises: [bench])])
        let s = plan.sessions(calendar: utc)
        let none: (Exercise) -> LastPerformance? = { _ in nil }
        #expect(plan.exercises(for: s[0], lastPerformance: none)[0].sets == 3)
        #expect(plan.exercises(for: s[1], lastPerformance: none)[0].targetReps == 12)
        #expect(plan.exercises(for: s[2], lastPerformance: none)[0].sets == 4)
        let deload = plan.exercises(for: s[3], lastPerformance: none)[0]
        #expect(deload.sets == 2)
        #expect(deload.weight == 90)
    }

    @Test func plansOfFourWeeksOrMoreEndOnADeload() {
        typealias P = WeekPhase
        #expect(P.schedule(weeks: 4) == [.base, .build, .overload, .deload])
        #expect(P.schedule(weeks: 6) == [.base, .build, .overload, .build, .overload, .deload])
        #expect(P.schedule(weeks: 12) == Array(repeating: P.allCases, count: 3).flatMap { $0 })
        #expect(P.schedule(weeks: 2) == [.base, .build])
        for weeks in 4...TrainingPlan.maximumWeeks {
            let schedule = P.schedule(weeks: weeks)
            #expect(schedule.count == weeks)
            #expect(schedule.first == .base && schedule.last == .deload)
            // Never more than five weeks of work between Deloads.
            #expect(schedule.split(separator: .deload).allSatisfy { $0.count <= 5 })
        }
    }

    @Test func plansRunForTheChosenLength() throws {
        for weeks in [6, 12, 9] {
            let plan = PlanGenerator.make(.init(weekdays: [2, 4, 6], weeks: weeks, startDate: monday))
            #expect(plan.sessions(calendar: utc).count == weeks * 3)
            #expect(plan.sessions(calendar: utc).last?.week == weeks)
        }
        let fiveByFive = try #require(PlanProgram.all.first { $0.id == "5x5" })
        #expect(fiveByFive.makePlan(startDate: monday, weeks: 12).totalSessions == 36)
        let home = try #require(PlanProgram.all.first { $0.id == "home-beginner" })
        #expect(home.makePlan(startDate: monday, weeks: 12).weeks == 4)
    }

    @Test func weekAfterADeloadStartsFromTheWeightsBeforeIt() {
        var bench = reps("Bench", sets: 3, reps: 8)
        bench.targetRepsMax = 12
        let plan = TrainingPlan(name: "T", startDate: monday, weekdays: [2], weeks: 8,
                                workouts: [PlanWorkout(name: "A", exercises: [bench])])
        let store = WorkoutHistoryStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        func log(session index: Int, weight: Double) {
            let date = monday.addingTimeInterval(Double(index) * 7 * 86_400)
            let record = SetRecord(exerciseID: bench.id, exerciseIndex: 0, exerciseName: "Bench", round: 1, reps: 10,
                                   weight: weight, weightUnit: .lbs, activeDuration: 30, skipped: false, completedAt: date)
            store.add(CompletedWorkout(date: date, kind: .workout, routineName: nil, duration: 1, completedNaturally: true,
                                       records: [record], planSession: PlanSessionRef(planID: plan.id, index: index)))
        }
        let sessions = plan.sessions(calendar: utc)
        func weight(_ index: Int) -> Double? {
            plan.exercises(for: sessions[index], lastPerformance: { plan.lastPerformance(of: $0, in: store) })[0].weight
        }
        log(session: 2, weight: 100)
        #expect(weight(3) == 90)    // Deload: 10% under the last logged weight.
        log(session: 3, weight: 90)
        #expect(weight(4) == 100)   // Week 5 carries on from week 3.
        #expect(plan.note(for: sessions[4], lastPerformance: { _ in nil }).first?.contains("A new block") == true)
    }

    @Test func overloadAddsARoundToSupersets() {
        var a = reps("A")
        a.chainRepeatCount = 3
        let plan = TrainingPlan(name: "T", startDate: monday, weekdays: [2], workouts: [PlanWorkout(name: "A", exercises: [a, reps("B", linked: true)])])
        let week3 = plan.exercises(for: plan.sessions(calendar: utc)[2], lastPerformance: { _ in nil })
        #expect(week3[0].chainRepeatCount == 4)
        #expect(week3[1].sets == 1)
    }

    @Test func sessionAdaptsToWhatWasLogged() {
        var squat = reps("Goblet Squat", sets: 3, reps: 8)
        squat.targetRepsMax = 10
        let plan = TrainingPlan(name: "T", startDate: monday, weekdays: [2, 4], workouts: [PlanWorkout(name: "A", exercises: [squat])])
        let hitTop = LastPerformance(date: monday, sets: (1...3).map { r in
            SetRecord(exerciseID: squat.id, exerciseIndex: 0, exerciseName: "Goblet Squat", round: r, reps: 10,
                      weight: 50, weightUnit: .lbs, activeDuration: 30, skipped: false, completedAt: monday)
        })
        let next = plan.exercises(for: plan.sessions(calendar: utc)[1], lastPerformance: { _ in hitTop })
        #expect(next[0].weight == 55) // carried 50 forward, then +5 for hitting every rep
        #expect(plan.note(for: plan.sessions(calendar: utc)[1], lastPerformance: { _ in hitTop }).count == 2)
    }

    /// `count` routines named "Day 1", "Day 2"…, one bench press each.
    private func series(_ count: Int) -> [Routine] {
        var bench = reps("Bench", sets: 1, reps: 8, weight: 100)
        bench.targetRepsMax = 12
        return (1...count).map { Routine(name: "Day \($0)", exercises: [bench], kind: .workout) }
    }

    @Test func seriesPlanEndsAfterItsLastRoutineWithoutTheWave() {
        let plan = PlanGenerator.make(from: series(12), weekdays: [2, 3, 5, 6], startDate: monday)
        let sessions = plan.sessions(calendar: utc)
        #expect(plan.weeks == 3)
        #expect(sessions.map(\.workoutIndex) == Array(0..<12))
        #expect(!plan.usesWeeklyWave)
        for session in sessions {
            let e = plan.exercises(for: session, lastPerformance: { _ in nil })[0]
            #expect(e.sets == 1 && e.targetReps == 8 && e.weight == 100)
            #expect(plan.note(for: session, lastPerformance: { _ in nil }).isEmpty)
        }
    }

    @Test func seriesPlanCanStopMidWeekOrRepeat() {
        // Five days a week: 5 + 5 + 2.
        let once = PlanGenerator.make(from: series(12), weekdays: [2, 3, 4, 5, 6], startDate: monday)
        #expect(once.weeks == 3 && once.totalSessions == 12)
        #expect(once.sessions(calendar: utc).filter { $0.week == 3 }.count == 2)
        let twice = PlanGenerator.make(from: series(12), weekdays: [2, 3, 5, 6], startDate: monday, timesThrough: 2)
        #expect(twice.weeks == 6 && twice.totalSessions == 24)
        // One day a week for over a year still gets every session.
        let slow = PlanGenerator.make(from: series(70), weekdays: [1], startDate: monday)
        #expect(slow.sessions(calendar: utc).count == 70)
    }

    @Test func routinesThatRepeatWeeklyKeepFourWeeksAndTheWave() {
        let plan = PlanGenerator.make(from: series(2), weekdays: [2, 4, 6], startDate: monday)
        #expect(plan.weeks == 4 && plan.totalSessions == 12 && plan.usesWeeklyWave)
        let plain = PlanGenerator.make(from: series(2), weekdays: [2, 4, 6], startDate: monday, weeks: 6, usesWeeklyWave: false)
        #expect(plain.totalSessions == 18)
        #expect(plain.note(for: plain.sessions(calendar: utc)[3], lastPerformance: { _ in nil }).isEmpty)
    }

    @Test func seriesPlanAlreadyInProgressIsFittedWhenLoaded() throws {
        // As saved by earlier versions: four weeks with the wave, whatever the routine count.
        let old = TrainingPlan(name: "Video", startDate: monday, weekdays: [2, 3, 5, 6],
                               workouts: series(12).map { PlanWorkout(name: $0.name, exercises: $0.exercises) })
        #expect(old.totalSessions == 16)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        TrainingPlanStore(directory: dir).save(old)
        let loaded = try #require(TrainingPlanStore(directory: dir).plan)
        #expect(loaded.id == old.id)
        #expect(loaded.weeks == 3 && loaded.totalSessions == 12 && !loaded.usesWeeklyWave)
        #expect(loaded.sessions(calendar: utc) == Array(old.sessions(calendar: utc).prefix(12)))
        #expect(loaded.fittedToRoutines() == loaded)

        let history = [0, 1, 2, 3, 4, 13].map { index in
            CompletedWorkout(date: monday, kind: .workout, routineName: nil, duration: 1, completedNaturally: true,
                             records: [], planSession: PlanSessionRef(planID: old.id, index: index))
        }
        #expect(loaded.completedIndices(in: history) == [0, 1, 2, 3, 4])
        #expect(loaded.nextSession(history: history, calendar: utc)?.index == 5)
    }

    @Test func otherSavedPlansAreLeftAlone() {
        let built = PlanGenerator.make(.init(weekdays: [2, 4, 6], startDate: monday))
        #expect(built.fittedToRoutines() == built)
        let weekly = PlanGenerator.make(from: series(3), weekdays: [2, 4, 6], startDate: monday)
        #expect(weekly.fittedToRoutines() == weekly)
    }

    @Test func completionTracksTaggedWorkouts() {
        let plan = PlanGenerator.make(.init(weekdays: [2, 4, 6], startDate: monday))
        var history: [CompletedWorkout] = []
        #expect(plan.nextSession(history: history, calendar: utc)?.index == 0)
        history.append(CompletedWorkout(date: monday, kind: .workout, routineName: nil, duration: 1, completedNaturally: true,
                                        records: [], planSession: PlanSessionRef(planID: plan.id, index: 0)))
        history.append(CompletedWorkout(date: monday, kind: .workout, routineName: nil, duration: 1, completedNaturally: true,
                                        records: [], planSession: PlanSessionRef(planID: UUID(), index: 1)))
        #expect(plan.completedIndices(in: history) == [0])
        #expect(plan.nextSession(history: history, calendar: utc)?.index == 1)
    }

    @Test func oldHistoryWithoutPlanFieldStillDecodes() throws {
        let json = #"[{"id":"\#(UUID())","date":0,"kind":"workout","duration":10,"completedNaturally":true,"records":[]}]"#
        let decoded = try JSONDecoder().decode([CompletedWorkout].self, from: Data(json.utf8))
        #expect(decoded[0].planSession == nil)
    }

    @Test func planStoreRoundTrips() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let plan = PlanGenerator.make(.init(startDate: monday))
        TrainingPlanStore(directory: dir).save(plan)
        #expect(TrainingPlanStore(directory: dir).plan == plan)
    }
}

@MainActor
struct Phase1FollowUpTests {
    @Test func noProgressionHintsInsideTimedSuperset() {
        var a = reps("Burpees", reps: 10)
        a.chainRepeatCount = 10
        a.groupTimeBudget = 720
        a.groupTimeBudgetScope = .wholeChain
        let pushups = reps("Push-Up", reps: 15, linked: true)
        let ex = [a, pushups, reps("Plain Push-Up", reps: 15)]
        let hitAll = LastPerformance(date: t0, sets: [SetRecord(exerciseID: UUID(), exerciseIndex: 1, exerciseName: "Push-Up", round: 1,
                                                                reps: 15, weight: nil, weightUnit: .lbs, activeDuration: 20, skipped: false, completedAt: t0)])
        #expect(ex.isInTimedChain(1))
        #expect(Progression.hint(for: ex, at: 1, last: hitAll) == nil)
        #expect(Progression.hint(for: ex, at: 2, last: hitAll) == .increaseReps(to: 16))
        let plan = TrainingPlan(name: "T", startDate: t0, weekdays: [1, 2, 3, 4, 5, 6, 7], workouts: [PlanWorkout(name: "M", exercises: ex)])
        let adjusted = plan.exercises(for: plan.sessions()[0], lastPerformance: { _ in hitAll })
        #expect(adjusted[1].targetReps == 15)
        #expect(adjusted[2].targetReps == 16)
    }

    @Test func blockProgressAndWeights() {
        let ex = [reps("Bench", sets: 2, rest: 60), reps("OHP", sets: 3, rest: 60), reps("Row"), reps("Curl")]
        var engine = SessionEngine(exercises: ex, now: t0)
        engine.completeSet(now: at(10))           // Bench set 1 → rest
        engine.skip(now: at(11))                  // → Bench set 2
        #expect(engine.blockProgress(0) == 2.0 / 4.0)
        #expect(engine.blockProgress(1) == 0)
        engine.completeSet(now: at(20))           // → rest after Bench (headline OHP), still block 0
        #expect(engine.headlineExerciseIndex() == 1)
        #expect(engine.blockProgress(0) == 3.0 / 4.0)
        let w = engine.blockWeights()
        #expect(w.count == 4)
        #expect(abs(w.reduce(0, +) - 1) < 1e-9)
        #expect(w[1] > w[3])
    }
}

// MARK: - Untimed rest and the set timer

@MainActor
struct OpenRestTests {
    @Test func setTimerCountsUpFromZeroAndMatchesTheLog() {
        var curl = reps("Curl", sets: 2)
        curl.showsSetTimer = true
        var engine = SessionEngine(exercises: [curl], now: t0)
        #expect(engine.setTimerElapsed(at: t0) == 0)
        #expect(engine.setTimerElapsed(at: at(42.5)) == 42.5)
        #expect(SessionFormat.elapsed(0.9) == "0:00")
        #expect(SessionFormat.elapsed(42.9) == "0:42")
        engine.pause(now: at(20))
        #expect(engine.setTimerElapsed(at: at(100)) == 20)
        engine.resume(now: at(120))
        engine.completeSet(now: at(130))
        #expect(engine.lastRecord?.activeDuration == 30)
        #expect(engine.setTimerElapsed(at: at(130)) == 0)
    }

    @Test func setTimerIsOffUnlessAskedForAndNeverOnTimedSets() {
        #expect(SessionEngine(exercises: [reps("Curl")], now: t0).setTimerElapsed(at: at(5)) == nil)
        var plank = timed("Plank")
        plank.showsSetTimer = true
        #expect(SessionEngine(exercises: [plank], now: t0).setTimerElapsed(at: at(5)) == nil)
    }

    @Test func restDuringARepSetIsNotCountedAsWork() {
        var engine = SessionEngine(exercises: [reps("Curl", sets: 2)], now: t0)
        engine.startOpenRest(now: at(10))
        #expect(engine.phaseStyle() == .openRest)
        #expect(engine.openRestElapsed(at: at(70)) == 60)
        #expect(engine.nextEventDate == nil)
        engine.endOpenRest(now: at(70))
        #expect(engine.phaseStyle() == .manualWork)
        #expect(engine.state.stepIndex == 0)
        engine.completeSet(now: at(90))
        #expect(engine.lastRecord?.activeDuration == 30)
        #expect(engine.recap(now: at(90)).restTime == 60)
    }

    @Test func restDuringATimedSetHoldsItsCountdown() {
        var engine = SessionEngine(exercises: [timed("Plank", sets: 2, duration: 30)], now: t0)
        engine.startOpenRest(now: at(10))
        engine.tick(now: at(500))
        #expect(engine.state.stepIndex == 0)
        engine.endOpenRest(now: at(500))
        #expect(engine.timeRemaining(at: at(500)) == 20)
        engine.tick(now: at(520))
        #expect(engine.state.records.first?.activeDuration == 30)
    }

    @Test func restingPastAPlannedRestThenMovesOn() {
        var engine = SessionEngine(exercises: [reps("Curl", sets: 2, rest: 60)], now: t0)
        engine.completeSet(now: at(20))
        engine.startOpenRest(now: at(50))
        engine.tick(now: at(200))
        #expect(engine.currentStep?.isRest == true)
        engine.endOpenRest(now: at(200))
        #expect(engine.currentStep?.kind == .work)
        let recap = engine.recap(now: at(200))
        #expect(recap.restTime == 180)
        #expect(recap.restSkipped == 0)
    }

    @Test func pausingAnUntimedRestStopsItsClock() {
        var engine = SessionEngine(exercises: [reps("Curl")], now: t0)
        engine.startOpenRest(now: at(10))
        engine.pause(now: at(30))
        #expect(engine.openRestElapsed(at: at(300)) == 20)
        engine.resume(now: at(300))
        #expect(engine.openRestElapsed(at: at(310)) == 30)
        engine.endOpenRest(now: at(310))
        engine.completeSet(now: at(315))
        #expect(engine.lastRecord?.activeDuration == 15)
        #expect(engine.recap(now: at(315)).restTime == 30)
    }

    @Test func skipEndsTheRestAndKeepsTheSet() {
        var engine = SessionEngine(exercises: [reps("Curl", sets: 2)], now: t0)
        engine.startOpenRest(now: at(10))
        engine.skip(now: at(20))
        #expect(engine.state.stepIndex == 0)
        #expect(!engine.state.isOpenResting)
        #expect(engine.state.records.isEmpty)
    }

    @Test func completingOrEndingDuringTheRestStillCountsIt() {
        var engine = SessionEngine(exercises: [reps("Curl", sets: 2)], now: t0)
        engine.startOpenRest(now: at(10))
        engine.completeSet(now: at(40))
        #expect(engine.lastRecord?.activeDuration == 10)
        #expect(!engine.state.isOpenResting)
        engine.startOpenRest(now: at(45))
        engine.end(now: at(60))
        let recap = engine.recap(now: at(60))
        #expect(recap.restTime == 45)
        #expect(recap.activeTime == 15)
    }

    @Test func aHardCapStillRunsOutDuringTheRest() {
        var a = reps("A")
        a.chainRepeatCount = 5
        a.groupTimeBudget = 60
        a.groupTimeBudgetScope = .wholeChain
        var engine = SessionEngine(exercises: [a, reps("B", linked: true), reps("C")], now: t0)
        engine.startOpenRest(now: at(20))
        #expect(engine.nextEventDate == at(60))
        let events = engine.tick(now: at(90))
        #expect(events.contains(.budgetExpired))
        #expect(engine.currentExercise?.name == "C")
        #expect(!engine.state.isOpenResting)
        #expect(engine.recap(now: at(90)).restTime == 40)
    }

    @Test func undoLeavesNoRestBehind() {
        var engine = SessionEngine(exercises: [reps("Curl", sets: 3)], now: t0)
        engine.completeSet(now: at(10))
        engine.startOpenRest(now: at(12))
        engine.undo(now: at(20))
        #expect(engine.state.stepIndex == 0)
        #expect(!engine.state.isOpenResting)
    }

    @Test func theWatchMirrorsTheRest() throws {
        var engine = SessionEngine(exercises: [reps("Curl", sets: 2)], now: t0)
        engine.startOpenRest(now: at(10))
        let sync = SessionSync(workoutID: UUID(), revision: 1, engine: engine, kind: .timer)
        let data = try JSONEncoder().encode(WorkoutCommand.sync(sync))
        guard case .sync(let received) = try JSONDecoder().decode(WorkoutCommand.self, from: data) else {
            Issue.record("not a sync")
            return
        }
        let mirror = SessionEngine(exercises: received.exercises, state: received.state)
        #expect(mirror.phaseStyle() == .openRest)
        #expect(mirror.openRestElapsed(at: at(25)) == 15)
    }

    @Test func dataSavedBeforeTheseExistedStillLoads() throws {
        func without(_ key: String, _ data: Data) throws -> Data {
            var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            object[key] = nil
            return try JSONSerialization.data(withJSONObject: object)
        }
        let exercise = try JSONDecoder().decode(Exercise.self, from: without("showsSetTimer", JSONEncoder().encode(reps("Curl"))))
        #expect(!exercise.showsSetTimer)
        let state = SessionState(phaseStart: t0, startedAt: t0)
        #expect(try JSONDecoder().decode(SessionState.self, from: without("openRestStart", JSONEncoder().encode(state))) == state)
    }
}

// MARK: - Phase alerts

@MainActor
struct SessionAlertTests {
    @Test func bothDevicesBuildTheSameAlerts() {
        var phone = SessionEngine(exercises: [timed("Tea", sets: 2, duration: 30)], now: t0)
        let early = phone.upcomingAlerts(kind: .timer, after: t0)
        #expect(early.first?.fireDate == at(30))
        #expect(early.first?.title == "Interval Complete")
        #expect(early.last?.body == "All Done!")
        #expect(Set(early.map(\.identifier)).count == early.count)

        // Scheduled again a phase later, each remaining alert keeps its identifier and time.
        phone.tick(now: at(30))
        #expect(phone.upcomingAlerts(kind: .timer, after: at(31)) == Array(early.dropFirst()))
        let sync = SessionSync(workoutID: UUID(), revision: 2, engine: phone, kind: .timer)
        let watch = SessionEngine(exercises: sync.exercises, state: sync.state)
        #expect(watch.upcomingAlerts(kind: .timer, after: at(31)) == Array(early.dropFirst()))
    }

    @Test func noAlertsWhilePausedOrWaitingForThePerson() {
        var engine = SessionEngine(exercises: [timed("Tea", sets: 2, duration: 30)], now: t0)
        engine.startOpenRest(now: at(5))
        #expect(engine.upcomingAlerts(kind: .timer, after: at(5)).isEmpty)
        engine.endOpenRest(now: at(10))
        #expect(engine.upcomingAlerts(kind: .timer, after: at(10)).first?.fireDate == at(35))
        engine.pause(now: at(12))
        #expect(engine.upcomingAlerts(kind: .timer, after: at(12)).isEmpty)
        #expect(SessionEngine(exercises: [reps("Curl")], now: t0).upcomingAlerts(kind: .workout, after: t0).isEmpty)
    }

    @Test func syncFromAnOlderVersionStillLoads() throws {
        let sync = SessionSync(workoutID: UUID(), revision: 1, engine: SessionEngine(exercises: [reps("Curl")], now: t0), kind: .timer)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(sync)) as? [String: Any])
        #expect(object["kind"] as? String == "timer")
        object["kind"] = nil
        #expect(try JSONDecoder().decode(SessionSync.self, from: JSONSerialization.data(withJSONObject: object)).kind == nil)
    }
}

// MARK: - One exercise's history

@MainActor
struct ExerciseHistoryTests {
    private func set(_ name: String, reps: Int? = nil, weight: Double? = nil, unit: WeightUnit = .lbs,
                     seconds: TimeInterval = 40, skipped: Bool = false) -> SetRecord {
        SetRecord(exerciseID: UUID(), exerciseIndex: 0, exerciseName: name, round: 1, reps: reps, weight: weight,
                  weightUnit: unit, activeDuration: seconds, skipped: skipped, completedAt: t0)
    }

    private func workout(_ day: Double, kind: SessionKind = .workout, _ sets: [SetRecord]) -> CompletedWorkout {
        CompletedWorkout(date: at(day * 86_400), kind: kind, routineName: "Push", duration: 600, completedNaturally: true, records: sets)
    }

    @Test func keepsOnlyThisExercisesCompletedSetsOldestFirst() {
        let history = ExerciseHistory(workouts: [
            workout(3, [set("Bench", reps: 8, weight: 140), set("Row", reps: 8, weight: 200)]),
            workout(1, [set("Bench", reps: 10, weight: 135), set("Bench", weight: 135, skipped: true)]),
            workout(2, [set("Row", reps: 5)]),
            workout(4, kind: .timer, [set("Bench")]),
        ]) { $0 == "Bench" }
        #expect(history.entries.map(\.date) == [at(86_400), at(3 * 86_400)])
        #expect(history.entries.allSatisfy { $0.sets.count == 1 })
        #expect(history.points(.topWeight).map(\.value) == [135, 140])
        #expect(history.points(.estimatedMax).first?.value == 135 * (1 + 10.0 / 30))
    }

    @Test func offersOnlyMetricsWithData() {
        let pushUps = ExerciseHistory(workouts: [workout(1, [set("Push-Up", reps: 20)])]) { _ in true }
        #expect(pushUps.availableMetrics == [.bestReps])
        let plank = ExerciseHistory(workouts: [workout(1, [set("Plank", seconds: 60)])]) { _ in true }
        #expect(plank.availableMetrics == [.longestSet])
        #expect(ExerciseHistory(workouts: []) { _ in true }.availableMetrics.isEmpty)
    }

    @Test func mixedUnitsAreShownInTheLatestOne() throws {
        let history = ExerciseHistory(workouts: [
            workout(1, [set("Bench", reps: 5, weight: 220.46226218, unit: .lbs)]),
            workout(2, [set("Bench", reps: 5, weight: 102.5, unit: .kg)]),
        ]) { _ in true }
        #expect(history.unit == .kg)
        let first = try #require(history.points(.topWeight).first?.value)
        #expect(abs(first - 100) < 0.001)
    }

    @Test func looksUpEachNameOnce() {
        var asked: [String] = []
        _ = ExerciseHistory(workouts: (1...5).map { workout(Double($0), [set("Bench", reps: 5), set("Row", reps: 5)]) }) {
            asked.append($0)
            return true
        }
        #expect(asked.sorted() == ["Bench", "Row"])
    }
}
