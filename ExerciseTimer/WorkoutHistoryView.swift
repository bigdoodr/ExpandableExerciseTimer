import SwiftUI

/// Settings > Workout History: every logged workout, newest first. Swipe (or right-click on a Mac)
/// to delete one, for example a test session you don't want counted. Deleting a workout that
/// belonged to the plan marks that plan session as not done again. With iCloud sync on, the delete
/// reaches your other devices too.
struct WorkoutHistoryView: View {
    /// Called after a delete, so Settings can update its count.
    var onDelete: () -> Void = {}

    @State private var workouts: [CompletedWorkout] = WorkoutHistoryStore.shared.workouts.reversed()
    private let sync = CloudSync.shared
    private let plan = TrainingPlanStore.shared.plan

    var body: some View {
        // On the Mac a List cuts section footers to one line and leaves an empty band above the
        // first row, so use the same grouped Form as Settings there. iPhone and iPad keep the List.
#if os(macOS)
        Form { content }
            .groupedFormOnMac()
            .navigationTitle("Workout History")
            .onChange(of: sync.dataRevision) { _, _ in reload() }
#else
        List { content }
            .navigationTitle("Workout History")
            .onChange(of: sync.dataRevision) { _, _ in reload() }
#endif
    }

    private func reload() {
        workouts = WorkoutHistoryStore.shared.workouts.reversed()
    }

    @ViewBuilder
    private var content: some View {
        if workouts.isEmpty {
            Text("No workouts logged yet.").foregroundStyle(.secondary)
        } else {
            Section {
                ForEach(workouts) { workout in
                    row(workout)
                        .swipeActions(edge: .trailing) {
                            Button("Delete", systemImage: "trash", role: .destructive) { delete([workout.id]) }
                        }
                        .contextMenu {
                            Button("Delete", systemImage: "trash", role: .destructive) { delete([workout.id]) }
                        }
                }
            } footer: {
                Text(sync.isEnabled
                     ? "Deleting a workout removes it on all your devices that sync with iCloud. A deleted Plan workout counts as not done again."
                     : "Deleting a workout removes it from this device. A deleted Plan workout counts as not done again.")
            }
        }
    }

    private func row(_ workout: CompletedWorkout) -> some View {
        let sets = workout.records.filter { !$0.skipped }.count
        let minutes = max(1, Int((workout.duration / 60).rounded()))
        let isPlanSession = workout.planSession != nil && workout.planSession?.planID == plan?.id
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(workout.routineName ?? "Workout").font(.body)
                if isPlanSession {
                    Image(systemName: "calendar").font(.caption).foregroundStyle(.green)
                        .accessibilityLabel("Plan workout")
                }
            }
            Text("\(workout.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())) · \(sets) set\(sets == 1 ? "" : "s") · \(minutes) min")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func delete(_ ids: Set<UUID>) {
        WorkoutHistoryStore.shared.delete(ids: ids)
        workouts.removeAll { ids.contains($0.id) }
        onDelete()
    }
}
