import Charts
import FitnessData
import SwiftUI

extension ExerciseHistory {
    /// The logged history of the exercise called `name`: sets logged under that name, or under
    /// another name the exercise file has for the same exercise.
    @MainActor
    static func logged(for name: String) -> ExerciseHistory {
        let key = Milestones.key(name)
        let entryID = ExerciseDatabase.shared.entry(named: name)?.id
        return ExerciseHistory(workouts: WorkoutHistoryStore.shared.workouts) { logged in
            let loggedKey = Milestones.key(logged)
            guard !loggedKey.isEmpty else { return false }
            if loggedKey == key { return true }
            return entryID != nil && ExerciseDatabase.shared.entry(named: logged)?.id == entryID
        }
    }
}

/// One exercise over time: a chart of the best set in each workout, then every logged set.
/// Opened from "Last time" on the workout screen and from the exercise's Library page.
struct ExerciseHistoryView: View {
    let name: String

    @State private var history: ExerciseHistory
    @State private var metric: ExerciseMetric
    @State private var selectedDate: Date?

    init(name: String) {
        self.name = name
        let history = ExerciseHistory.logged(for: name)
        _history = State(initialValue: history)
        _metric = State(initialValue: history.availableMetrics.first ?? .bestReps)
    }

    private typealias Point = (entry: ExerciseHistoryEntry, value: Double)

    var body: some View {
        List {
#if os(macOS)
            Text(name)
                .font(.title2.bold())
                .listRowSeparator(.hidden)
                .accessibilityAddTraits(.isHeader)
#endif
            if history.entries.isEmpty {
                Text("Nothing logged for this exercise yet.").foregroundStyle(.secondary)
            } else {
                if !history.availableMetrics.isEmpty { progressSection }
                ForEach(history.entries.reversed()) { entry in
                    Section(sectionTitle(entry)) {
                        ForEach(Array(entry.sets.enumerated()), id: \.element.id) { index, set in
                            LabeledContent("Set \(index + 1)", value: set.historyText)
                        }
                    }
                }
            }
        }
#if DEBUG
        .captureID("history.list")
#endif
        .navigationTitle(name)
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
        .onChange(of: CloudSync.shared.dataRevision) { _, _ in
            history = .logged(for: name)
            if !history.availableMetrics.contains(metric) { metric = history.availableMetrics.first ?? .bestReps }
        }
    }

    private func sectionTitle(_ entry: ExerciseHistoryEntry) -> String {
        let date = entry.date.formatted(date: .abbreviated, time: .omitted)
        return entry.routineName.map { "\(date) · \($0)" } ?? date
    }

    private var progressSection: some View {
        let points = history.points(metric)
        return Section {
            if history.availableMetrics.count > 1 {
                Picker("Show", selection: $metric) {
                    ForEach(history.availableMetrics) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .listRowSeparator(.hidden)
            }
            headline(points)
                .listRowSeparator(.hidden)
            // One workout is a number, not a trend.
            if points.count > 1 { chart(points) }
        } footer: {
            Text(metric.explanation)
        }
    }

    /// The best figure so far, or the workout being touched on the chart.
    private func headline(_ points: [Point]) -> some View {
        let selected = selection(in: points)
        // The first time the best was reached, not the latest time it was matched.
        let best = points.max { $0.value < $1.value }.flatMap { top in points.first { $0.value == top.value } }
        let shown = selected ?? best
        return VStack(alignment: .leading, spacing: 2) {
            Text(selected == nil ? "Best" : "Selected workout")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(shown.map { history.format($0.value, metric) } ?? "–")
                .font(.system(.title, design: .rounded).bold())
                .monospacedDigit()
            Text(shown.map { $0.entry.date.formatted(date: .abbreviated, time: .omitted) } ?? "")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func chart(_ points: [Point]) -> some View {
        let selected = selection(in: points)
        return Chart {
            ForEach(points, id: \.entry.id) { point in
                LineMark(x: .value("Date", point.entry.date), y: .value(metric.title, point.value))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                PointMark(x: .value("Date", point.entry.date), y: .value(metric.title, point.value))
                    .symbolSize(selected?.entry.id == point.entry.id ? 140 : 60)
                    .accessibilityLabel(point.entry.date.formatted(date: .abbreviated, time: .omitted))
                    .accessibilityValue(history.format(point.value, metric))
            }
            if let selected {
                RuleMark(x: .value("Date", selected.entry.date))
                    .foregroundStyle(Color.secondary.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .foregroundStyle(Color.blue)
        .chartYScale(domain: yDomain(points))
        .chartXScale(range: .plotDimension(padding: 12))
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(metric == .longestSet ? SessionFormat.time(number) : number.formatted(.number.precision(.fractionLength(0...1))))
                    }
                }
            }
        }
        .chartXSelection(value: $selectedDate)
        .frame(height: 200)
        .padding(.vertical, 8)
#if DEBUG
        .captureID("history.chart")
#endif
    }

    /// Room above and below the line. It doesn't start at zero: the change between workouts is the
    /// point, and a few pounds on 200 would look flat.
    private func yDomain(_ points: [Point]) -> ClosedRange<Double> {
        let low = points.map(\.value).min() ?? 0
        let high = points.map(\.value).max() ?? 1
        let padding = max((high - low) * 0.25, high * 0.02, 1)
        return max(0, low - padding)...(high + padding)
    }

    private func selection(in points: [Point]) -> Point? {
        guard let selectedDate else { return nil }
        return points.min { abs($0.entry.date.timeIntervalSince(selectedDate)) < abs($1.entry.date.timeIntervalSince(selectedDate)) }
    }
}

/// A "Your History" row for an exercise's Library page. Absent until the exercise has been logged.
struct ExerciseHistoryLink: View {
    let name: String

    var body: some View {
        let history = ExerciseHistory.logged(for: name)
        if let last = history.entries.last {
            Section {
                NavigationLink {
                    ExerciseHistoryView(name: name)
                } label: {
                    LabeledContent {
                        Text("\(history.entries.count) workout\(history.entries.count == 1 ? "" : "s")")
                    } label: {
                        Label("Your History", systemImage: "chart.line.uptrend.xyaxis")
                        Text("Last: \(last.date.formatted(date: .abbreviated, time: .omitted))")
                    }
                }
            }
        }
    }
}
