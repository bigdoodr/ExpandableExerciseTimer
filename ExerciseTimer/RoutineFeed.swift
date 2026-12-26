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

    /// Check the site for a newer routine file. Call this on app launch; pass `force` when the
    /// person asks (pull to refresh), which skips the once-a-day limit.
    func refresh(force: Bool = false) async {
        switch await Self.routineFile.refresh(force: force || FitnessSource.isOverridden()) {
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

    /// What the Browse screen lists: routines from the site that aren't built into the app.
    var browsable: [FeedRoutine] {
        routines.filter { $0.builtInID(for: .exerciseTimer) == nil && Routine(feed: $0) != nil }
    }

    /// The Browse screen's rows: a series, or a routine in none.
    var programs: [RoutineProgram] { RoutineProgram.programs(in: browsable) }

    /// The filters that have programs, in the file's order, then any the file doesn't list.
    func groups(of programs: [RoutineProgram]) -> [String] {
        let used = programs.compactMap(\.group)
        let listed = (file?.groups ?? []).filter(used.contains)
        var out = listed
        for name in used where !out.contains(name) { out.append(name) }
        return out
    }

    /// Programs added from Browse, in the order first added: one row each under My Programs.
    func addedPrograms(in saved: [Routine]) -> [AddedProgram] {
        var order: [String] = []
        var buckets: [String: [Routine]] = [:]
        for routine in saved {
            guard let series = routine.seriesSection else { continue }
            if buckets[series] == nil { order.append(series) }
            buckets[series, default: []].append(routine)
        }
        let known = Dictionary(programs.compactMap { p in p.series.map { ($0, p) } }, uniquingKeysWith: { first, _ in first })
        return order.map { AddedProgram(series: $0, routines: buckets[$0] ?? [], program: known[$0]) }
    }

    /// How many of those aren't in `saved` yet.
    func notYetAddedCount(in saved: [Routine]) -> Int {
        let added = Set(saved.compactMap(\.feedID))
        return browsable.filter { !added.contains($0.id) }.count
    }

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

    /// Moves routines that earlier versions filed in a folder named for their series into the
    /// series' program. Ones the person filed somewhere else stay where they are.
    static func movingSeriesFolders(in saved: [Routine], feed: [FeedRoutine]) -> [Routine] {
        let entries = feed.filter { $0.series != nil && $0.builtInID(for: .exerciseTimer) == nil }
        return saved.map { routine in
            guard routine.series == nil, let folder = routine.categoryName,
                  // Editing a routine used to drop its feed id, so fall back to its name.
                  let entry = entries.first(where: {
                      $0.series == folder && (routine.feedID == nil ? $0.name == routine.name : $0.id == routine.feedID)
                  }) else { return routine }
            var moved = routine
            moved.series = entry.series
            moved.category = nil
            if moved.feedID == nil, !saved.contains(where: { $0.feedID == entry.id }) {
                moved.feedID = entry.id
                moved.feedRevision = entry.revision
            }
            return moved
        }
    }
}

/// A program in the Routines tab: the saved routines from one series.
struct AddedProgram: Identifiable {
    let series: String
    let routines: [Routine]
    /// The program on the website, or nil when the file no longer has it.
    let program: RoutineProgram?

    var id: String { series }
    var title: String { program?.title ?? series }

    /// Each routine's name without the part its program's names share. One the person renamed
    /// keeps the name they gave it.
    var displayNames: [UUID: String] {
        let short = program?.shortNames ?? [:]
        let original = Dictionary((program?.routines ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return Dictionary(routines.map { routine -> (UUID, String) in
            guard let feedID = routine.feedID, original[feedID] == routine.name, let name = short[feedID] else {
                return (routine.id, routine.name)
            }
            return (routine.id, name)
        }, uniquingKeysWith: { first, _ in first })
    }
}

extension Routine {
    /// The category, trimmed; nil when it's blank.
    var categoryName: String? {
        guard let name = category?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        return name
    }

    /// The program under My Programs this routine is listed in, or nil when it belongs in My Workouts or
    /// My Timers. Giving a series routine a category files it there instead.
    var seriesSection: String? {
        guard let series, !series.isEmpty, categoryName == nil || categoryName == series else { return nil }
        return series
    }

    /// A saved routine made from a feed routine, or nil if the app can't play it.
    /// Routines in a series are listed together under My Programs in the Routines tab.
    init?(feed: FeedRoutine) {
        guard feed.isPlayable(in: .exerciseTimer) else { return nil }
        let exercises = feed.steps.map { Exercise(feed: $0, style: feed.style) }
        guard !exercises.isEmpty else { return nil }
        self.init(
            name: feed.name,
            exercises: exercises,
            kind: feed.kind == "timer" ? .timer : .workout,
            category: feed.series == nil ? feed.category : nil,
            feedID: feed.id,
            feedRevision: feed.revision,
            series: feed.series
        )
    }
}

extension Exercise {
    /// One step of a feed routine. A timed step done on each side becomes two sets.
    init(feed step: FeedStep, style: RoutineStyle) {
        self.init()
        name = step.name
        catalogID = step.exercise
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

extension PreloadedRoutine {
    /// A feed routine shown the way built-in routines are, for the Browse screen's preview.
    init?(feed: FeedRoutine) {
        guard let routine = Routine(feed: feed) else { return nil }
        self.init(
            name: feed.name,
            seriesName: feed.series,
            routineDescription: feed.description ?? "",
            source: feed.credit?.name ?? "",
            sourceURL: feed.credit?.url ?? "",
            sourceLinkLabel: feed.credit?.label ?? "Open Link",
            exercises: routine.exercises,
            accentColorName: feed.accent ?? "blue",
            systemImage: feed.icon ?? "dumbbell.fill"
        )
    }
}
