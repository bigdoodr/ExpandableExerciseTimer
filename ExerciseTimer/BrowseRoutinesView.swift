import FitnessData
import SwiftUI

/// The Routines tab's entry point to Browse, with a count of routines not added yet.
struct BrowseRoutinesRow: View {
    let notYetAdded: Int

    var body: some View {
        RoutineIconRow(
            title: "Browse Routines",
            subtitle: notYetAdded == 0 ? "Routines from the website"
                : "\(notYetAdded) routine\(notYetAdded == 1 ? "" : "s") you haven't added",
            systemImage: "square.grid.2x2.fill",
            color: .blue
        )
    }
}

/// An icon tile with a title and a caption: the row used for programs, folders and routines.
struct RoutineIconRow: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let color: Color

    var body: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 8)
                .fill(color)
                .frame(width: 44, height: 44)
                .overlay {
                    Image(systemName: systemImage)
                        .foregroundStyle(.white)
                        .font(.title3)
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body)
                    .fontWeight(.medium)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// The routines Casey adds to the website's routine file, one row per program (a series, or a
/// routine in none), with a search field and a filter for each of the file's groups. A program
/// opens to its routines; a single routine opens to its exercises and can be added from its row.
/// Routines already built into the app aren't listed here.
struct BrowseRoutinesView: View {
    @Binding var savedRoutines: [Routine]
    let onLoad: (PreloadedRoutine) -> Void
    @State private var feed = RoutineFeed.shared
    @State private var searchText = ""
    /// The filter chosen, or nil for All.
    @State private var group: String?

    var body: some View {
        let programs = feed.programs
        let shown = programs.filter { (group == nil || $0.group == group) && $0.matches(searchText) }
        let added = Set(savedRoutines.compactMap(\.feedID))
        List {
            if programs.isEmpty {
                Text("Routines added on the website show up here. Pull down to check for new ones.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                filterChips(feed.groups(of: programs))
                if shown.isEmpty {
                    if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                        ContentUnavailableView("No Routines Here", systemImage: "line.3.horizontal.decrease.circle",
                                               description: Text("Try another filter."))
                    } else {
                        ContentUnavailableView.search(text: searchText)
                    }
                }
                Section {
                    ForEach(shown) { program in
                        row(program, added: added)
                    }
                }
            }
        }
#if DEBUG
        .captureID("browse.list")
#endif
        .navigationTitle("Browse Routines")
        .searchable(text: $searchText, prompt: "Search programs and routines")
        .refreshable {
            await feed.refresh(force: true)
        }
    }

    @ViewBuilder
    private func filterChips(_ groups: [String]) -> some View {
        if groups.count > 1 {
            Section {
                FilterChipRow {
                    FilterChip(title: "All", isSelected: group == nil) { group = nil }
                    ForEach(groups, id: \.self) { name in
                        FilterChip(title: name, isSelected: group == name) { group = name }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ program: RoutineProgram, added: Set<String>) -> some View {
        if program.series == nil, let entry = program.routines.first, let preview = PreloadedRoutine(feed: entry) {
            FeedRoutineRow(preview: preview, title: entry.name, isAdded: added.contains(entry.id), onLoad: onLoad) {
                feed.add(entry, to: &savedRoutines)
            }
        } else {
            NavigationLink {
                BrowseProgramView(program: program, savedRoutines: $savedRoutines, onLoad: onLoad)
            } label: {
                HStack {
                    RoutineIconRow(
                        title: program.title,
                        subtitle: [program.source, "\(program.routines.count) routine\(program.routines.count == 1 ? "" : "s")"]
                            .compactMap { $0 }.joined(separator: " · "),
                        systemImage: program.routines[0].icon ?? "dumbbell.fill",
                        color: PreloadedRoutine.color(named: program.routines[0].accent ?? "blue")
                    )
                    if program.routines.allSatisfy({ added.contains($0.id) }) {
                        Spacer()
                        AddedMark()
                    }
                }
            }
        }
    }
}

/// One program's routines, with a button that adds them all. Names leave out the part every
/// routine in the program shares.
private struct BrowseProgramView: View {
    let program: RoutineProgram
    @Binding var savedRoutines: [Routine]
    let onLoad: (PreloadedRoutine) -> Void

    var body: some View {
        let added = Set(savedRoutines.compactMap(\.feedID))
        let remaining = program.routines.filter { !added.contains($0.id) }
        let names = program.shortNames
        List {
            Section {
                if remaining.isEmpty {
                    Label("Program added", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        for entry in remaining {
                            RoutineFeed.shared.add(entry, to: &savedRoutines)
                        }
                    } label: {
                        Label(remaining.count == program.routines.count
                              ? "Add Program"
                              : "Add the Other \(remaining.count)",
                              systemImage: "plus.circle.fill")
                    }
                    .accessibilityLabel("Add every routine in \(program.title)")
                }
            } footer: {
                Text("Added programs are in the Routines tab, under My Programs.")
            }
            Section(program.source.map { "Routines · \($0)" } ?? "Routines") {
                ForEach(program.routines) { entry in
                    if let preview = PreloadedRoutine(feed: entry) {
                        FeedRoutineRow(preview: preview, title: names[entry.id] ?? entry.name, showsSource: false,
                                       isAdded: added.contains(entry.id), onLoad: onLoad) {
                            RoutineFeed.shared.add(entry, to: &savedRoutines)
                        }
                    }
                }
            }
        }
        .navigationTitle(program.title)
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
    }
}

/// One website routine: opens its exercises, with an Add button or a checkmark at the end.
private struct FeedRoutineRow: View {
    let preview: PreloadedRoutine
    let title: String
    var showsSource = true
    let isAdded: Bool
    let onLoad: (PreloadedRoutine) -> Void
    let onAdd: () -> Void

    var body: some View {
        HStack {
            NavigationLink {
                PreloadedRoutineDetailView(routine: preview, onLoad: onLoad)
            } label: {
                PreloadedRoutineRow(routine: preview, title: title, showsSource: showsSource)
            }
            if isAdded {
                AddedMark()
            } else {
                Button("Add", action: onAdd)
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Add \(preview.name)")
            }
        }
    }
}

private struct AddedMark: View {
    var body: some View {
        Image(systemName: "checkmark")
            .foregroundStyle(.secondary)
            .accessibilityLabel("Added")
    }
}
