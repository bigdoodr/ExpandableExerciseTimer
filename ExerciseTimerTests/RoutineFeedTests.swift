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
            #expect(made.category == builtIn.seriesName)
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
}
