import FitnessData
import SwiftUI

/// Broad groups of movement patterns for the Library's category picker. The list stays
/// sectioned by pattern; a category narrows it to the patterns it covers.
enum LibraryCategory: String, CaseIterable, Identifiable {
    case all, push, pull, legs, core, conditioning, mobility

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .push: "Push"
        case .pull: "Pull"
        case .legs: "Legs"
        case .core: "Core"
        case .conditioning: "Conditioning"
        case .mobility: "Stretch & Mobility"
        }
    }

    /// The pattern ids in this category; nil for All.
    var patterns: Set<String>? {
        switch self {
        case .all: nil
        case .push: ["push-horizontal", "push-vertical", "fly", "shoulder-raise", "elbow-extension"]
        case .pull: ["pull-horizontal", "pull-vertical", "shoulder-rotation", "curl", "grip"]
        case .legs: ["squat", "lunge", "hinge", "bridge", "leg-curl", "hip-abduction", "calf"]
        case .core: ["core-flexion", "core-stability", "core-rotation", "core-lateral", "back-extension"]
        case .conditioning: ["jump", "cardio", "carry"]
        case .mobility: ["stretch", "mobility", "breathing"]
        }
    }
}

/// The Library tab: every exercise in the shared exercise file, grouped by movement, with its
/// demo video, muscles, equipment and form cues. Hosted in a `NavigationStack` by `RootTabView`.
struct LibraryView: View {
    /// Adds an exercise to the Exercises tab's builder.
    var onAdd: (ExerciseEntry) -> Void = { _ in }

    /// The id the equipment filter uses for exercises that need nothing.
    static let noEquipmentID = "_none"

    @State private var searchText = ""
    @State private var category: LibraryCategory = .all
    /// Equipment ids to show; empty shows everything. `noEquipmentID` stands for bodyweight.
    @State private var equipmentFilter: Set<String> = []
    @AppStorage("libraryVideosOnly", store: AppDefaults.store) private var videosOnly = false
    @AppStorage("libraryShowCues", store: AppDefaults.store) private var showCues = false

    private var database: ExerciseDatabase { .shared }

    private struct PatternGroup: Identifiable {
        let id: String
        let title: String
        let entries: [ExerciseEntry]
    }

    private var filtersActive: Bool { videosOnly || !equipmentFilter.isEmpty }

