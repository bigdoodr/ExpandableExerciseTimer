import FitnessData
import SwiftUI

/// "How to Do It" on the workout screen: one tap opens the exercise's form cues under the video,
/// with the countdown still running. It stays open or closed from one exercise, and one workout,
/// to the next. Exercises without cues, and timers, don't show it.
struct HowToCard: View {
    let exercise: Exercise

    @AppStorage("sessionShowsHowTo", store: AppDefaults.store) private var isExpanded = false

    var body: some View {
        if let cues = ExerciseDatabase.shared.entry(for: exercise)?.cues, !cues.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "list.number")
                        Text("How to Do It")
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.caption.bold())
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.blue)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("session.howTo")
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

                if isExpanded {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(cues.enumerated()), id: \.offset) { index, cue in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text("\(index + 1)")
                                    .font(.subheadline.monospacedDigit().bold())
                                    .foregroundStyle(.secondary)
                                Text(cue)
                                    .font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.bottom, 12)
                }
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}
