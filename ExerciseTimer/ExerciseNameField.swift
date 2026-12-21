import FitnessData
import SwiftUI

/// The Exercise Name field, with suggestions as you type: matches from the shared exercise file
/// and from the person's own exercises. Picking one fills the name and links the exercise to the
/// database. A name that matches nothing is remembered as the person's own exercise when they
/// finish typing.
///
/// Timers aren't exercises, so for `.timer` it's a plain text field.
struct ExerciseNameField: View {
    let kind: SessionKind
    @Binding var name: String
    @Binding var catalogID: String?
    var placeholder: String = "Name"
    /// Draws the rounded border used in the builder; off inside a Form.
    var bordered: Bool = true

    @FocusState private var isFocused: Bool

    private var database: ExerciseDatabase { .shared }
    private var customs: CustomExercises { .shared }

    private var offersSuggestions: Bool { kind == .workout }

    private var suggestions: [ExerciseSuggestion] {
        guard offersSuggestions, isFocused else { return [] }
        let list = database.suggestions(for: name, customs: customs.names)
        // Nothing left to suggest once the name is exactly one of them.
        let typed = name.trimmingCharacters(in: .whitespaces)
        if list.contains(where: { $0.name.caseInsensitiveCompare(typed) == .orderedSame }) { return [] }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            field
            if !suggestions.isEmpty {
                suggestionList(suggestions)
            }
        }
    }

    @ViewBuilder
    private var field: some View {
        if bordered {
            textField.textFieldStyle(.roundedBorder)
        } else {
            textField
        }
    }

    private var textField: some View {
        TextField(placeholder, text: $name)
            .focused($isFocused)
            .autocorrectionDisabled(offersSuggestions)
#if os(iOS)
            .textInputAutocapitalization(.words)
            .submitLabel(.done)
#endif
            .onSubmit { commit() }
            .onChange(of: name) { _, newName in
                // Editing away from a picked exercise drops the link; the name is matched again on commit.
                if let id = catalogID, !database.name(newName, belongsTo: id) {
                    catalogID = nil
                }
            }
            .onChange(of: isFocused) { _, focused in
                if !focused { commit() }
            }
    }

    private func suggestionList(_ items: [ExerciseSuggestion]) -> some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                Button {
                    pick(item)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.isCustom ? "person.crop.circle" : "dumbbell")
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name)
                                .foregroundStyle(.primary)
                            if let detail = item.detail {
                                Text(detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityHint("Uses this exercise")
                if item.id != items.last?.id {
                    Divider().padding(.leading, 40)
                }
            }
        }
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
    }

    private func pick(_ item: ExerciseSuggestion) {
        name = item.name
        catalogID = item.catalogID
        isFocused = false
    }

    /// Called when typing ends: links a typed database name, or remembers a new one.
    private func commit() {
        guard offersSuggestions else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, catalogID == nil else { return }
        if let entry = database.entry(named: trimmed) {
            // Only a typed name or alias gets the id; a routine's step name keeps matching by name.
            if database.name(trimmed, belongsTo: entry.id) { catalogID = entry.id }
        } else {
            customs.add(trimmed)
        }
    }
}

/// Settings > My Exercises: the names the person typed that aren't in the exercise file. Each can
/// be starred here or in the Library, where they're listed under My Exercises.
struct CustomExercisesView: View {
    private var customs: CustomExercises { .shared }
    private var favorites: FavoriteExercises { .shared }

    var body: some View {
        List {
            if customs.names.isEmpty {
                Text("Exercises you type that aren't in the app's exercise list show up here, in the suggestions when you type a name, and at the top of the Library.")
                    .foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(customs.names, id: \.self) { name in
                        let starred = favorites.isFavorite(custom: name)
                        HStack {
                            Text(name)
                            Spacer()
                            Button {
                                favorites.toggle(custom: name)
                            } label: {
                                Image(systemName: starred ? "star.fill" : "star")
                                    .foregroundStyle(starred ? Color.yellow : Color.secondary)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(starred ? "Remove \(name) from Favorites" : "Add \(name) to Favorites")
                            .help(starred ? "Remove from Favorites" : "Add to Favorites")
                        }
                    }
                    .onDelete { customs.remove(atOffsets: $0) }
                } footer: {
                    Text("Stored only on this device. Star one to keep it in the Library's Favorites. Removing one here doesn't change your saved routines.")
                }
            }
        }
        .navigationTitle("My Exercises")
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !customs.names.isEmpty { EditButton() }
        }
#endif
    }
}
