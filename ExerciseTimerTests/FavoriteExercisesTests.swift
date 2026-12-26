import Testing
import Foundation
import FitnessData
@testable import ExerciseTimer

/// Starring an exercise from the workout screen has to land on the same favorite the Library shows.
@MainActor
@Suite(.serialized)
struct FavoriteExercisesTests {
    private func exercise(_ name: String, catalogID: String? = nil) -> Exercise {
        var exercise = Exercise()
        exercise.name = name
        exercise.catalogID = catalogID
        return exercise
    }

    @Test func starringADatabaseExerciseStarsItsLibraryEntry() throws {
        let favorites = FavoriteExercises.shared
        let entry = try #require(ExerciseDatabase.shared.entry(named: "Push-Ups"))
        let wasStarred = favorites.isFavorite(entry)
        let linked = exercise("My push-up finisher", catalogID: entry.id)
        let byName = exercise("Push-Ups")

        favorites.toggle(linked)
        #expect(favorites.isFavorite(entry) == !wasStarred)
        #expect(favorites.isFavorite(byName) == !wasStarred)

        favorites.toggle(byName)
        #expect(favorites.isFavorite(entry) == wasStarred)
        #expect(!CustomExercises.shared.names.contains(linked.name))
    }

    @Test func starringACustomExerciseListsItInTheLibrary() throws {
        let favorites = FavoriteExercises.shared
        let customs = CustomExercises.shared
        let name = "Test Move \(UUID().uuidString)"

        favorites.toggle(exercise(name))
        #expect(favorites.isFavorite(custom: name))
        #expect(customs.libraryNames.contains(name))

        favorites.toggle(exercise(name))
        #expect(!favorites.isFavorite(custom: name))
        // Unstarring leaves it in My Exercises, as it does in the Library.
        let index = try #require(customs.names.firstIndex(of: name))
        customs.remove(atOffsets: IndexSet(integer: index))
    }
}
