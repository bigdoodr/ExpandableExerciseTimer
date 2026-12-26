// ExerciseDatabase.swift
// The shared exercise file on the site (fitness/v1/exercises.json), read through the FitnessData
// package the same way RoutineFeed reads routines.json: the copy bundled in the app, the last
// download, and a fresh check at launch, at most once an hour.
//
// It powers the Exercise Name suggestions, and tells the rest of the app which database
// exercise an `Exercise` is (for videos and the Library), whether it was picked from the
// suggestions (`catalogID`) or only typed or saved by name.

import FitnessData
import Foundation
import Observation

/// One row under the Exercise Name field.
struct ExerciseSuggestion: Identifiable, Equatable {
    /// The database id, or nil for one of the person's own exercises.
    let catalogID: String?
    let name: String
    /// A second line: the alias that matched, or the equipment it needs.
    let detail: String?

    var id: String { catalogID ?? "custom:" + name }
    var isCustom: Bool { catalogID == nil }
}

@MainActor
@Observable
final class ExerciseDatabase {
    static let shared = ExerciseDatabase()

    /// The newer of the last download and the bundled copy; nil only if neither can be read.
    private(set) var library: ExerciseLibrary?

    private static let databaseFile = RemoteFile<ExerciseFile>(
        fileName: "exercises.json",
        bundledData: { Bundle.main.url(forResource: "fitness-exercises", withExtension: "json").flatMap { try? Data(contentsOf: $0) } },
        // An unchanged file costs one small request, so new exercises can show up the same day.
        minimumInterval: 60 * 60
    )

    private init() {
        library = Self.databaseFile.loadLocal().map { ExerciseLibrary($0.file) }
    }

    /// Check the site for a newer file. Call this on app launch.
    func refresh(force: Bool = false) async {
        switch await Self.databaseFile.refresh(force: force || FitnessSource.isOverridden()) {
        case .updated(let newer):
            library = ExerciseLibrary(newer)
        case .failed(let error):
            print("ExerciseDatabase: exercise file check failed, using the local copy. Error: \(error.localizedDescription)")
        case .ignored(let reason):
            print("ExerciseDatabase: ignored a download: \(reason)")
        case .skipped, .unchanged:
            break
        }
    }

    // MARK: - Suggestions

    /// What to offer under the Exercise Name field: the person's own exercises and the database's,
    /// best match first. Empty when nothing is typed.
    func suggestions(for text: String, customs: [String], limit: Int = 6) -> [ExerciseSuggestion] {
        let typed = SearchKey(text)
        guard !typed.compact.isEmpty else { return [] }

        var ranked: [(suggestion: ExerciseSuggestion, rank: Int, order: Int)] = []
        for (index, name) in customs.enumerated() {
            if let rank = SearchKey(name).rank(for: typed) {
                ranked.append((ExerciseSuggestion(catalogID: nil, name: name, detail: "Your exercise"), rank, index))
            }
        }
        if let library {
            for (index, match) in library.search(text, app: .exerciseTimer, limit: limit).enumerated() {
                // `search` already ranks its own results; rank them again only to merge with customs.
                let rank = SearchKey(match.matchedName).rank(for: typed) ?? 3
                let detail = match.matchedName == match.exercise.name
                    ? equipmentSummary(for: match.exercise, in: library)
                    : "Also called \(match.matchedName)"
                ranked.append((ExerciseSuggestion(catalogID: match.exercise.id, name: match.exercise.name, detail: detail),
                               rank, customs.count + index))
            }
        }
        ranked.sort { $0.rank != $1.rank ? $0.rank < $1.rank : $0.order < $1.order }
        return Array(ranked.prefix(limit).map { $0.suggestion })
    }

    private func equipmentSummary(for entry: ExerciseEntry, in library: ExerciseLibrary) -> String {
        guard !entry.equipment.isEmpty else { return "No equipment" }
        let names = entry.equipment.map { id in library.file.equipment.first { $0.id == id }?.name ?? id }
        return names.joined(separator: ", ")
    }

    // MARK: - Which exercise is this?

    /// The database exercise a name stands for: a name or alias in the file, or a step name in
    /// the routine file that links to one (such as "DB Single Arm Row (Left Arm)").
    func entry(named name: String) -> ExerciseEntry? {
        guard let library else { return nil }
        if let entry = library.exercise(named: name) { return entry }
        return stepIndex()[Self.key(name)].flatMap { library.exercise(id: $0) }
    }

    /// The database exercise behind a routine's exercise: its `catalogID` when it has one, or a
    /// match by name. Nil for timers and custom exercises.
    func entry(for exercise: Exercise) -> ExerciseEntry? {
        if let id = exercise.catalogID, let entry = library?.exercise(id: id) { return entry }
        return entry(named: exercise.name)
    }

