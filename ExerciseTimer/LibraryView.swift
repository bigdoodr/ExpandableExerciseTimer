import FitnessData
import SwiftUI

/// The Library tab: every exercise in the shared exercise file, grouped by movement, with its
/// demo video, muscles, equipment and form cues. Hosted in a `NavigationStack` by `RootTabView`.
struct LibraryView: View {
    /// Adds an exercise to the Exercises tab's builder.
    var onAdd: (ExerciseEntry) -> Void = { _ in }

    @State private var searchText = ""
    @State private var videosOnly = false

    private var database: ExerciseDatabase { .shared }

    private struct PatternGroup: Identifiable {
        let id: String
        let title: String
        let entries: [ExerciseEntry]
    }

    private var groups: [PatternGroup] {
        guard let library = database.library else { return [] }
        var entries: [ExerciseEntry]
        let query = searchText.trimmingCharacters(in: .whitespaces)
        if query.isEmpty {
            entries = library.exercises(for: .exerciseTimer)
        } else {
            entries = library.search(query, app: .exerciseTimer, limit: .max).map(\.exercise)
        }
        if videosOnly { entries = entries.filter { $0.video != nil } }
        if !query.isEmpty {
            return entries.isEmpty ? [] : [PatternGroup(id: "results", title: "Results", entries: entries)]
        }
        let byPattern = Dictionary(grouping: entries) { $0.pattern ?? "" }
        // The file's pattern order, then anything without one.
        var out: [PatternGroup] = library.file.patterns.compactMap { pattern in
            guard let list = byPattern[pattern.id], !list.isEmpty else { return nil }
            return PatternGroup(id: pattern.id, title: pattern.name, entries: list)
        }
        let known = Set(library.file.patterns.map(\.id))
        let other = entries.filter { !known.contains($0.pattern ?? "") }
        if !other.isEmpty { out.append(PatternGroup(id: "other", title: "Other", entries: other)) }
        return out
    }

    var body: some View {
        List {
            if database.library == nil {
                ContentUnavailableView("Library Unavailable", systemImage: "books.vertical",
                                       description: Text("The exercise list couldn't be loaded. Check your connection and try again."))
            } else if groups.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
            ForEach(groups) { group in
                Section(group.title) {
                    ForEach(group.entries) { entry in
                        NavigationLink {
                            ExerciseDetailView(entry: entry, onAdd: onAdd)
                        } label: {
                            LibraryRow(entry: entry, equipment: equipmentNames(entry))
                        }
                    }
                }
            }
        }
        .navigationTitle("Library")
        .searchable(text: $searchText, prompt: "Search exercises")
        .refreshable { await database.refresh(force: true) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $videosOnly) {
                    Label("With Video Only", systemImage: videosOnly ? "play.rectangle.fill" : "play.rectangle")
                }
                .help("Show only exercises with a video")
            }
        }
    }

    private func equipmentNames(_ entry: ExerciseEntry) -> String {
        guard let library = database.library, !entry.equipment.isEmpty else { return "No equipment" }
        return entry.equipment.map { id in library.file.equipment.first { $0.id == id }?.name ?? id }
            .joined(separator: ", ")
    }
}

private struct LibraryRow: View {
    let entry: ExerciseEntry
    let equipment: String

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                Text(equipment)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if entry.video != nil {
                Image(systemName: "play.rectangle.fill")
                    .foregroundStyle(.tint)
                    .accessibilityLabel("Has video")
            }
        }
    }
}

/// One exercise: its video, what it works, what it needs, and how to do it.
struct ExerciseDetailView: View {
    let entry: ExerciseEntry
    var onAdd: (ExerciseEntry) -> Void = { _ in }

    @State private var added = false

    private var database: ExerciseDatabase { .shared }
    private var videos: ExerciseVideos { .shared }

    private func names(_ ids: [String], in list: [(id: String, name: String)]) -> String {
        ids.map { id in list.first { $0.id == id }?.name ?? id }.joined(separator: ", ")
    }

    private var muscles: [(id: String, name: String)] {
        database.library?.file.muscles.map { (id: $0.id, name: $0.name) } ?? []
    }

    private var equipment: [(id: String, name: String)] {
        database.library?.file.equipment.map { (id: $0.id, name: $0.name) } ?? []
    }

    var body: some View {
        List {
            videoSection
            Section {
                if !entry.primary.isEmpty {
                    LabeledContent("Works", value: names(entry.primary, in: muscles))
                }
                if !entry.secondary.isEmpty {
                    LabeledContent("Also works", value: names(entry.secondary, in: muscles))
                }
                LabeledContent("Equipment", value: entry.equipment.isEmpty ? "None" : names(entry.equipment, in: equipment))
                if let alternatives = entry.alternatives, !alternatives.isEmpty {
                    LabeledContent("Or use", value: alternatives.map { names($0, in: equipment) }.joined(separator: "; "))
                }
                if let level = entry.level {
                    LabeledContent("Level", value: level.capitalized)
                }
                if let aliases = entry.aliases, !aliases.isEmpty {
                    LabeledContent("Also called", value: aliases.joined(separator: ", "))
                }
            }
            if let cues = entry.cues, !cues.isEmpty {
                Section("How to Do It") {
                    ForEach(Array(cues.enumerated()), id: \.offset) { index, cue in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1)")
                                .font(.subheadline.monospacedDigit().bold())
                                .foregroundStyle(.secondary)
                            Text(cue)
                        }
                    }
                }
            }
            if let credit = entry.credit {
                Section {
                    if let link = credit.url.flatMap(URL.init(string:)) {
                        Link(credit.label ?? "Source: \(credit.name)", destination: link)
                    } else {
                        Text("Source: \(credit.name)")
                    }
                }
            }
            Section {
                Button {
                    onAdd(entry)
                    added = true
                } label: {
                    Label(added ? "Added to Exercises" : "Add to Exercises",
                          systemImage: added ? "checkmark.circle.fill" : "plus.circle.fill")
                }
                .disabled(added)
            }
        }
        .navigationTitle(entry.name)
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
    }

    @ViewBuilder
    private var videoSection: some View {
        if let url = videos.playableURL(for: entry) {
            Section {
                LoopingVideoView(url: url)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .listRowInsets(EdgeInsets())
            }
        } else if entry.video != nil, videos.mode == .off {
            Section {
                Text("Videos are off. Turn them on in Settings > Videos.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
