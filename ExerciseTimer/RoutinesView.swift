import SwiftUI
import UniformTypeIdentifiers
import FitnessData

/// The Routines tab: preloaded routines, a section for each series added from Browse Routines,
/// plus saved workouts and saved timers in their own sections. Loading a routine routes it (via `onLoad`) to the builder tab matching its kind.
struct RoutinesView: View {
    @Binding var savedRoutines: [Routine]
    let onLoad: (RoutineLoadRequest) -> Void

    @State private var editingRoutine: Routine?
    @State private var exportingRoutine: Routine?
    @State private var showingImporter = false
    @State private var importError: String?
    @State private var feed = RoutineFeed.shared
#if DEBUG
    /// Screenshot mode: the `browse` scene opens Browse Routines straight away.
    @State private var showingBrowse = ScreenshotMode.opensBrowse
#else
    @State private var showingBrowse = false
#endif
    /// Added series whose full routine list is showing; long ones start shortened.
    @State private var expandedSeries: Set<String> = []

    /// Series names in the order their routines first appear in `PreloadedRoutines.all`.
    private var seriesNames: [String] {
        var seen = Set<String>()
        var order: [String] = []
        for routine in PreloadedRoutines.all {
            if let series = routine.seriesName, !seen.contains(series) {
                seen.insert(series)
                order.append(series)
            }
        }
        return order
    }
    private func preloadedRoutines(inSeries series: String) -> [PreloadedRoutine] {
        PreloadedRoutines.all.filter { $0.seriesName == series }
    }
    private var standaloneRoutines: [PreloadedRoutine] {
        PreloadedRoutines.all.filter { $0.seriesName == nil }
    }
    private var myWorkouts: [Routine] {
        savedRoutines.filter { $0.kind == .workout && $0.seriesSection == nil }
    }
    private var myTimers: [Routine] {
        savedRoutines.filter { $0.kind == .timer && $0.seriesSection == nil }
    }
    /// Series with at least one routine added from Browse Routines, in the order first added.
    private var addedSeries: [String] {
        var seen = Set<String>()
        return savedRoutines.compactMap(\.seriesSection).filter { seen.insert($0).inserted }
    }

    var body: some View {
        List {
            // Routines added on the website (fitness/v1/routines.json). Browse them and tap Add
            // to copy one into its series' section below (or My Workouts / My Timers if it has none).
            Section {
                NavigationLink {
                    BrowseRoutinesView(savedRoutines: $savedRoutines, onLoad: loadPreloaded)
                } label: {
                    BrowseRoutinesRow(notYetAdded: feed.notYetAddedCount(in: savedRoutines))
                }
            }

            if !seriesNames.isEmpty {
                Section("Routine Series") {
                    ForEach(seriesNames, id: \.self) { series in
                        let routines = preloadedRoutines(inSeries: series)
                        NavigationLink {
                            PreloadedSeriesView(seriesName: series, routines: routines, onLoad: loadPreloaded)
                        } label: {
                            FolderRow(name: series, subtitle: routines.first?.source, count: routines.count, color: .blue)
                        }
                    }
                }
            }

            if !standaloneRoutines.isEmpty {
                Section("Other Routines") {
                    ForEach(standaloneRoutines) { routine in
                        NavigationLink {
                            PreloadedRoutineDetailView(routine: routine, onLoad: loadPreloaded)
                        } label: {
                            PreloadedRoutineRow(routine: routine)
                        }
                    }
                }
            }

            ForEach(addedSeries, id: \.self) { series in
                addedSeriesSection(series)
            }

            savedRoutinesSection(title: "My Workouts", routines: myWorkouts)
            savedRoutinesSection(title: "My Timers", routines: myTimers)
        }
#if DEBUG
        .captureID("routines.list")
#endif
        .navigationDestination(isPresented: $showingBrowse) {
            BrowseRoutinesView(savedRoutines: $savedRoutines, onLoad: loadPreloaded)
        }
        .navigationTitle("Routines")
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                EditButton()
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Import", systemImage: "square.and.arrow.down") { showingImporter = true }
            }
        }