    /// True when `name` is the name or an alias of the exercise with this id, so editing the
    /// name field away from a picked exercise can drop the link.
    func name(_ name: String, belongsTo id: String) -> Bool {
        guard let entry = library?.exercise(id: id) else { return false }
        let key = Self.key(name)
        return ([entry.name] + (entry.aliases ?? [])).contains { Self.key($0) == key }
    }

    /// Step name to exercise id, from every routine in the routine file. Rebuilt when the
    /// routine file changes.
    @ObservationIgnored private var cachedStepIndex: (revision: String, map: [String: String])?

    private func stepIndex() -> [String: String] {
        guard let file = RoutineFeed.shared.file else { return [:] }
        if let cachedStepIndex, cachedStepIndex.revision == file.revision { return cachedStepIndex.map }
        var map: [String: String] = [:]
        for routine in file.routines {
            for step in routine.steps {
                if let id = step.exercise, map[Self.key(step.name)] == nil { map[Self.key(step.name)] = id }
            }
        }
        cachedStepIndex = (file.revision, map)
        return map
    }

    private static func key(_ name: String) -> String {
        name.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

/// The person's own exercises: names they typed that aren't in the database. Kept on this
/// device only, and offered in the suggestions from then on.
@MainActor
@Observable
final class CustomExercises {
    static let shared = CustomExercises()

    private static let storeKey = "customExercises_v1"

    private(set) var names: [String]

    private init() {
        names = AppDefaults.store.stringArray(forKey: Self.storeKey) ?? []
    }

    /// Remembers a typed name, unless it's blank, already here, or a database exercise.
    func add(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !names.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }),
              ExerciseDatabase.shared.entry(named: trimmed) == nil
        else { return }
        names.append(trimmed)
        names.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        save()
    }

    func remove(atOffsets offsets: IndexSet) {
        for index in offsets.sorted(by: >) where names.indices.contains(index) {
            FavoriteExercises.shared.forget(custom: names[index])
            names.remove(at: index)
        }
        save()
    }

    /// The person's exercises the Library lists: those the exercise file hasn't since added
    /// under the same name (the Library shows that entry instead).
    var libraryNames: [String] {
        names.filter { ExerciseDatabase.shared.entry(named: $0) == nil }
    }

    private func save() {
        AppDefaults.store.set(names, forKey: Self.storeKey)
    }
}

/// Exercises the person starred, from the Library, Settings > My Exercises or the workout screen:
/// database exercises by id, their own exercises by name. Kept on this device only, like My Exercises.
@MainActor
@Observable
final class FavoriteExercises {
    static let shared = FavoriteExercises()

    private static let storeKey = "favoriteExercises_v1"

    private(set) var keys: Set<String>

    private init() {
        keys = Set(AppDefaults.store.stringArray(forKey: Self.storeKey) ?? [])
    }

    static func key(for entry: ExerciseEntry) -> String { "catalog:" + entry.id }
    static func key(custom name: String) -> String {
        "custom:" + name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var isEmpty: Bool { keys.isEmpty }

    func isFavorite(_ entry: ExerciseEntry) -> Bool { keys.contains(Self.key(for: entry)) }
    func isFavorite(custom name: String) -> Bool { keys.contains(Self.key(custom: name)) }

    func toggle(_ entry: ExerciseEntry) { toggle(Self.key(for: entry)) }
    func toggle(custom name: String) { toggle(Self.key(custom: name)) }

    /// A routine's exercise counts as the Library exercise it stands for, or as one of the
    /// person's own when the database doesn't have it.
    func isFavorite(_ exercise: Exercise) -> Bool {
        if let entry = ExerciseDatabase.shared.entry(for: exercise) { return isFavorite(entry) }
        return isFavorite(custom: exercise.name)
    }

    func toggle(_ exercise: Exercise) {
        if let entry = ExerciseDatabase.shared.entry(for: exercise) {
            toggle(entry)
        } else {
            // The Library lists only the names in My Exercises, so a starred one has to be there.
            CustomExercises.shared.add(exercise.name)
            toggle(custom: exercise.name)
        }
    }

    /// Drops a removed My Exercises name, so a later exercise of the same name starts unstarred.
    func forget(custom name: String) {
        if keys.remove(Self.key(custom: name)) != nil { save() }
    }

    private func toggle(_ key: String) {
        if keys.contains(key) { keys.remove(key) } else { keys.insert(key) }
        save()
    }

    private func save() {
        AppDefaults.store.set(keys.sorted(), forKey: Self.storeKey)
    }
}
