import Foundation
import WatchKit
internal import Combine

/// Display state for the watch workout UI.
///
/// The iPhone is the timer authority. It sends a full `SessionSync` (exercise list + engine state)
/// on every change; the watch rebuilds the same `SessionEngine` from it, so every label here —
/// round, rest, Up Next, Timed Superset time left — comes from the exact same code the iPhone
/// uses. (Previously the watch re-derived Up Next on its own from an index and a few flags, and
/// got supersets with in-chain rests wrong.)
@MainActor
final class WatchWorkoutEngine: ObservableObject {

    @Published private(set) var mirror: SessionEngine?
    @Published var exercises: [Exercise] = []
    @Published var kind: SessionKind = .workout
    /// Optimistic local pause flag (the iPhone's next sync confirms or corrects it).
    @Published var isPaused = false
    @Published var isWorkoutRunning = false
    @Published var timeRemaining: TimeInterval = 0
    @Published var healthKitEnabled = false
    @Published var activityTypeName: String?
    @Published private(set) var setsCompleted = 0
    @Published private(set) var exercisesPerformed = 0
    @Published private(set) var now = Date()

    private(set) var workoutID: UUID?
    /// The last session whose end was reported, so its recap shows once.
    private var endedWorkoutID: UUID?
    private var lastRevision = -1

    // MARK: Derived

    var isCompleted: Bool { mirror?.state.isFinished ?? false }
    var isResting: Bool { mirror?.currentStep?.isRest ?? false }
    var phaseEndDate: Date? { mirror?.state.phaseEnd }

    /// The exercise to headline — during a rest, the one coming up (matches the phone).
    var currentExerciseIndex: Int { mirror?.headlineExerciseIndex() ?? 0 }

    var currentExercise: Exercise? {
        guard let mirror, let index = mirror.headlineExerciseIndex() else { return nil }
        return mirror.exercises[index]
    }

    var displayExerciseNumber: Int { exercises.isEmpty ? 0 : currentExerciseIndex + 1 }

    var currentExerciseName: String {
        mirror?.displayName(ofExercise: currentExerciseIndex, kind: kind) ?? kind.itemName
    }

    var progressLabel: String { mirror?.progressLabel(kind: kind) ?? "" }

    var phaseStyle: PhaseStyle { mirror?.phaseStyle() ?? .finished }

    var upNextText: String { mirror?.upNextText(kind: kind, now: now) ?? "" }

    /// Count-up clocks, from the same engine calls as the phone's.
    var openRestElapsed: TimeInterval { mirror?.openRestElapsed(at: now) ?? 0 }
    var setTimerElapsed: TimeInterval? { mirror?.setTimerElapsed(at: now) }

    var windowTimeRemaining: TimeInterval? { mirror?.windowTimeRemaining(at: now) }

    var totalSets: Int { mirror?.plan.workStepCount ?? 0 }

    // MARK: Lifecycle

    /// Show the workout UI immediately when a session starts (from either device). The
    /// iPhone's first sync follows within moments; until then the watch shows the first step
    /// from a locally built engine.
    func startWorkout(exercises: [Exercise], kind: SessionKind, healthKitEnabled: Bool, activityType: String?, workoutID: UUID? = nil) {
        self.exercises = exercises
        self.kind = kind
        self.mirror = SessionEngine(exercises: exercises, now: Date())
        self.isPaused = false
        self.isWorkoutRunning = true
        self.healthKitEnabled = healthKitEnabled
        self.activityTypeName = activityType
        self.workoutID = workoutID
        self.lastRevision = -1
        self.setsCompleted = 0
        self.exercisesPerformed = 0
        tickTimer()
    }

    func stopWorkout() {
        isWorkoutRunning = false
        mirror = nil
    }

    /// Apply the iPhone's authoritative state. Returns true if this sync finished the workout.
    @discardableResult
    func apply(_ sync: SessionSync) -> Bool {
        if sync.workoutID != workoutID {
            // Another workout (or none running here). Adopt it only if it's live — a stale state
            // parked in the application context from an earlier session is ignored.
            guard !sync.state.isFinished, Date().timeIntervalSince(sync.state.phaseStart) < 3 * 3600 else { return false }
            lastRevision = -1
        }
        guard sync.revision > lastRevision else { return false }
        workoutID = sync.workoutID
        // Without these, a session joined late keeps the last one's kind and Health settings.
        if let syncKind = sync.kind {
            kind = syncKind
            if syncKind == .timer {
                healthKitEnabled = false
                activityTypeName = nil
            }
        }
        lastRevision = sync.revision
        exercises = sync.exercises
        mirror = SessionEngine(exercises: sync.exercises, state: sync.state)
        isPaused = sync.state.isPaused
        setsCompleted = sync.setsCompleted
        exercisesPerformed = sync.exercisesPerformed
        if !isWorkoutRunning && !sync.state.isFinished { isWorkoutRunning = true }
        tickTimer()
        // Not "was it finished here": the watch counts along, so it has often got there first.
        guard sync.state.isFinished, endedWorkoutID != sync.workoutID else { return false }
        endedWorkoutID = sync.workoutID
        return true
    }

    #if DEBUG
    // MARK: Screenshot mode

    /// When set, the display clock is frozen at this moment and the engine never advances.
    private(set) var frozenNow: Date?

    /// Shows a prebuilt engine state (see `ScreenshotScenes`) without a phone or a ticking clock.
    func loadFrozen(_ frozen: FrozenSession) {
        let recap = frozen.engine.recap(now: frozen.now)
        exercises = frozen.engine.exercises
        kind = frozen.kind
        mirror = frozen.engine
        isPaused = false
        isWorkoutRunning = true
        healthKitEnabled = frozen.kind == .workout
        setsCompleted = recap.setsCompleted
        exercisesPerformed = recap.exercisesPerformed
        frozenNow = frozen.now
        now = frozen.now
        timeRemaining = frozen.engine.timeRemaining(at: frozen.now) ?? 0
    }
    #endif

    // MARK: Display timer

    /// Called every display tick. The engine is deterministic, so the watch advances its own copy
    /// through timed phases — it keeps counting correctly even when the iPhone is locked and
    /// can't send updates. The iPhone's next sync is still authoritative.
    func tickTimer() {
        #if DEBUG
        if frozenNow != nil { return }
        #endif
        now = Date()
        guard var engine = mirror, !isPaused, !engine.state.isFinished else { return }
        let events = engine.tick(now: now)
        if events.contains(.phaseChanged) {
            WKInterfaceDevice.current().play(.notification)
        }
        if !events.isEmpty { mirror = engine }
        timeRemaining = engine.timeRemaining(at: now) ?? 0
    }

    func recalculateOnWake() { tickTimer() }

    func formatTime(_ time: TimeInterval) -> String { SessionFormat.time(time) }
}