#else
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Import", systemImage: "square.and.arrow.down") { showingImporter = true }
            }
        }
        // See RoutineEditorView for why macOS List-in-sheet contexts need an explicit size;
        // this view is a tab root so it isn't strictly required here, but kept for consistency.
#endif
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
            importRoutine(result)
        }
        .alert("Import Failed", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
        .routineEditingAndExporting(editing: $editingRoutine, exporting: $exportingRoutine, onSave: saveEdited)
    }

    private func saveEdited(_ updated: Routine) {
        if let index = savedRoutines.firstIndex(where: { $0.id == updated.id }) {
            savedRoutines[index] = updated
        }
    }

    /// Distinct category names among `routines`, in first-appearance order. Empty when nobody
    /// has categorized anything in this group — callers use that to fall back to a flat list.
    private func categoryNames(in routines: [Routine]) -> [String] {
        var seen = Set<String>()
        var order: [String] = []
        for routine in routines {
            if let category = routine.categoryName, !seen.contains(category) {
                seen.insert(category)
                order.append(category)
            }
        }
        return order
    }

    /// One added series, with its routines listed directly. A long series shows its first few.
    @ViewBuilder
    private func addedSeriesSection(_ series: String) -> some View {
        let routines = savedRoutines.filter { $0.seriesSection == series }
        let isLong = routines.count > 6
        let isExpanded = expandedSeries.contains(series)
        let shown = isLong && !isExpanded ? Array(routines.prefix(5)) : routines
        Section(series) {
            ForEach(shown) { routine in
                SavedRoutineRow(routine: routine, onLoad: onLoad, onEdit: { editingRoutine = routine }, onExport: { exportingRoutine = routine })
            }
            .onDelete { indexSet in deleteRoutines(at: indexSet, from: shown) }
            if isLong {
                Button(isExpanded ? "Show Fewer" : "Show All \(routines.count) Routines") {
                    withAnimation {
                        if isExpanded { expandedSeries.remove(series) } else { expandedSeries.insert(series) }
                    }
                }
                .accessibilityLabel(isExpanded ? "Show fewer routines in \(series)" : "Show all \(routines.count) routines in \(series)")
            }
        }
    }

    @ViewBuilder
    private func savedRoutinesSection(title: String, routines: [Routine]) -> some View {
        Section(title) {
            if routines.isEmpty {
                Text("No saved \(title.lowercased()) yet.")
                    .foregroundStyle(.secondary)
            } else {
                let categories = categoryNames(in: routines)
                if categories.isEmpty {
                    // Nobody has categorized anything in this group yet — flat list, as before.
                    ForEach(routines) { routine in
                        SavedRoutineRow(routine: routine, onLoad: onLoad, onEdit: { editingRoutine = routine }, onExport: { exportingRoutine = routine })
                    }
                    .onDelete { indexSet in deleteRoutines(at: indexSet, from: routines) }
                } else {
                    ForEach(categories, id: \.self) { category in
                        let inCategory = routines.filter { $0.categoryName == category }
                        NavigationLink {
                            SavedRoutineFolderView(title: category, routines: inCategory, onLoad: onLoad, onSave: saveEdited, onDelete: deleteRoutines)
                        } label: {
                            FolderRow(name: category, subtitle: nil, count: inCategory.count, color: .indigo)
                        }
                    }
                    let uncategorized = routines.filter { $0.categoryName == nil }
                    if !uncategorized.isEmpty {
                        NavigationLink {
                            SavedRoutineFolderView(title: "Uncategorized", routines: uncategorized, onLoad: onLoad, onSave: saveEdited, onDelete: deleteRoutines)
                        } label: {
                            FolderRow(name: "Uncategorized", subtitle: nil, count: uncategorized.count, color: .gray)
                        }
                    }
                }
            }
        }
    }

    private func deleteRoutines(at indexSet: IndexSet, from routines: [Routine]) {
        let toRemove = indexSet.map { routines[$0].id }
        RoutineFeed.shared.noteDeleted(savedRoutines.filter { toRemove.contains($0.id) })
        savedRoutines.removeAll { toRemove.contains($0.id) }
    }

    private func loadPreloaded(_ preloaded: PreloadedRoutine) {
        let routine = Routine(name: preloaded.name, exercises: preloaded.exercises, kind: .workout)
        onLoad(RoutineLoadRequest(routine: routine, isSavedRoutine: false, autoStart: false))
    }

    /// Accepts either a routine exported from this app, or a legacy plain `[Exercise]` array
    /// (the old per-builder export format), which becomes a new workout named after the file.
    private func importRoutine(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }

        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let data = try Data(contentsOf: url)
            if let routine = try? JSONDecoder().decode(Routine.self, from: data) {
                var imported = routine
                imported.id = UUID()
                savedRoutines.append(imported)
            } else {
                let exercises = try JSONDecoder().decode([Exercise].self, from: data)
                let name = url.deletingPathExtension().lastPathComponent
                savedRoutines.append(Routine(name: name.isEmpty ? "Imported Routine" : name, exercises: exercises, kind: .workout))
            }
        } catch {
            importError = error.localizedDescription
        }
    }
}

