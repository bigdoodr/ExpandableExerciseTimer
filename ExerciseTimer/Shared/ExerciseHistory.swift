import Foundation

// MARK: - One exercise's history
//
// Pulls a single exercise out of the workout log, one entry per workout, and works out the figures
// the history screen charts. Foundation only, so it's unit-tested without any UI.

/// What was done for one exercise in one workout.
struct ExerciseHistoryEntry: Identifiable, Equatable {
    /// The workout's id.
    let id: UUID
    let date: Date
    let routineName: String?
    /// Completed sets only, in the order they were done.
    let sets: [SetRecord]
}

/// The figures that can be charted, in the order the picker offers them.
enum ExerciseMetric: String, CaseIterable, Identifiable {
    case estimatedMax, topWeight, bestReps, longestSet
    var id: String { rawValue }

    /// Short enough for a segmented control.
    var title: String {
        switch self {
        case .estimatedMax: return "Est. 1RM"
        case .topWeight: return "Weight"
        case .bestReps: return "Reps"
        case .longestSet: return "Time"
        }
    }

    var explanation: String {
        switch self {
        case .estimatedMax: return "Estimated one-rep max: the most you could likely lift once, worked out from your best set each workout. It's least accurate for sets of more than about 10 reps."
        case .topWeight: return "The heaviest weight you used in each workout."
        case .bestReps: return "The most reps you did in one set in each workout."
        case .longestSet: return "Your longest set in each workout."
        }
    }
}

struct ExerciseHistory: Equatable {
    /// Oldest first.
    let entries: [ExerciseHistoryEntry]
    /// Every weight is shown in the unit used most recently, so one chart never mixes lb and kg.
    let unit: WeightUnit

    /// `matches` decides whether a logged exercise name is this exercise. It's asked once per
    /// distinct name, because looking a name up in the exercise file isn't free.
    init(workouts: [CompletedWorkout], matches: (String) -> Bool) {
        var known: [String: Bool] = [:]
        func isMatch(_ name: String) -> Bool {
            if let answer = known[name] { return answer }
            let answer = matches(name)
            known[name] = answer
            return answer
        }
        entries = workouts
            .filter { $0.kind == .workout }
            .compactMap { workout in
                let sets = workout.records.filter { !$0.skipped && isMatch($0.exerciseName) }
                guard !sets.isEmpty else { return nil }
                return ExerciseHistoryEntry(id: workout.id, date: workout.date, routineName: workout.routineName, sets: sets)
            }
            .sorted { $0.date < $1.date }
        unit = entries.last { $0.sets.contains { ($0.weight ?? 0) > 0 } }?
            .sets.last { ($0.weight ?? 0) > 0 }?.weightUnit ?? .lbs
    }

    /// The best set's figure for one workout, or `nil` when that workout has nothing to show.
    func value(_ metric: ExerciseMetric, for entry: ExerciseHistoryEntry) -> Double? {
        let values: [Double] = entry.sets.compactMap { set in
            switch metric {
            case .estimatedMax:
                guard let weight = set.weight, weight > 0, let reps = set.reps, reps > 0 else { return nil }
                return Progression.estimatedOneRepMax(weight: converted(weight, from: set.weightUnit), reps: reps)
            case .topWeight:
                guard let weight = set.weight, weight > 0 else { return nil }
                return converted(weight, from: set.weightUnit)
            case .bestReps:
                guard let reps = set.reps, reps > 0 else { return nil }
                return Double(reps)
            case .longestSet:
                // Rep-based sets have a duration too, but a longer one isn't better.
                guard set.reps == nil, set.activeDuration > 0 else { return nil }
                return set.activeDuration
            }
        }
        return values.max()
    }

    func points(_ metric: ExerciseMetric) -> [(entry: ExerciseHistoryEntry, value: Double)] {
        entries.compactMap { entry in value(metric, for: entry).map { (entry, $0) } }
    }

    /// The metrics this exercise has any data for: no weight for bodyweight moves, no reps for planks.
    var availableMetrics: [ExerciseMetric] {
        ExerciseMetric.allCases.filter { metric in entries.contains { value(metric, for: $0) != nil } }
    }

    func format(_ value: Double, _ metric: ExerciseMetric) -> String {
        switch metric {
        case .estimatedMax: return SessionFormat.weight(value.rounded(), unit: unit)
        case .topWeight: return SessionFormat.weight(value, unit: unit)
        case .bestReps: return "\(Int(value)) rep\(Int(value) == 1 ? "" : "s")"
        case .longestSet: return SessionFormat.time(value)
        }
    }

    private func converted(_ weight: Double, from other: WeightUnit) -> Double {
        guard other != unit else { return weight }
        return unit == .kg ? weight * 0.45359237 : weight / 0.45359237
    }
}

extension SetRecord {
    /// "10 reps · 135 lbs" or "0:45 · Bodyweight", as it was logged.
    var historyText: String {
        [reps.map { "\($0) rep\($0 == 1 ? "" : "s")" } ?? SessionFormat.time(activeDuration),
         SessionFormat.weight(weight, unit: weightUnit)].joined(separator: " · ")
    }
}
