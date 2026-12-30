import Foundation
import UserNotifications

// MARK: - Shared wording
//
// Every label that describes "where am I / what's next" is derived here from the engine, so the
// iPhone, Mac and Apple Watch can never disagree (they used to compute Up Next independently).

enum PhaseStyle: Equatable {
    case timedWork, manualWork, rest, openRest, finished
}

extension SessionEngine {
    func phaseStyle() -> PhaseStyle {
        guard let step = currentStep else { return .finished }
        if state.isOpenResting { return .openRest }
        if step.isRest { return .rest }
        return step.duration == nil ? .manualWork : .timedWork
    }

    func displayName(ofExercise index: Int, kind: SessionKind) -> String {
        guard exercises.indices.contains(index) else { return kind.itemName }
        let name = exercises[index].name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "\(kind.itemName) \(index + 1)" : name
    }

    /// The headline exercise. During a rest it's the exercise coming up next, which is what
    /// you're actually preparing for (the old UI kept showing the one you just finished).
    func headlineExerciseIndex() -> Int? {
        guard let step = currentStep else { return nil }
        if step.isRest { return nextWorkStep?.exerciseIndex ?? step.exerciseIndex }
        return step.exerciseIndex
    }

    /// "Set 2 of 4" or "Round 2 of 3", for the step the headline refers to.
    func progressLabel(kind: SessionKind) -> String {
        guard let step = currentStep else { return "" }
        let target = step.isRest ? (nextWorkStep ?? step) : step
        if plan.blocks[target.block].isSuperset {
            return "Round \(target.round) of \(target.roundCount)"
        }
        return "\(kind.setUnitSingular) \(target.round) of \(target.roundCount)"
    }

    /// Position of the headline exercise within its superset, e.g. "A2" style "2 of 3 in superset".
    func supersetPositionLabel(kind: SessionKind) -> String? {
        guard let index = headlineExerciseIndex(), let step = currentStep else { return nil }
        let block = plan.blocks[(step.isRest ? (nextWorkStep ?? step) : step).block]
        guard block.isSuperset, block.exerciseRange.contains(index) else { return nil }
        let position = index - block.exerciseRange.lowerBound + 1
        return "\(kind.supersetActionLabel) · \(position) of \(block.exerciseRange.count)"
    }

    /// How far through each block the session is (0…1), for the progress strip.
    func blockProgress(_ blockIndex: Int) -> Double {
        guard plan.blocks.indices.contains(blockIndex) else { return 0 }
        let current = currentStep?.block ?? plan.blocks.count
        if blockIndex < current { return 1 }
        if blockIndex > current { return 0 }
        let block = plan.blocks[blockIndex]
        return Double(state.stepIndex - block.firstStep) / Double(max(1, block.endStep - block.firstStep))
    }

    /// Each block's share of the strip, proportional to its number of steps.
    func blockWeights() -> [Double] {
        let sizes = plan.blocks.map { Double(max(1, $0.endStep - $0.firstStep)) }
        let total = sizes.reduce(0, +)
        return total > 0 ? sizes.map { $0 / total } : []
    }

    func phaseLabel(kind: SessionKind) -> String {
        switch phaseStyle() {
        case .timedWork: return kind.activePhaseLabel
        case .manualWork: return kind.manualPhaseLabel
        case .rest, .openRest: return kind.restPhaseLabel
        case .finished: return kind.upNextCompleteLabel
        }
    }

    func upNextText(kind: SessionKind, now: Date) -> String {
        guard let step = currentStep else { return "" }
        if step.isRest {
            // The headline already shows what's coming; Up Next looks one step further.
            guard let upcoming = nextWorkStep else { return "Up Next: \(kind.upNextCompleteLabel)" }
            return "Then: " + describeAfter(stepIndex: plan.steps.firstIndex(of: upcoming) ?? state.stepIndex, kind: kind, now: now)
        }
        return "Up Next: " + describeAfter(stepIndex: state.stepIndex, kind: kind, now: now)
    }

    /// The count-up clock for the set in progress: only rep-based sets whose exercise asks for it.
    func setTimerElapsed(at now: Date) -> TimeInterval? {
        guard phaseStyle() == .manualWork, currentExercise?.showsSetTimer == true else { return nil }
        return phaseElapsed(at: now)
    }