/// Renaming and editing the exercises/intervals of an existing saved routine — reuses
/// `ExerciseListEditor` so this gets the same reorder/superset/duplicate affordances as the main
/// builder. `routine.id` is preserved on save: Siri/`ExerciseTimerAppIntents` and
/// `pendingRoutineStart` resolve saved routines by id, so a rename or exercise edit must not change it.
struct RoutineEditorView: View {
    let routine: Routine
    let onSave: (Routine) -> Void

    @State private var name: String
    @State private var category: String
    @State private var exercises: [Exercise]
    @Environment(\.dismiss) private var dismiss

    init(routine: Routine, onSave: @escaping (Routine) -> Void) {
        self.routine = routine
        self.onSave = onSave
        _name = State(initialValue: routine.name)
        _category = State(initialValue: routine.category ?? "")
        _exercises = State(initialValue: routine.exercises)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func save() {
        exercises.normalizeSupersets()
        let trimmedCategory = category.trimmingCharacters(in: .whitespaces)
        // Start from the original so the feed id and series survive the edit.
        var updated = routine
        updated.name = name.trimmingCharacters(in: .whitespaces)
        updated.exercises = exercises
        updated.category = trimmedCategory.isEmpty ? nil : trimmedCategory
        onSave(updated)
        dismiss()
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Routine Name", text: $name)
                    TextField("Category (optional)", text: $category)
                } footer: {
                    if let series = routine.series {
                        Text("Leave the category blank to keep this routine in the \(series) section.")
                    }
                }
                ExerciseListEditor(exercises: $exercises, kind: routine.kind)
            }
            .keyboardDoneButton()
#if os(iOS)
            .listStyle(.insetGrouped)
#else
            .listStyle(.inset)
#endif
            .navigationTitle("Edit Routine")
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                // Pinned so this prominent action stays reachable even in a vertically-presented
                // toolbar (e.g. iPhone Duo's outer display) — see "Preparing your app for iPhone Duo".
                // topBarPinnedTrailing needs iOS 27; older iOS falls back to the plain trailing spot.
                if #available(iOS 27.0, *) {
                    ToolbarItem(placement: .topBarPinnedTrailing) {
                        Button("Save", action: save).disabled(!canSave)
                    }
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Save", action: save).disabled(!canSave)
                    }
                }
            }
#else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(!canSave)
                }
            }
            // See RoutineManagerSheet (now RoutinesView) for why macOS sheets need an explicit size.
            .frame(minWidth: 420, idealWidth: 480, minHeight: 480, idealHeight: 560)
#endif
        }
    }
}

/// A folder-style row used for both preloaded series (e.g. "Perfect PPL Split") and a saved
/// routine's category — tapping it drills into the routines it contains.
private struct FolderRow: View {
    let name: String
    let subtitle: String?
    let count: Int
    var color: Color = .indigo

    var body: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 8)
                .fill(color)
                .frame(width: 44, height: 44)
                .overlay {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.white)
                        .font(.title3)
                }

            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(.body)
                    .fontWeight(.medium)
                HStack(spacing: 6) {
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                        Text("·")
                    }
                    Text("\(count) routine\(count == 1 ? "" : "s")")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// The routines within one preloaded series (e.g. the 6 Perfect PPL Split routines).
