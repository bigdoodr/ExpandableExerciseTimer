import Testing
import Foundation
import FitnessData
@testable import ExerciseTimer

/// The routine file on the site (bundled as fitness-routines.json) carries copies of the
/// built-in routines, marked `builtIn` with each one's fixed id. These tests keep the copies
/// honest and make sure a built-in is never added to Saved a second time.
@MainActor
struct RoutineFeedTests {
    private func key(_ e: Exercise) -> String {
        "\(e.name)|\(e.isTimeBased)|\(e.sets)|\(e.exerciseDuration)|\(e.restDuration)|\(String(describing: e.targetReps))|\(String(describing: e.targetRepsMax))|\(String(describing: e.weight))|\(String(describing: e.notes))|\(e.isSupersetContinuation)|\(e.chainRepeatCount)|\(String(describing: e.groupTimeBudget))|\(e.groupTimeBudgetScope)"
    }

    @Test func builtInsMatchTheFile() throws {
        let feed = RoutineFeed.shared.routines
        for builtIn in PreloadedRoutines.all {
            let entry = try #require(feed.first { $0.builtInID(for: .exerciseTimer) == builtIn.id.uuidString },
                                     "\(builtIn.name) is missing from the routine file")
            let made = try #require(Routine(feed: entry))
            #expect(made.name == builtIn.name)
            #expect(made.series == builtIn.seriesName)
            #expect(made.exercises.map(key) == builtIn.exercises.map(key), "\(builtIn.name) differs from the routine file")
        }
    }

    @Test func builtInsAreNeverPending() {
        let builtInIDs = Set(PreloadedRoutines.all.map(\.id.uuidString))
        #expect(RoutineFeed.shared.pending.allSatisfy { $0.builtInID(for: .exerciseTimer).map { !builtInIDs.contains($0) } ?? true })
    }

    @Test func browseListsNoBuiltIns() {
        let builtInNames = Set(PreloadedRoutines.all.map(\.name))
        #expect(RoutineFeed.shared.browsable.allSatisfy { !builtInNames.contains($0.name) })
    }

    @Test func feedIDSurvivesSaving() throws {
        let routine = Routine(name: "Feed", exercises: [Exercise()], feedID: "feed-routine", feedRevision: 2)
        let back = try JSONDecoder().decode(Routine.self, from: JSONEncoder().encode(routine))
        #expect(back.feedID == "feed-routine")
        #expect(back.feedRevision == 2)
    }

    // MARK: Series sections

    private func entry(_ id: String, name: String, series: String?, category: String? = nil) -> FeedRoutine {
        FeedRoutine(id: id, name: name, apps: [.exerciseTimer], style: .sets, series: series, category: category,
                    steps: [FeedStep(name: "Squat", sets: 3, reps: 10)])
    }

    @Test func seriesRoutineGetsItsOwnSection() throws {
        let made = try #require(Routine(feed: entry("a", name: "A", series: "Plan", category: "Legs")))
        #expect(made.seriesSection == "Plan")
        #expect(made.category == nil)
        let back = try JSONDecoder().decode(Routine.self, from: JSONEncoder().encode(made))
        #expect(back.seriesSection == "Plan")

        let loose = try #require(Routine(feed: entry("b", name: "B", series: nil, category: "Legs")))
        #expect(loose.seriesSection == nil)
        #expect(loose.category == "Legs")
    }

    @Test func addedProgramsAreOneRowPerSeries() throws {
        let feed = RoutineFeed.shared
        let program = try #require(feed.programs.first { $0.series != nil && $0.routines.count > 2 })
        var saved = try program.routines.prefix(3).map { try #require(Routine(feed: $0)) }
        saved[1].name = "My version"
        saved[2].category = "Favorites"
        saved.append(Routine(name: "Mine", exercises: [Exercise()]))
        saved.append(Routine(name: "Old", exercises: [Exercise()], feedID: "gone", series: "Retired Plan"))

        let added = feed.addedPrograms(in: saved)
        #expect(added.map(\.series) == [program.series, "Retired Plan"])
        #expect(added[0].title == program.title)
        #expect(added[0].routines.map(\.id) == [saved[0].id, saved[1].id])
        #expect(added[0].displayNames[saved[0].id] == program.shortNames[program.routines[0].id])
        #expect(added[0].displayNames[saved[1].id] == "My version")
        #expect(added[1].title == "Retired Plan")
        #expect(added[1].displayNames.values.sorted() == ["Old"])
    }

    @Test func everyProgramHasAFilter() {
        let feed = RoutineFeed.shared
        let groups = feed.groups(of: feed.programs)
        #expect(groups == feed.file?.groups)
        #expect(feed.programs.allSatisfy { program in program.group.map(groups.contains) ?? false })
    }

    @Test func aCategoryMovesASeriesRoutineOutOfItsSection() {
        var routine = Routine(name: "A", exercises: [Exercise()], series: "Plan")
        routine.category = "Favorites"
        #expect(routine.seriesSection == nil)
        routine.category = "  "
        #expect(routine.seriesSection == "Plan")
    }

    @Test func oldSeriesFoldersBecomeSections() {
        let feed = [entry("a", name: "A", series: "Plan"), entry("b", name: "B", series: "Plan")]
        let saved = [
            Routine(name: "A", exercises: [Exercise()], category: "Plan", feedID: "a", feedRevision: 1),
            Routine(name: "B", exercises: [Exercise()], category: "Plan"),
            Routine(name: "A", exercises: [Exercise()], category: "Mine", feedID: "a"),
            Routine(name: "My own", exercises: [Exercise()], category: "Plan")
        ]
        let moved = RoutineFeed.movingSeriesFolders(in: saved, feed: feed)
        #expect(moved.map(\.seriesSection) == ["Plan", "Plan", nil, nil])
        #expect(moved.map(\.category) == [nil, nil, "Mine", "Plan"])
        #expect(moved[1].feedID == "b")
        #expect(RoutineFeed.movingSeriesFolders(in: moved, feed: feed) == moved)
    }
}