    private func describeAfter(stepIndex: Int, kind: SessionKind, now: Date) -> String {
        let i = stepIndex + 1
        guard plan.steps.indices.contains(i) else { return kind.upNextCompleteLabel }
        let next = plan.steps[i]
        switch next.kind {
        case .rest:
            return "\(kind == .workout ? "Rest" : "Break") (\(SessionFormat.time(next.duration ?? 0)))"
        case .budgetRest:
            if let w = next.window, let deadline = state.windowDeadlines[w] {
                let left = max(0, deadline.timeIntervalSince(state.pausedAt ?? now))
                return left > 0 ? "\(kind == .workout ? "Rest" : "Break") (\(SessionFormat.time(left)) left over)" : describeAfter(stepIndex: i, kind: kind, now: now)
            }
            return kind == .workout ? "Rest (leftover time)" : "Break (leftover time)"
        case .work:
            var text = displayName(ofExercise: next.exerciseIndex, kind: kind)
            let current = plan.steps[stepIndex]
            if plan.blocks[next.block].isSuperset && next.round != current.round && next.block == current.block {
                text += " – Round \(next.round)"
            }
            let summary = exercises[next.exerciseIndex].quickSummary
            return summary.isEmpty ? text : "\(text) · \(summary)"
        }
    }
}

enum SessionFormat {
    static func time(_ interval: TimeInterval) -> String {
        let total = Int(interval.rounded(.up))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// For clocks that count up: whole seconds passed, so they start at 0:00.
    static func elapsed(_ interval: TimeInterval) -> String {
        time(max(0, interval).rounded(.down))
    }

    static func weight(_ weight: Double?, unit: WeightUnit) -> String {
        guard let weight, weight > 0 else { return "Bodyweight" }
        let n = weight.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(weight)) : String(format: "%.1f", weight)
        return "\(n) \(unit.rawValue)"
    }

    static func reps(_ reps: Int?, max: Int?) -> String {
        guard let reps else { return "AMRAP" }
        if let max, max != reps { return "\(reps)–\(max) reps" }
        return "\(reps) reps"
    }
}

// MARK: - Phase alerts

/// A notification for the end of a phase. The iPhone and the watch build the same ones, with the
/// same identifiers, so the system can treat a pair as one alert.
struct SessionAlert: Equatable {
    nonisolated static let identifierPrefix = "exercisePhaseEnd"

    var identifier: String
    var title: String
    var body: String
    var fireDate: Date

    func request(from now: Date) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(0.1, fireDate.timeIntervalSince(now)), repeats: false)
        return UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
    }
}

extension SessionEngine {
    /// Every upcoming phase end that will happen without input (up to the next rep-based set).
    /// Identifiers come from the step, so both devices agree on them whenever each one schedules.
    func upcomingAlerts(kind: SessionKind, after now: Date, limit: Int = 24) -> [SessionAlert] {
        guard !state.isPaused else { return [] }
        var alerts: [SessionAlert] = []
        var projection = self
        while alerts.count < limit, let step = projection.currentStep,
              let fire = projection.nextEventDate, fire > now {
            let identifier = "\(SessionAlert.identifierPrefix)-\(projection.state.stepIndex)"
            projection.tick(now: fire)
            var alert = SessionAlert(identifier: identifier, title: kind.activeCompleteNotificationTitle, body: "", fireDate: fire)
            if step.isRest {
                alert.title = kind.restCompleteNotificationTitle
                if let next = projection.currentStep, next.kind == .work {
                    alert.body = "Up next: \(projection.displayName(ofExercise: next.exerciseIndex, kind: kind))"
                }
            } else {
                alert.body = projection.state.isFinished ? kind.recapCompletedTitle : projection.phaseLabel(kind: kind).capitalized
            }
            alerts.append(alert)
            if projection.state.isFinished { break }
        }
        return alerts
    }
}

// MARK: - Watch sync payload

/// Everything the watch needs to mirror the phone exactly: the (possibly edited) exercise list and
/// the engine state. The watch compiles the same `WorkoutPlan` locally, so it derives the same
/// labels. Sent whole on every change — a few KB — so a dropped message self-heals on the next one.
struct SessionSync: Codable, Equatable {
    var workoutID: UUID
    var revision: Int
    var exercises: [Exercise]
    /// Engine state, with the set log trimmed to the last record to keep the payload small.
    var state: SessionState
    /// Counts from the full set log, for the watch's recap.
    var setsCompleted: Int
    var exercisesPerformed: Int
    /// Workout or plain timer, for a watch that missed the `.start`. Nil from versions before this.
    var kind: SessionKind?
}

extension SessionSync {
    init(workoutID: UUID, revision: Int, engine: SessionEngine, kind: SessionKind) {
        var trimmed = engine.state
        trimmed.records = engine.lastRecord.map { [$0] } ?? []
        let done = engine.state.records.filter { !$0.skipped }
        self.init(workoutID: workoutID, revision: revision, exercises: engine.exercises, state: trimmed,
                  setsCompleted: done.count, exercisesPerformed: Set(done.map(\.exerciseIndex)).count, kind: kind)
    }
}
