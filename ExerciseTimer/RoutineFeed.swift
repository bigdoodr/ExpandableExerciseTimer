// RoutineFeed.swift
// Routines Casey adds to the site's routine file (fitness/v1/routines.json), read through the
// shared FitnessData package: the copy bundled in the app, the last download, and a fresh check
// at most once a day (every launch in a test build pointed at a draft branch).
//
// The built-in routines are in the file too, marked `builtIn`, and are never added a second
// time. FeedInbox remembers which feed routines were added or deleted, so a routine is added
// once and one the person deleted stays deleted.
//
// Test builds can read a draft branch: add the launch argument
//   -FitnessDataBaseURL https://raw.githubusercontent.com/bigdoodr/bigdoodr.github.io/<branch>/fitness/v1/
// (see Packages/FitnessData/README.md).

import FitnessData
import Foundation
import Observation

@MainActor
@Observable
final class RoutineFeed {
    static let shared = RoutineFeed()

    /// The routine file in use: the newer of the last download and the bundled copy.
    private(set) var file: RoutineFile?

    private static let inboxKey = "routineFeedInbox_v1"
    private var inbox: FeedInbox

    private static let routineFile = RemoteFile<RoutineFile>(
        fileName: "routines.json",
        bundledData: { Bundle.main.url(forResource: "fitness-routines", withExtension: "json").flatMap { try? Data(contentsOf: $0) } }
    )

    private init() {
        file = Self.routineFile.loadLocal()?.file
        inbox = FeedInbox.load(from: AppDefaults.store, key: Self.inboxKey)
    }

    /// Check the site for a newer routine file. Call this on app launch.
    func refresh() async {
        switch await Self.routineFile.refresh(force: FitnessSource.isOverridden()) {
        case .updated(let newer):
            file = newer
        case .failed(let error):
            print("RoutineFeed: routine file check failed, using the local copy. Error: \(error.localizedDescription)")
        case .ignored(let reason):
            print("RoutineFeed: ignored a download: \(reason)")
        case .skipped, .unchanged:
            break
        }
    }

    /// Every routine in the file that this app can play.
    var routines: [FeedRoutine] { file?.routines(for: .exerciseTimer) ?? [] }

    /// Routines not yet added to Saved, not deleted, and not already built into the app.
    var pending: [FeedRoutine] {
        file.map { inbox.pending(in: $0, app: .exerciseTimer) } ?? []
    }

    /// Copies a feed routine into `saved`. Does nothing if it's already there.
    @discardableResult
    func add(_ routine: FeedRoutine, to saved: inout [Routine]) -> Bool {
        guard !saved.contains(where: { $0.feedID == routine.id }), let made = Routine(feed: routine) else { return false }
        saved.append(made)
        inbox.markAdded(routine)
        inbox.save(to: AppDefaults.store, key: Self.inboxKey)
        return true
    }

    /// Called when routines are deleted from Saved, so a feed routine stays deleted.
    func noteDeleted(_ routines: [Routine]) {
        let ids = routines.compactMap(\.feedID)
        guard !ids.isEmpty else { return }
        ids.forEach { inbox.markRemoved($0) }
        inbox.save(to: AppDefaults.store, key: Self.inboxKey)
    }
}

extension Routine {
    /// A saved routine made from a feed routine, or nil if the app can't play it.
    /// Routines in a series are filed in a folder named for the series.
    init?(feed: FeedRoutine) {
        guard feed.isPlayable(in: .exerciseTimer) else { return nil }
        let exercises = feed.steps.map { Exercise(feed: $0, style: feed.style) }
        guard !exercises.isEmpty else { return nil }
        self.init(
            name: feed.name,
            exercises: exercises,
            kind: feed.kind == "timer" ? .timer : .workout,
            category: feed.series ?? feed.category,
            feedID: feed.id,
            feedRevision: feed.revision
        )
    }
}

extension Exercise {
    /// One step of a feed routine. A timed step done on each side becomes two sets.
    init(feed step: FeedStep, style: RoutineStyle) {
        self.init()
        name = step.name
        notes = step.notes
        restDuration = TimeInterval(step.rest ?? 0)
        if let seconds = step.seconds {
            isTimeBased = true
            exerciseDuration = TimeInterval(seconds)
        } else {
            isTimeBased = false
            targetReps = step.reps
            targetRepsMax = step.repsMax
        }
        switch style {
        case .timed:
            sets = step.isTwoSided ? 2 : 1
            if step.isTwoSided { notes = [notes, "One set per side."].compactMap { $0 }.joined(separator: " ") }
        case .sets:
            sets = step.sets ?? 1
            isSupersetContinuation = step.link ?? false
            chainRepeatCount = step.rounds ?? 1
            groupTimeBudget = step.timeBudget.map(TimeInterval.init)
            groupTimeBudgetScope = step.timeBudgetScope.flatMap(TimeBudgetScope.init(rawValue:)) ?? .perRound
        }
    }
}