    private func passesFilters(_ entry: ExerciseEntry) -> Bool {
        if videosOnly && entry.video == nil { return false }
        if let patterns = category.patterns, !patterns.contains(entry.pattern ?? "") { return false }
        if !equipmentFilter.isEmpty {
            let needsNothing = entry.equipment.isEmpty
            let uses = Set(entry.equipment + (entry.alternatives ?? []).flatMap { $0 })
            if !(needsNothing && equipmentFilter.contains(Self.noEquipmentID)) && uses.isDisjoint(with: equipmentFilter) {
                return false
            }
        }
        return true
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
        entries = entries.filter(passesFilters)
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
        let groups = groups
        List {
            if database.library == nil {
                ContentUnavailableView("Library Unavailable", systemImage: "books.vertical",
                                       description: Text("The exercise list couldn't be loaded. Check your connection and try again."))
            } else {
                Section {
                    categoryPicker
                } footer: {
                    if filtersActive {
                        Text(filterSummary)
                    }
                }
                if groups.isEmpty {
                    if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                        ContentUnavailableView("No Matching Exercises", systemImage: "line.3.horizontal.decrease.circle",
                                               description: Text("Try another category or clear the filters."))
                    } else {
                        ContentUnavailableView.search(text: searchText)
                    }
                }
            }
            ForEach(groups) { group in
                Section(group.title) {
                    ForEach(group.entries) { entry in
                        NavigationLink {
                            ExerciseDetailView(entry: entry, onAdd: onAdd)
                        } label: {
                            LibraryRow(entry: entry, equipment: equipmentNames(entry), showCues: showCues)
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
                filterMenu
            }
        }
    }

    /// A row of category buttons above the list.
    private var categoryPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LibraryCategory.allCases) { option in
                    let selected = option == category
                    Button {
                        category = option
                    } label: {
                        Text(option.title)
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(selected ? Color.accentColor : Color.gray.opacity(0.15)))
                            .foregroundStyle(selected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
    }

    private var filterMenu: some View {
        Menu {
            Toggle(isOn: $showCues) {
                Label("Show Cues", systemImage: "text.bubble")
            }
            Toggle(isOn: $videosOnly) {
                Label("With Video Only", systemImage: "play.rectangle")
            }
            Section("Equipment") {
                Toggle("No Equipment", isOn: equipmentBinding(Self.noEquipmentID))
                ForEach(database.library?.file.equipment ?? []) { item in
                    Toggle(item.name, isOn: equipmentBinding(item.id))
                }
            }
            if filtersActive {
                Button("Clear Filters", systemImage: "xmark.circle") {
                    videosOnly = false
                    equipmentFilter = []
                }
            }
        } label: {
            Label("Filter", systemImage: filtersActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
#if os(iOS)
        // Keep the menu open while toggling several filters (not available on macOS).
        .menuActionDismissBehavior(.disabled)
#endif
        .help("Filter by equipment and show cues")
    }

    private func equipmentBinding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { equipmentFilter.contains(id) },
            set: { on in
                if on { equipmentFilter.insert(id) } else { equipmentFilter.remove(id) }
            }
        )
    }

    private var filterSummary: String {
        var parts: [String] = []
        if !equipmentFilter.isEmpty {
            let names = equipmentFilter.sorted().map { id in
                id == Self.noEquipmentID ? "No equipment"
                    : database.library?.file.equipment.first { $0.id == id }?.name ?? id
            }
            parts.append("Equipment: " + names.joined(separator: ", "))
        }
        if videosOnly { parts.append("With video only") }
        return parts.joined(separator: " · ")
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
    var showCues = false

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                Text(equipment)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if showCues {
                    if let cues = entry.cues, !cues.isEmpty {
                        CueList(cues: cues, font: .caption)
                            .padding(.top, 4)
                    } else {
                        Text("No cues yet")
                            .font(.caption)
                            .italic()
                            .foregroundStyle(.tertiary)
                            .padding(.top, 2)
                    }
                }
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

/// An exercise's form cues, numbered.
struct CueList: View {
    let cues: [String]
    var font: Font = .body

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(cues.enumerated()), id: \.offset) { index, cue in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1)")
                        .font(font.monospacedDigit().bold())
                        .foregroundStyle(.secondary)
                    Text(cue)
                        .font(font)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// One exercise: its video, what it works, what it needs, and how to do it.
struct ExerciseDetailView: View {
    let entry: ExerciseEntry
    /// Adds the exercise to the Exercises tab's builder. Nil hides the Add button, as when the
    /// detail is opened from a routine or plan.
    var onAdd: ((ExerciseEntry) -> Void)? = nil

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
#if os(macOS)
            // The Mac's window toolbar holds the tabs, so the navigation title doesn't show.
            // Put the exercise's name at the top of the page instead.
            Text(entry.name)
                .font(.title2.bold())
                .listRowSeparator(.hidden)
                .accessibilityAddTraits(.isHeader)
#endif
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
            } else {
                Section("How to Do It") {
                    Text("No form cues for this exercise yet.")
                        .foregroundStyle(.secondary)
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
            if let onAdd {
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

/// Wraps a routine or plan's exercise row in a link to its Library entry, when the exercise is
/// in the exercise database. Timers and custom exercises show the row as it is.
struct LibraryEntryLink<RowLabel: View>: View {
    let exercise: Exercise
    @ViewBuilder let label: () -> RowLabel

    var body: some View {
        if let entry = ExerciseDatabase.shared.entry(for: exercise) {
            NavigationLink {
                ExerciseDetailView(entry: entry)
            } label: {
                label()
            }
            .accessibilityHint("Shows how to do \(entry.name)")
        } else {
            label()
        }
    }
}
