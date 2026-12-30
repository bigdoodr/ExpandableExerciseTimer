import SwiftUI
import HealthKit
import WatchKit
internal import Combine

struct WatchWorkoutView: View {
    @EnvironmentObject var connectivity: WatchConnectivityManager
    @EnvironmentObject var healthKit: HealthKitWorkoutManager
    @StateObject private var engine = WatchWorkoutEngine()
    @Environment(\.scenePhase) private var scenePhase
    
    /// Tracks when we last sent health data to throttle updates
    @State private var lastHealthDataSend: Date = .distantPast
    /// Confirmation before ending workout
    @State private var showEndConfirmation = false
    /// Workout start time for elapsed-time display
    @State private var workoutStartDate: Date = .now
    /// Running total of session elapsed time (updated every timer tick)
    @State private var sessionElapsed: TimeInterval = 0
    /// Show recap screen after workout ends
    @State private var showRecap = false
    /// Captured recap data
    @State private var recapData: WorkoutRecap?
    /// Accumulated heart rate readings for average calculation
    @State private var heartRateReadings: [Double] = []
    /// When the current recap was created — used to auto-dismiss stale recaps
    @State private var recapCreatedAt: Date = .distantPast
    /// Identifies the workout currently in progress, so a `.zoneSummary` sent once the HealthKit
    /// session ends can be tagged with the workout it belongs to — the iPhone discards it if a
    /// newer workout has started by the time it arrives.
    @State private var currentWorkoutID: UUID = UUID()

    /// Touch Lock: a screen that doesn't scroll and only answers to press-and-hold, for training in
    /// gloves or wraps. Stays on from one workout to the next until it's turned off.
    @AppStorage("watchTouchLock") private var touchLocked = false

    /// Recaps older than this are dismissed when the app is (re)opened
    private static let recapStaleInterval: TimeInterval = 5 * 60