private struct PreloadedSeriesView: View {
    let seriesName: String
    let routines: [PreloadedRoutine]
    let onLoad: (PreloadedRoutine) -> Void

    var body: some View {
        List {
            ForEach(routines) { routine in
                NavigationLink {
                    PreloadedRoutineDetailView(routine: routine, onLoad: onLoad)
                } label: {
                    PreloadedRoutineRow(routine: routine)
                }
            }
        }
        .navigationTitle(seriesName)
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
    }
}

/// One saved routine's row — Load button, tap to edit, swipe/context menu for Edit and Export.
/// Shared by the flat list (no categories in use) and `SavedRoutineFolderView` (a category's contents).
private struct SavedRoutineRow: View {
    let routine: Routine
    let onLoad: (RoutineLoadRequest) -> Void
    let onEdit: () -> Void
    let onExport: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(routine.name)
                    .font(.headline)
                Text("\(routine.exercises.count) \(routine.kind.itemName.lowercased())\(routine.exercises.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Load") { onLoad(RoutineLoadRequest(routine: routine, isSavedRoutine: true, autoStart: false)) }
                .buttonStyle(.bordered)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button(action: onEdit) {
                Label("Edit", systemImage: "pencil")
            }
            .tint(.blue)
            Button(action: onExport) {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .tint(.green)
        }
        .contextMenu {
            Button(action: onEdit) {
                Label("Edit", systemImage: "pencil")
            }
            Button(action: onExport) {
                Label("Export", systemImage: "square.and.arrow.up")
            }
        }
    }
}

/// The routines within one saved-routine category (or the "Uncategorized" bucket).
private struct SavedRoutineFolderView: View {
    let title: String
    let routines: [Routine]
    let onLoad: (RoutineLoadRequest) -> Void
    let onSave: (Routine) -> Void
    let onDelete: (IndexSet, [Routine]) -> Void

    // Owned here rather than by `RoutinesView`: this view is pushed on top of it, and a sheet or
    // file exporter attached to a covered ancestor doesn't present until you navigate back (macOS).
    @State private var editingRoutine: Routine?
    @State private var exportingRoutine: Routine?

    var body: some View {
        List {
            ForEach(routines) { routine in
                SavedRoutineRow(routine: routine, onLoad: onLoad, onEdit: { editingRoutine = routine }, onExport: { exportingRoutine = routine })
            }
            .onDelete { indexSet in onDelete(indexSet, routines) }
        }
        .navigationTitle(title)
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
        .routineEditingAndExporting(editing: $editingRoutine, exporting: $exportingRoutine, onSave: onSave)
    }
}

/// Presents the routine editor sheet and JSON file exporter driven by two optional routines.
/// Shared by every screen with Edit/Export actions so each presents from the view actually on screen.
private struct RoutineEditingAndExporting: ViewModifier {
    @Binding var editing: Routine?
    @Binding var exporting: Routine?
    let onSave: (Routine) -> Void
    @State private var exportError: String?

    func body(content: Content) -> some View {
        content
            .sheet(item: $editing) { routine in
                RoutineEditorView(routine: routine, onSave: onSave)
            }
            // The document is built from `exporting`, which stays fixed while the picker is open.
            .fileExporter(
                isPresented: Binding(get: { exporting != nil }, set: { if !$0 { exporting = nil } }),
                document: RoutineDocument(routine: exporting ?? Routine(name: "", exercises: [])),
                contentType: .json,
                defaultFilename: exporting.map { $0.name.isEmpty ? "routine" : $0.name } ?? "routine"
            ) { result in
                if case .failure(let error) = result {
                    exportError = error.localizedDescription
                }
            }
            .alert("Export Failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(exportError ?? "")
            }
    }
}

private extension View {
    func routineEditingAndExporting(editing: Binding<Routine?>, exporting: Binding<Routine?>, onSave: @escaping (Routine) -> Void) -> some View {
        modifier(RoutineEditingAndExporting(editing: editing, exporting: exporting, onSave: onSave))
    }
}