    let timer = Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if let recap = recapData, showRecap {
                watchRecapView(recap)
            } else if engine.isWorkoutRunning && !engine.exercises.isEmpty {
                activeWorkoutView
            } else {
                waitingView
            }
        }
        .alert(engine.kind.endAlertTitle, isPresented: $showEndConfirmation) {
            Button("End", role: .destructive) {
                endWorkoutWithRecap(completedNaturally: false)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(engine.kind.endAlertMessage)
        }
        // Handlers live on the outer Group so commands are processed no matter
        // which screen (waiting / active / recap) is currently showing.
        .onChange(of: connectivity.commandSequence) { _, _ in
            handleCommand(connectivity.receivedCommand)
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            if engine.isWorkoutRunning {
                engine.recalculateOnWake()
            }
            // Reopening the app long after a workout ended: drop the stale recap
            if showRecap, Date().timeIntervalSince(recapCreatedAt) > Self.recapStaleInterval {
                dismissRecap()
            }
            // Re-handle a start command that arrived while backgrounded
            if !engine.isWorkoutRunning, let cmd = connectivity.receivedCommand,
               case .start = cmd {
                handleCommand(cmd)
            }
            // Catch up on a session that began, changed or ended while the app was asleep.
            handleCommand(connectivity.parkedSync)
            if engine.isWorkoutRunning, engine.kind == .timer { WatchTimerAlerts.shared.requestPermission() }
        }
        #if DEBUG
        .task { loadScreenshotScene() }
        #endif
        // Haptic feedback when the person crosses an HR zone boundary.
        .onChange(of: healthKit.currentHRZoneIndex) { oldZone, newZone in
            guard oldZone != nil || newZone != nil, oldZone != newZone else { return }
            WKInterfaceDevice.current().play(.notification)
        }
    }
    
    // MARK: - Waiting View
    
    private var waitingView: some View {
        VStack(spacing: 12) {
            Image(systemName: "figure.run")
                .font(.largeTitle)
                .foregroundStyle(.green)
            Text("Exercise Timer")
                .font(.headline)
            
            if !connectivity.receivedExercises.isEmpty {
                Button(action: startWorkout) {
                    HStack {
                        Image(systemName: "play.fill")
                        Text(connectivity.receivedSessionKind.watchStartButtonLabel)
                    }
                    .font(.headline)
                }
                .buttonStyle(.glassProminent)
                .tint(.green)
                
                Text("\(connectivity.receivedExercises.count) \(connectivity.receivedSessionKind.watchItemsReadySuffix)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text(connectivity.receivedSessionKind == .timer ? "Waiting for the timer\non your iPhone…" : "Start a timer\non your iPhone")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .onAppear {
            // Clear any leftover recap from a previous session
            if !engine.isWorkoutRunning {
                showRecap = false
                recapData = nil
                heartRateReadings = []
                sessionElapsed = 0
            }
        }
    }
    
    // MARK: - Active Workout View
    
    private var activeWorkoutView: some View {
        Group {
            if touchLocked && !engine.isCompleted {
                lockedWorkoutView
            } else {
                scrollingWorkoutView
            }
        }
        .onReceive(timer) { _ in
            #if DEBUG
            if engine.frozenNow != nil { return }   // screenshot mode: hold still
            #endif
            engine.tickTimer()
            sessionElapsed = Date().timeIntervalSince(workoutStartDate)
            // Push health data to iPhone on every tick (throttled inside forwardHealthDataIfNeeded)
            // This ensures iPhone stays in sync even when HealthKit doesn't deliver new samples.
            healthKit.forwardHealthDataIfNeeded()
            // Accumulate heart rate readings for average calculation in recap.
            if healthKit.isWorkoutActive,
               Date().timeIntervalSince(lastHealthDataSend) >= 2.0 {
                let hr = healthKit.heartRate
                if hr > 0 {
                    heartRateReadings.append(hr)
                }
                lastHealthDataSend = Date()
            }
        }
    }

    // MARK: Touch Lock

    /// Only what you need mid-set, sized to fit without scrolling. watchOS keeps its own swipes
    /// (notifications, Control Center), which an app can't turn off.
    private var lockedWorkoutView: some View {
        // 40 mm and smaller.
        let isSmall = WKInterfaceDevice.current().screenBounds.height < 200
        return VStack(spacing: isSmall ? 2 : 4) {
            // Leading, and short of the trailing edge, to stay clear of the system clock.
            Text(engine.currentExerciseName)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 52)
            // Heart rate gives way first when there isn't room.
            ViewThatFits(in: .horizontal) {
                lockedDetails(showsHeartRate: true)
                lockedDetails(showsHeartRate: false)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)
            if engine.isPaused {
                Text("PAUSED").font(.caption.bold()).foregroundStyle(.yellow)
            } else {
                Text(phaseTitle).font(.caption.bold()).foregroundStyle(phaseTint)
            }
            if let clock = phaseClock {
                Text(clock)
                    .font(.system(size: isSmall ? 28 : 36, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
            Spacer(minLength: 0)

            switch engine.phaseStyle {
            case .manualWork: repsCompleteButton
            case .openRest: endRestButton
            case .rest:
                HoldToConfirmButton(title: "Skip \(engine.kind == .workout ? "Rest" : "Break")", tint: .orange) { skipPhase() }
            case .timedWork, .finished: EmptyView()
            }
            HoldToConfirmButton(title: "Unlock", tint: .gray, isCompact: true) {
                WKInterfaceDevice.current().play(.click)
                touchLocked = false
            }
        }
        .padding(.horizontal, 8)
        .environment(\.watchHoldButtonPadding, 8)
    }

    private func lockedDetails(showsHeartRate: Bool) -> some View {
        HStack(spacing: 6) {
            Text(engine.progressLabel)
            if let exercise = engine.currentExercise, !exercise.isTimeBased, engine.kind == .workout {
                Text(SessionFormat.reps(exercise.targetReps, max: exercise.targetRepsMax)).foregroundStyle(.purple)
            }
            if showsHeartRate, healthKit.isWorkoutActive, healthKit.heartRate > 0 {
                Label("\(Int(healthKit.heartRate))", systemImage: "heart.fill")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.red)
            }
        }
    }

    private var phaseTitle: String {
        switch engine.phaseStyle {
        case .timedWork: return engine.kind.activePhaseLabel
        case .manualWork: return engine.kind.watchManualPhaseLabel
        case .rest, .openRest: return engine.kind.restPhaseLabel
        case .finished: return ""
        }
    }

    private var phaseTint: Color {
        switch engine.phaseStyle {
        case .timedWork, .finished: return .green
        case .manualWork: return .blue
        case .rest, .openRest: return .orange
        }
    }

    /// The countdown, or the count-up of an untimed rest or a rep-based set that shows one.
    private var phaseClock: String? {
        switch engine.phaseStyle {
        case .timedWork, .rest: return engine.formatTime(engine.timeRemaining)
        case .openRest: return SessionFormat.elapsed(engine.openRestElapsed)
        case .manualWork: return engine.setTimerElapsed.map { SessionFormat.elapsed($0) }
        case .finished: return nil
        }
    }

    // Press-and-hold rather than tap: a wrist-wrap glove (or a sleeve) brushing the screen
    // produces brief touches that would otherwise advance the workout.
    private var repsCompleteButton: some View {
        HoldToConfirmButton(title: engine.kind.watchManualButtonLabel, tint: .blue) {
            WKInterfaceDevice.current().play(.success)
            connectivity.sendWorkoutCommand(.repsComplete)
        }
    }

    private var endRestButton: some View {
        HoldToConfirmButton(title: engine.kind.endOpenRestLabel, tint: .orange) {
            WKInterfaceDevice.current().play(.success)
            connectivity.sendWorkoutCommand(.endRest)
        }
    }

    /// Mirrors the iPhone's own Skip button; the iPhone remains the timer authority and sends the
    /// resulting state back to the watch.
    private func skipPhase() {
        WKInterfaceDevice.current().play(.click)
        connectivity.sendWorkoutCommand(.skipPhase)
    }

    private var scrollingWorkoutView: some View {
        ScrollView {
            VStack(spacing: 8) {
                // Session elapsed time
                Text(engine.formatTime(sessionElapsed))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                
                // Exercise count
                Text("\(engine.displayExerciseNumber) of \(engine.exercises.count)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                // Exercise info
                Text(engine.currentExerciseName)
                    .font(.headline)
                    .lineLimit(2)
                
                Text(engine.progressLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                
                // Reps and weight share one line (e.g. "8–10 reps @ 50 LB"), matching the phone.
                if engine.kind == .workout, let currentEx = engine.currentExercise {
                    HStack(spacing: 4) {
                        if !currentEx.isTimeBased {
                            // No target reps means as many reps as possible.
                            Text(currentEx.targetReps.map { repsRangeText(reps: $0, repsMax: currentEx.targetRepsMax) } ?? "AMRAP")
                                .font(.caption2)
                                .foregroundStyle(.purple)
                            Text("@")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        // A missing or zero weight is bodyweight work.
                        Text((currentEx.weight ?? 0) > 0 ? formatWeight(currentEx.weight ?? 0, unit: currentEx.weightUnit) : "Bodyweight")
                            .font(.caption2)
                            .foregroundStyle(.blue)
                    }
                }
                
                // Phase indicator + timer
                if engine.isCompleted {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.green)
                    Text("Complete!")
                        .font(.title3)
                        .bold()
                } else {
                    Text(phaseTitle)
                        .font(.title3)
                        .bold()
                        .foregroundStyle(phaseTint)
                    if let clock = phaseClock {
                        Text(clock)
                            .font(.system(size: 36, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                    if engine.phaseStyle == .manualWork { repsCompleteButton }
                    if engine.phaseStyle == .openRest { endRestButton }
                }
                
                // Timed Superset budget, same wording as the phone.
                if let budget = engine.windowTimeRemaining, !engine.isCompleted {
                    Label(engine.formatTime(budget) + " left", systemImage: "timer")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if engine.isPaused && !engine.isCompleted {
                    Text("PAUSED")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                        .bold()
                }
                
                // Up Next
                if !engine.isCompleted {
                    Text(engine.upNextText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.top, 2)
                }
                
                // HealthKit metrics
                if healthKit.isWorkoutActive || engine.healthKitEnabled {
                    Divider()
                        .padding(.vertical, 4)
                    
                    if healthKit.isWorkoutActive {
                        HStack(spacing: 12) {
                            VStack(spacing: 2) {
                                Image(systemName: "heart.fill")
                                    .foregroundStyle(.red)
                                    .font(.caption)
                                if healthKit.heartRate > 0 {
                                    Text("\(Int(healthKit.heartRate))")
                                        .font(.caption)
                                        .bold()
                                    Text("BPM")
                                        .font(.system(size: 8))
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("--")
                                        .font(.caption)
                                        .bold()
                                        .foregroundStyle(.secondary)
                                    Text("BPM")
                                        .font(.system(size: 8))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            VStack(spacing: 2) {
                                Image(systemName: "waveform.path.ecg")
                                    .foregroundStyle(healthKit.currentHRZoneIndex.map { hrZoneColor($0 + 1) } ?? .secondary)
                                    .font(.caption)
                                if let zoneIndex = healthKit.currentHRZoneIndex {
                                    Text("Z\(zoneIndex + 1)")
                                        .font(.caption)
                                        .bold()
                                        .foregroundStyle(hrZoneColor(zoneIndex + 1))
                                } else {
                                    Text("--")
                                        .font(.caption)
                                        .bold()
                                        .foregroundStyle(.secondary)
                                }
                                Text("ZONE")
                                    .font(.system(size: 8))
                                    .foregroundStyle(.secondary)
                            }
                            VStack(spacing: 2) {
                                Image(systemName: "flame.fill")
                                    .foregroundStyle(.orange)
                                    .font(.caption)
                                if healthKit.activeCalories > 0 {
                                    Text("\(Int(healthKit.activeCalories))")
                                        .font(.caption)
                                        .bold()
                                } else {
                                    Text("--")
                                        .font(.caption)
                                        .bold()
                                        .foregroundStyle(.secondary)
                                }
                                Text("CAL")
                                    .font(.system(size: 8))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else if let error = healthKit.startError {
                        VStack(spacing: 4) {
                            Text("Tracking unavailable")
                                .font(.caption2)
                                .foregroundStyle(.red)
                            Text(error)
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .lineLimit(3)
                        }
                    } else {
                        Text("Starting fitness tracking...")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                
                // Workout controls
                if !engine.isCompleted {
                    Divider()
                        .padding(.vertical, 4)
                    
                    // Pause/Skip/End share one row, each icon captioned below, to cut down on scrolling.
                    HStack(spacing: 0) {
                        Button(action: {
                            let willPause = !engine.isPaused
                            engine.isPaused = willPause
                            if healthKit.isWorkoutActive {
                                if willPause {
                                    healthKit.pauseWorkout()
                                } else {
                                    healthKit.resumeWorkout()
                                }
                            }
                            connectivity.sendWorkoutCommand(willPause ? .pause : .resume)
                        }) {
                            VStack(spacing: 2) {
                                Image(systemName: engine.isPaused ? "play.fill" : "pause.fill")
                                    .font(.title3)
                                Text(engine.isPaused ? "Resume" : "Pause")
                                    .font(.caption2)
                            }
                        }
                        .buttonStyle(.glass)
                        .tint(.orange)
                        .frame(maxWidth: .infinity)

                        Button(action: skipPhase) {
                            VStack(spacing: 2) {
                                Image(systemName: "forward.fill")
                                    .font(.title3)
                                Text("Skip")
                                    .font(.caption2)
                            }
                        }
                        .buttonStyle(.glass)
                        .tint(.blue)
                        .frame(maxWidth: .infinity)

                        // End workout — shows confirmation first
                        Button(action: { showEndConfirmation = true }) {
                            VStack(spacing: 2) {
                                Image(systemName: "stop.fill")
                                    .font(.title3)
                                Text("End")
                                    .font(.caption2)
                            }
                        }
                        .buttonStyle(.glass)
                        .tint(.red)
                        .frame(maxWidth: .infinity)
                    }

                    HStack(spacing: 0) {
                        // An untimed rest. While one is on, its End button sits under the clock.
                        if engine.phaseStyle != .openRest {
                            Button(action: {
                                WKInterfaceDevice.current().play(.click)
                                connectivity.sendWorkoutCommand(.startRest)
                            }) {
                                VStack(spacing: 2) {
                                    Image(systemName: engine.kind.recapRestIcon)
                                        .font(.title3)
                                    Text(engine.kind == .workout ? "Rest" : "Break")
                                        .font(.caption2)
                                }
                            }
                            .buttonStyle(.glass)
                            .tint(.orange)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel(engine.isResting ? engine.kind.keepRestingLabel : engine.kind.startOpenRestLabel)
                        }

                        Button(action: {
                            WKInterfaceDevice.current().play(.click)
                            touchLocked = true
                        }) {
                            VStack(spacing: 2) {
                                Image(systemName: "lock.fill")
                                    .font(.title3)
                                Text("Lock")
                                    .font(.caption2)
                            }
                        }
                        .buttonStyle(.glass)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Touch Lock")
                        .accessibilityHint("Stops the screen scrolling. Buttons need a press and hold.")
                    }
                }
                
                // Bottom padding to prevent Digital Crown overscroll from
                // triggering the End Workout button
                Spacer()
                    .frame(height: 60)
            }
            .padding()
        }
        .screenshotScroll()
    }

    // MARK: - Recap View
    
    private func watchRecapView(_ recap: WorkoutRecap) -> some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: recap.completedNaturally ? "checkmark.circle.fill" : "stop.circle.fill")
                    .font(.title2)
                    .foregroundStyle(recap.completedNaturally ? .green : .orange)
                
                Text(recap.completedNaturally ? recap.kind.recapCompletedTitle : recap.kind.recapEndedTitle)
                    .font(.headline)
                
                Divider()
                    .padding(.vertical, 4)
                
                // Duration
                HStack {
                    Image(systemName: "clock")
                        .foregroundStyle(.blue)
                    Text("Duration")
                        .font(.caption)
                    Spacer()
                    Text(engine.formatTime(recap.duration))
                        .font(.caption)
                        .bold()
                }
                
                // Exercises / Intervals
                HStack {
                    Image(systemName: recap.kind.recapItemsIcon)
                        .foregroundStyle(.green)
                    Text(recap.kind.recapItemsLabel)
                        .font(.caption)
                    Spacer()
                    Text("\(recap.exercisesCompleted)/\(recap.totalExercises)")
                        .font(.caption)
                        .bold()
                }
                
                // Sets / Cycles
                HStack {
                    Image(systemName: recap.kind.recapSetsIcon)
                        .foregroundStyle(.purple)
                    Text(recap.kind.recapSetsLabel)
                        .font(.caption)
                    Spacer()
                    Text("\(recap.setsCompleted)/\(recap.totalSets)")
                        .font(.caption)
                        .bold()
                }
                
                // Average Heart Rate (if available)
                if recap.heartRate > 0 {
                    HStack {
                        Image(systemName: "heart.fill")
                            .foregroundStyle(.red)
                        Text("Avg HR")
                            .font(.caption)
                        Spacer()
                        Text("\(Int(recap.heartRate)) BPM")
                            .font(.caption)
                            .bold()
                    }
                }
                
                // Calories (if available)
                if recap.calories > 0 {
                    HStack {
                        Image(systemName: "flame.fill")
                            .foregroundStyle(.orange)
                        Text("Calories")
                            .font(.caption)
                        Spacer()
                        Text("\(Int(recap.calories)) CAL")
                            .font(.caption)
                            .bold()
                    }
                }

                // Time in HR zone from the completed HKWorkout.
                // finishedWorkout is set asynchronously after endWorkout() completes,
                // so the view re-renders once the data arrives.
                if #available(watchOS 27.0, *) {
                    if let hrType = HKQuantityType.quantityType(forIdentifier: .heartRate),
                       let zoneGroups = healthKit.finishedWorkout?.zoneGroupsByType,
                       let zoneGroup = zoneGroups[hrType],
                       !zoneGroup.zoneDurations.isEmpty {
                        Divider()
                            .padding(.vertical, 4)
                        Text("Heart Rate Zones")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        // A 6th (lowest) zone means HealthKitWorkoutManager prepended a resting-HR
                        // boundary — show it as a distinct "Resting" tier rather than "Z1". (A
                        // person's own custom Health-app zone config could coincidentally also have
                        // 6 zones; this only affects the label, not the underlying data.)
                        let hasRestingZone = zoneGroup.zoneDurations.count == 6
                        ForEach(Array(zoneGroup.zoneDurations.enumerated()), id: \.offset) { index, zoneDuration in
                            let isRestingZone = hasRestingZone && index == 0
                            let zoneNum = hasRestingZone ? index : index + 1
                            HStack {
                                Text(isRestingZone ? "Rest" : "Z\(zoneNum)")
                                    .font(.caption2)
                                    .bold()
                                    .foregroundStyle(isRestingZone ? .gray : hrZoneColor(zoneNum))
                                    .frame(width: 26, alignment: .leading)
                                Spacer()
                                Text(engine.formatTime(zoneDuration.duration))
                                    .font(.caption2)
                            }
                        }
                    }
                }
                
                Divider()
                    .padding(.vertical, 4)
                
                Button(action: dismissRecap) {
                    Text("Done")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(.green)
            }
            .padding()
        }
        .screenshotScroll()
    }
    
    // MARK: - Computed Properties
    
    private var averageHeartRate: Double {
        guard !heartRateReadings.isEmpty else { return healthKit.heartRate }
        return heartRateReadings.reduce(0, +) / Double(heartRateReadings.count)
    }

    private func hrZoneColor(_ zone: Int) -> Color {
        switch zone {
        case 1: return .blue
        case 2: return .teal
        case 3: return .green
        case 4: return .orange
        default: return .red
        }
    }
    
    private func formatWeight(_ weight: Double, unit: WeightUnit = .lbs) -> String {
        let rounded = weight.truncatingRemainder(dividingBy: 1) == 0
            ? String(Int(weight))
            : String(format: "%.1f", weight)
        return "\(rounded) \(unit.rawValue)"
    }

    /// Formats target reps as "10 reps" or, when a range's upper bound differs, "8–10 reps".
    private func repsRangeText(reps: Int, repsMax: Int?) -> String {
        if let repsMax, repsMax != reps {
            return "\(reps)–\(repsMax) reps"
        }
        return "\(reps) reps"
    }
    
    // MARK: - Actions
    
    private func startWorkout() {
        let exercises = connectivity.receivedExercises
        let kind = connectivity.receivedSessionKind
        let hkEnabled = connectivity.receivedHealthKitEnabled
        let actType = connectivity.receivedActivityType
        let workoutID = UUID()
        currentWorkoutID = workoutID

        connectivity.sendWorkoutCommand(.start(exercises: exercises, kind: kind, healthKitEnabled: hkEnabled, activityType: actType, workoutID: workoutID))
        engine.startWorkout(exercises: exercises, kind: kind, healthKitEnabled: hkEnabled, activityType: actType, workoutID: workoutID)
        workoutStartDate = Date()
        sessionElapsed = 0
        
        if !hkEnabled { beginWithoutHealth() }
        if hkEnabled {
            Task {
                await healthKit.requestAuthorization()
                if !healthKit.isAuthorized {
                    healthKit.startError = "HealthKit permission not granted. Please enable in Settings > Privacy & Security > Health."
                    return
                }
                let config = HealthKitWorkoutManager.workoutConfiguration(for: actType)
                await healthKit.startWorkoutSession(with: config)
            }
        }
    }
    
    /// A session with no Health tracking, such as any plain timer: no workout session, and nothing
    /// from the last workout left to show up in its recap.
    private func beginWithoutHealth() {
        healthKit.discardPreparedSession()
        healthKit.clearLastWorkout()
        heartRateReadings = []
        if engine.kind == .timer, scenePhase == .active { WatchTimerAlerts.shared.requestPermission() }
    }

    private func endWorkoutWithRecap(completedNaturally: Bool) {
        recapData = makeRecap(completedNaturally: completedNaturally)
        engine.stopWorkout()
        WatchTimerAlerts.shared.cancel()
        connectivity.sendWorkoutCommand(.stop)
        Task {
            await healthKit.endWorkout()
            let zones = healthKit.zoneRecapEntries()
            if !zones.isEmpty {
                connectivity.sendWorkoutCommand(.zoneSummary(zones: zones, workoutID: currentWorkoutID))
            }
        }

        recapCreatedAt = Date()
        showRecap = true
    }

    /// Counts come from the iPhone's set log (via `SessionSync`), so supersets are counted right.
    private func makeRecap(completedNaturally: Bool) -> WorkoutRecap {
        WorkoutRecap(
            kind: engine.kind,
            duration: Date().timeIntervalSince(workoutStartDate),
            exercisesCompleted: engine.exercisesPerformed,
            totalExercises: engine.exercises.count,
            setsCompleted: engine.setsCompleted,
            totalSets: engine.totalSets,
            heartRate: averageHeartRate,
            calories: healthKit.activeCalories,
            completedNaturally: completedNaturally
        )
    }

    #if DEBUG
    /// `-screenshotMode -screenshotScene <name>`: show that scene's frozen engine state, with the
    /// same fake Health values the phone uses. Scenes that aren't sessions leave the watch alone.
    private func loadScreenshotScene() {
        guard let scene = ScreenshotScene.requested, let frozen = ScreenshotScenes.session(for: scene) else { return }
        healthKit.heartRate = 142
        healthKit.activeCalories = 186
        healthKit.currentHRZoneIndex = 2
        healthKit.isWorkoutActive = true
        workoutStartDate = frozen.engine.state.startedAt
        touchLocked = ProcessInfo.processInfo.arguments.contains("-screenshotTouchLock")
        sessionElapsed = frozen.now.timeIntervalSince(workoutStartDate)
        if frozen.engine.state.isFinished {
            let recap = frozen.engine.recap(now: frozen.now)
            recapData = WorkoutRecap(kind: frozen.kind, duration: recap.duration,
                                     exercisesCompleted: recap.exercisesPerformed, totalExercises: recap.exerciseCount,
                                     setsCompleted: recap.setsCompleted, totalSets: recap.totalSets,
                                     heartRate: healthKit.heartRate, calories: healthKit.activeCalories,
                                     completedNaturally: recap.completedNaturally)
            recapCreatedAt = Date()
            // The idle screen clears a recap whenever no workout is "running"; keep it on screen.
            engine.isWorkoutRunning = true
            showRecap = true
        } else {
            engine.loadFrozen(frozen)
        }
    }
    #endif

    private func dismissRecap() {
        showRecap = false
        recapData = nil
        engine.isWorkoutRunning = false
        heartRateReadings = []
        sessionElapsed = 0
    }
    
    // MARK: - Command Handling
    
    private func handleCommand(_ command: WorkoutCommand?) {
        guard let command else { return }
        
        switch command {
        case .start(let exerciseList, let kind, let hkEnabled, let actType, let workoutID):
            // A new workout always dismisses any leftover recap
            showRecap = false
            recapData = nil
            heartRateReadings = []
            currentWorkoutID = workoutID
            engine.startWorkout(exercises: exerciseList, kind: kind, healthKitEnabled: hkEnabled, activityType: actType, workoutID: workoutID)
            workoutStartDate = Date()
            sessionElapsed = 0
            
            if !hkEnabled { beginWithoutHealth() }
            if hkEnabled {
                Task {
                    await healthKit.requestAuthorization()
                    if !healthKit.isAuthorized {
                        healthKit.startError = "HealthKit permission not granted. Please enable in Settings > Privacy & Security > Health."
                        return
                    }
                    let config = HealthKitWorkoutManager.workoutConfiguration(for: actType)
                    await healthKit.startWorkoutSession(with: config)
                }
            }
            
        case .sync(let sync):
            // Already ended here (e.g. End was pressed on the watch): the iPhone's final state is old news.
            if showRecap && sync.workoutID == currentWorkoutID { break }
            let previous = engine.isWorkoutRunning ? engine.workoutID : nil
            if engine.apply(sync) {
                // The iPhone finished (or ended) the workout. Show the recap right away so the
                // `.stop` that follows is recognised as already handled.
                recapData = makeRecap(completedNaturally: !sync.state.endedEarly)
                recapCreatedAt = Date()
                showRecap = true
                Task {
                    await healthKit.endWorkout()
                    let zones = healthKit.zoneRecapEntries()
                    if !zones.isEmpty {
                        connectivity.sendWorkoutCommand(.zoneSummary(zones: zones, workoutID: currentWorkoutID))
                    }
                }
            } else if engine.isWorkoutRunning, engine.workoutID == sync.workoutID, previous != sync.workoutID {
                // Adopted a live session whose .start we missed (watch app opened late).
                showRecap = false
                recapData = nil
                heartRateReadings = []
                if engine.kind == .timer { beginWithoutHealth() }
                currentWorkoutID = sync.workoutID
                workoutStartDate = sync.state.startedAt
            }

        case .pause:
            engine.isPaused = true
            if healthKit.isWorkoutActive { healthKit.pauseWorkout() }
            
        case .resume:
            engine.isPaused = false
            if healthKit.isWorkoutActive { healthKit.resumeWorkout() }
            
        case .stop:
            guard !showRecap else { break }
            recapData = makeRecap(completedNaturally: false)
            engine.stopWorkout()
            Task {
                await healthKit.endWorkout()
                let zones = healthKit.zoneRecapEntries()
                if !zones.isEmpty {
                    connectivity.sendWorkoutCommand(.zoneSummary(zones: zones, workoutID: currentWorkoutID))
                }
            }
            recapCreatedAt = Date()
            showRecap = true

        case .wake(let kind):
            // iPhone is initiating a new workout — clear any leftover recap
            if showRecap, !engine.isWorkoutRunning {
                dismissRecap()
            }
            if kind == .timer {
                // Not a workout, so no workout session: having one is what turns on the Fitness Focus.
                healthKit.discardPreparedSession()
            } else if connectivity.receivedHealthKitEnabled {
                // Only prepare the session here so watchOS surfaces the app on wrist raise.
                // Don't request HealthKit authorization yet — .wake fires before the app is
                // actually foregrounded, so the system can't present the permission sheet and
                // silently leaves it unanswered. Authorization is requested in startWorkout()/
                // .start instead, once the person is actively looking at the watch.
                let actType = connectivity.receivedActivityType
                let config = HealthKitWorkoutManager.workoutConfiguration(for: actType)
                Task {
                    await healthKit.prepareWorkoutSession(with: config)
                }
            }

        case .healthData, .repsComplete, .skipPhase, .startRest, .endRest, .zoneSummary, .undo:
            break
        }
    }
}

// MARK: - Screenshot scroll (DEBUG)

extension View {
    /// Screenshot mode: start scrolled to `-screenshotScroll`; does nothing in Release.
    @ViewBuilder
    func screenshotScroll() -> some View {
        #if DEBUG
        modifier(ScreenshotScrollModifier())
        #else
        self
        #endif
    }
}

#if DEBUG
private struct ScreenshotScrollModifier: ViewModifier {
    @State private var position = ScrollPosition()

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .task {
                guard let y = ScreenshotScene.requestedScrollOffset else { return }
                try? await Task.sleep(for: .milliseconds(800))   // after the scene has loaded and laid out
                position.scrollTo(y: y)
            }
    }
}
#endif

// MARK: - Hold To Confirm

private extension EnvironmentValues {
    /// Shorter hold buttons on the Touch Lock screen, which has to fit a 40 mm watch.
    @Entry var watchHoldButtonPadding: CGFloat = 12
}

/// A button that only fires after being pressed and held, with a fill showing progress. Guards
/// against accidental activation (e.g. a wrist-wrap glove brushing the screen) — releasing early
/// cancels and resets the fill.
private struct HoldToConfirmButton: View {
    let title: String
    let tint: Color
    var holdDuration: TimeInterval = 1.0
    /// Small and only as wide as its text, to sit below a main button without competing with it.
    var isCompact = false
    @Environment(\.watchHoldButtonPadding) private var verticalPadding
    let action: () -> Void

    @State private var isHolding = false

    var body: some View {
        Text(isHolding ? "Keep holding…" : "Hold: \(title)")
            .font(isCompact ? .caption2 : .caption)
            .fontWeight(isCompact ? .regular : .bold)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, isCompact ? 14 : 6)
            .frame(maxWidth: isCompact ? nil : .infinity)
            .padding(.vertical, isCompact ? 5 : verticalPadding)
            .background(alignment: .leading) {
                // Fill grows left-to-right while held and snaps back on release.
                GeometryReader { proxy in
                    Rectangle()
                        .fill(tint)
                        .frame(width: isHolding ? proxy.size.width : 0)
                }
            }
            .background(tint.opacity(0.25))
            .clipShape(Capsule())
            .contentShape(Capsule())
            .onLongPressGesture(minimumDuration: holdDuration, maximumDistance: 20) {
                isHolding = false
                action()
            } onPressingChanged: { pressing in
                if pressing {
                    withAnimation(.linear(duration: holdDuration)) { isHolding = true }
                } else {
                    withAnimation(.easeOut(duration: 0.15)) { isHolding = false }
                }
            }
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

// MARK: - Recap Data

struct WorkoutRecap {
    var kind: SessionKind = .workout
    let duration: TimeInterval
    let exercisesCompleted: Int
    let totalExercises: Int
    let setsCompleted: Int
    let totalSets: Int
    let heartRate: Double
    let calories: Double
    let completedNaturally: Bool
}