/// The Routines tab's entry point to Browse, with a count of routines not added yet.
private struct BrowseRoutinesRow: View {
    let notYetAdded: Int

    var body: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 8)
                .fill(.blue.gradient)
                .frame(width: 44, height: 44)
                .overlay {
                    Image(systemName: "square.grid.2x2.fill")
                        .foregroundStyle(.white)
                        .font(.title3)
                }
            VStack(alignment: .leading, spacing: 3) {
                Text("Browse Routines")
                    .font(.body)
                    .fontWeight(.medium)
                Text(notYetAdded == 0 ? "Routines from the website"
                     : "\(notYetAdded) routine\(notYetAdded == 1 ? "" : "s") you haven't added")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Lists the routines Casey adds to the website's routine file, grouped by series. Tap one to
/// see its exercises and load it; tap Add to copy it into a section named for its series
/// (My Workouts or My Timers when it has none), or Add Entire Series to copy every routine in the series at once.
/// Routines already built into the app aren't listed here.
private struct BrowseRoutinesView: View {
    @Binding var savedRoutines: [Routine]
    let onLoad: (PreloadedRoutine) -> Void
    @State private var feed = RoutineFeed.shared

    private struct SeriesGroup: Identifiable {
        /// The series name, or nil for routines in no series.
        let series: String?
        let routines: [FeedRoutine]
        var id: String { series ?? "" }
    }

    /// Series in the file's order, then the routines that aren't in one.
    private var groups: [SeriesGroup] {
        var order: [String] = []
        var bySeries: [String: [FeedRoutine]] = [:]
        var standalone: [FeedRoutine] = []
        for entry in feed.browsable {
            if let series = entry.series {
                if bySeries[series] == nil { order.append(series) }
                bySeries[series, default: []].append(entry)
            } else {
                standalone.append(entry)
            }
        }
        var out = order.map { SeriesGroup(series: $0, routines: bySeries[$0] ?? []) }
        if !standalone.isEmpty { out.append(SeriesGroup(series: nil, routines: standalone)) }
        return out
    }

    private func isAdded(_ entry: FeedRoutine) -> Bool {
        savedRoutines.contains { $0.feedID == entry.id }
    }

    var body: some View {
        let groups = groups
        List {
            if feed.browsable.isEmpty {
                Text("Routines added on the website show up here. Pull down to check for new ones.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(groups) { group in
                Section {
                    if group.series != nil, group.routines.count > 1 {
                        seriesAddRow(group)
                    }
                    ForEach(group.routines) { entry in
                        routineRow(entry)
                    }
                } header: {
                    Text(group.series ?? (groups.count > 1 ? "Other Routines" : "Routines"))
                }
            }
        }
#if DEBUG
        .captureID("browse.list")
#endif
        .navigationTitle("Browse Routines")
        .refreshable {
            await feed.refresh(force: true)
        }
    }

    @ViewBuilder
    private func seriesAddRow(_ group: SeriesGroup) -> some View {
        let remaining = group.routines.filter { !isAdded($0) }
        if remaining.isEmpty {
            Label("Whole series added", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
        } else {
            Button {
                for entry in remaining {
                    feed.add(entry, to: &savedRoutines)
                }
            } label: {
                Label(remaining.count == group.routines.count
                      ? "Add Entire Series (\(group.routines.count) routines)"
                      : "Add the Other \(remaining.count) in This Series",
                      systemImage: "plus.rectangle.on.folder")
            }
            .accessibilityLabel("Add every routine in \(group.series ?? "this series")")
        }
    }

    @ViewBuilder
    private func routineRow(_ entry: FeedRoutine) -> some View {
        if let preview = PreloadedRoutine(feed: entry) {
            HStack {
                NavigationLink {
                    PreloadedRoutineDetailView(routine: preview, onLoad: onLoad)
                } label: {
                    PreloadedRoutineRow(routine: preview)
                }
                if isAdded(entry) {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Added")
                } else {
                    Button("Add") {
                        feed.add(entry, to: &savedRoutines)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Add \(entry.name)")
                }
            }
        }
    }
}

private struct PreloadedRoutineRow: View {
    let routine: PreloadedRoutine

    var body: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 8)
                .fill(routine.accentColor)
                .frame(width: 44, height: 44)
                .overlay {
                    Image(systemName: routine.systemImage)
                        .foregroundStyle(.white)
                        .font(.title3)
                }

            VStack(alignment: .leading, spacing: 3) {
                Text(routine.name)
                    .font(.body)
                    .fontWeight(.medium)
                HStack(spacing: 6) {
                    Text(routine.source)
                    Text("·")
                    Text(routine.summaryLine)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct PreloadedRoutineDetailView: View {
    let routine: PreloadedRoutine
    let onLoad: (PreloadedRoutine) -> Void

    private var isVideoSource: Bool {
        routine.sourceURL.contains("youtu")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(routine.source)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    Text(routine.name)
                        .font(.title2)
                        .fontWeight(.bold)
                    if !routine.routineDescription.isEmpty {
                        Text(routine.routineDescription)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if !routine.sourceURL.isEmpty, let url = URL(string: routine.sourceURL) {
                        Link(destination: url) {
                            Label(routine.sourceLinkLabel, systemImage: isVideoSource ? "play.rectangle.fill" : "doc.text.fill")
                                .font(.caption)
                                .foregroundStyle(routine.accentColor)
                        }
                        .padding(.top, 2)
                    }
                }
                .padding()
                .background(.gray.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 8) {
                    Text("Exercises")
                        .font(.title3)
                        .fontWeight(.semibold)

                    ForEach(Array(routine.exercises.enumerated()), id: \.offset) { index, exercise in
                        let displaySets = routine.exercises.roundCount(for: routine.exercises.supersetGroupRange(containing: index))
                        LibraryEntryLink(exercise: exercise) {
                            PreloadedExerciseRow(index: index, exercise: exercise, displaySets: displaySets, accentColor: routine.accentColor,
                                                 inLibrary: ExerciseDatabase.shared.entry(for: exercise) != nil)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    onLoad(routine)
                } label: {
                    HStack {
                        Image(systemName: "arrow.down.circle.fill")
                        Text("Load Routine")
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(routine.accentColor)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
            .padding()
        }
        .navigationTitle(routine.name)
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
    }
}

private struct PreloadedExerciseRow: View {
    let index: Int
    let exercise: Exercise
    /// Sets to display: a lone exercise's own `sets`, or its superset chain's round count.
    let displaySets: Int
    let accentColor: Color
    /// True when the row opens the exercise's Library entry, so it shows a chevron.
    var inLibrary = false

    private var repsLabel: String {
        guard !exercise.isTimeBased else {
            return "\(Int(exercise.exerciseDuration))s"
        }
        guard let reps = exercise.targetReps else { return "failure" }
        if let repsMax = exercise.targetRepsMax, repsMax != reps {
            return "\(reps)–\(repsMax)"
        }
        return "\(reps)"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if exercise.isSupersetContinuation {
                Image(systemName: "arrow.turn.down.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 22, alignment: .trailing)
            } else {
                Text("\(index + 1)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 22, alignment: .trailing)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(exercise.name)
                    .font(.subheadline)
                    .fontWeight(exercise.isSupersetContinuation ? .regular : .medium)
                if let notes = exercise.notes, !notes.isEmpty {
                    Text(notes)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Text("\(displaySets) × \(repsLabel)")
                .font(.subheadline)
                .fontWeight(.medium)
                .foregroundStyle(accentColor)

            if inLibrary {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 3)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(exercise.isSupersetContinuation ? accentColor.opacity(0.08) : Color.gray.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.leading, exercise.isSupersetContinuation ? 16 : 0)
    }
}

struct RoutineDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    static var writableContentTypes: [UTType] { [.json] }

    var routine: Routine

    init(routine: Routine) {
        self.routine = routine
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        routine = try JSONDecoder().decode(Routine.self, from: data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let data = try JSONEncoder().encode(routine)
        let wrapper = FileWrapper(regularFileWithContents: data)
        wrapper.preferredFilename = "\(routine.name.isEmpty ? "routine" : routine.name).json"
        return wrapper
    }
}
