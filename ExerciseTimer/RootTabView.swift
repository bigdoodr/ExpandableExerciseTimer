import SwiftUI
import FitnessData
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif
#if canImport(HealthKit)
import HealthKit
#endif

enum AppTab: Hashable {
    case exercises
    case timers
    case plan
    case routines
    case library
}

/// Carries a routine (or preloaded routine) into a builder tab. `isSavedRoutine` controls whether
/// the builder tracks it as a live saved routine (so mid-session weight/reps edits write back to
/// it) — preloaded routines are never editable, so they're loaded as a one-off copy instead.
struct RoutineLoadRequest: Equatable {
    let routine: Routine
    let isSavedRoutine: Bool
    let autoStart: Bool
    /// Set when the routine is a session of the active 4-week plan, so the finished workout is
    /// credited to it.
    var planSession: PlanSessionRef? = nil
}

/// Root of the app: a tab per session kind (Exercises, Timers), plus Plan, Routines and Library.
/// Settings opens as a sheet from the gear on the Exercises and Timers tabs.
/// Owns the state that's shared across tabs — saved routines, onboarding, and routing a routine
/// (from the Routines tab, or a Siri/Shortcuts request) into the correct builder tab.
struct RootTabView: View {
    @State private var selectedTab: AppTab = .exercises
    @State private var savedRoutines: [Routine] = []
    @State private var workoutLoadRequest: RoutineLoadRequest?
    @State private var timerLoadRequest: RoutineLoadRequest?
    /// An exercise the Library adds to the Exercises builder.
    @State private var workoutAppendRequest: Exercise?
    @State private var showSettings = false
    /// Set when Settings asks for the onboarding guide; it opens once the Settings sheet closes.
    @State private var onboardingAfterSettings = false

    @State private var showOnboarding = false
    @State private var onboardingMode: OnboardingView.Mode = .full
    @State private var onboardingLastSeen: AppRelease = .baseline

#if canImport(WatchConnectivity)
    @StateObject private var connectivity = WatchConnectivityManager.shared
#endif
#if os(iOS) && canImport(HealthKit)
    /// Drives the missing-age warning badge on the Settings gear — see `fetchMaxHeartRate()`.
    @ObservedObject private var healthKitManagerForBadge = HealthKitWorkoutManager.shared
#endif
    @Environment(\.scenePhase) private var scenePhase
    /// Tapped notifications (Plan-day reminders) ask for a tab here.
    private let notificationRouter = NotificationRouter.shared

#if DEBUG
    /// Screenshot mode: start on the tab the requested scene lives on.
    init() {
        self._selectedTab = State(initialValue: ScreenshotMode.initialTab)
    }
#endif

    private let savedRoutinesKey = "savedRoutines"
    private let pendingRoutineKey = "pendingRoutineStart"
    private let hasSeenOnboardingKey = "hasSeenOnboarding"
    private let lastSeenAppVersionKey = "lastSeenAppVersion"
    private let lastSeenAppBuildKey = "lastSeenAppBuild"

    /// True when HealthKit is available but age couldn't be read from it — always false on
    /// platforms/configurations without HealthKit (e.g. macOS), where there's nothing to warn about.
    private var ageMissingBadgeVisible: Bool {
#if os(iOS) && canImport(HealthKit)
        HKHealthStore.isHealthDataAvailable() && healthKitManagerForBadge.age == nil
#else
        false
#endif
    }

    private var currentRelease: AppRelease {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = Int(info?["CFBundleVersion"] as? String ?? "") ?? 0
        return AppRelease(versionString: version, build: build)
    }

    /// The last release whose guide was dismissed. Installs from before build tracking only stored
    /// a version string, so those are treated as build 1 of that version.
    private var lastSeenRelease: AppRelease {
        let defaults = AppDefaults.store
        guard let version = defaults.string(forKey: lastSeenAppVersionKey) else { return .baseline }
        let build = defaults.object(forKey: lastSeenAppBuildKey) as? Int ?? 1
        return AppRelease(versionString: version, build: build)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab(SessionKind.workout.tabTitle, systemImage: SessionKind.workout.tabIcon, value: .exercises) {
                NavigationStack {
                    SessionBuilderView(kind: .workout, savedRoutines: $savedRoutines, loadRequest: $workoutLoadRequest,
                                       appendRequest: $workoutAppendRequest)
                        .toolbar { settingsToolbarItem }
                }
            }
            Tab(SessionKind.timer.tabTitle, systemImage: SessionKind.timer.tabIcon, value: .timers) {
                NavigationStack {
                    SessionBuilderView(kind: .timer, savedRoutines: $savedRoutines, loadRequest: $timerLoadRequest)
                        .toolbar { settingsToolbarItem }
                }
            }
            Tab("Plan", systemImage: "calendar", value: .plan) {
                NavigationStack {
                    TrainingPlanView(savedRoutines: savedRoutines, onStart: loadRoutine)
                }
            }
            Tab("Routines", systemImage: "folder", value: .routines) {
                NavigationStack {
                    RoutinesView(savedRoutines: $savedRoutines, onLoad: loadRoutine)
                }
            }
            Tab("Library", systemImage: "books.vertical", value: .library) {
                NavigationStack {
                    LibraryView(onAdd: addFromLibrary, onAddCustom: addCustomFromLibrary)
                }
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            if onboardingAfterSettings {
                onboardingAfterSettings = false
                onboardingMode = .full
                showOnboarding = true
            }
        }) {
            SettingsView(onShowOnboarding: {
                onboardingAfterSettings = true
                showSettings = false
            })
        }
        .onAppear {
            loadSavedRoutines()
            checkPendingRoutine()
            showRequestedTab()
            presentOnboardingIfNeeded()
#if DEBUG && os(macOS)
            ScreenshotMode.sizeMacWindow()
#endif
#if os(iOS) && canImport(HealthKit)
#if DEBUG
            // Screenshot mode uses faked Health values; don't let a real read replace them.
            if !ScreenshotMode.isActive { HealthKitWorkoutManager.shared.fetchMaxHeartRate() }
#else
            HealthKitWorkoutManager.shared.fetchMaxHeartRate()
#endif
#endif
        }
        .task {
#if DEBUG
            // Screenshot mode shows fixed data; don't reach the network.
            if ScreenshotMode.isActive { return }
#endif
            // iCloud sync (when turned on) and Plan-day reminders follow history and plan changes from here on.
            CloudSync.shared.start()
            await RoutineFeed.shared.refresh()
            await ExerciseDatabase.shared.refresh()
        }
        .onChange(of: RoutineFeed.shared.file?.revision) { _, _ in
            moveSeriesFolders()
        }
        .onChange(of: savedRoutines) { _, _ in
            persistRoutines()
        }
        .onChange(of: notificationRouter.requestedTab) { _, _ in
            showRequestedTab()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                checkPendingRoutine()
                // Pick up workouts logged on another device, and keep reminders in step with the plan.
                Task { await CloudSync.shared.syncNow() }
                PlanReminders.reschedule()
#if os(iOS) && canImport(HealthKit)
#if DEBUG
                // No Health permission prompt over a screenshot.
                if !ScreenshotMode.isActive { Task { await HealthKitWorkoutManager.shared.requestAuthorization() } }
#else
                Task { await HealthKitWorkoutManager.shared.requestAuthorization() }
#endif
#endif
            }
        }
#if canImport(WatchConnectivity)
        .onChange(of: connectivity.commandSequence) { _, _ in
            if case .start(_, let kind, _, _, _) = connectivity.receivedCommand {
                selectedTab = kind == .workout ? .exercises : .timers
            }
        }
#endif
        .sheet(isPresented: $showOnboarding, onDismiss: {
            markOnboardingSeen()
        }) {
            OnboardingView(mode: onboardingMode, lastSeen: onboardingLastSeen)
        }
    }

    /// The gear that opens Settings, with a dot when Health couldn't provide an age for heart
    /// rate zones (the badge the Settings tab used to carry).
    private var settingsToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .overlay(alignment: .topTrailing) {
                        if ageMissingBadgeVisible {
                            Circle().fill(.red).frame(width: 8, height: 8).offset(x: 3, y: -3)
                        }
                    }
            }
            .accessibilityLabel(ageMissingBadgeVisible ? "Settings, needs attention" : "Settings")
        }
    }

    /// Adds a Library exercise to the Exercises builder and shows it there.
    private func addFromLibrary(_ entry: ExerciseEntry) {
        var exercise = Exercise()
        exercise.name = entry.name
        exercise.catalogID = entry.id
        // Rep-based by default, the way most strength moves are logged; time-based for holds.
        exercise.isTimeBased = ["core-stability", "stretch", "mobility", "breathing", "carry", "cardio"].contains(entry.pattern ?? "")
        exercise.sets = 3
        if !exercise.isTimeBased { exercise.targetReps = 10 }
        workoutAppendRequest = exercise
    }

    /// Adds one of the person's own exercises from the Library: rep-based, 3 × 10, like a typed one.
    private func addCustomFromLibrary(_ name: String) {
        var exercise = Exercise()
        exercise.name = name
        exercise.isTimeBased = false
        exercise.sets = 3
        exercise.targetReps = 10
        workoutAppendRequest = exercise
    }

    /// Routes a routine (from the Routines tab or a Siri/Shortcuts request) into the builder tab
    /// matching its kind, switching tabs to show it.
    private func loadRoutine(_ request: RoutineLoadRequest) {
        selectedTab = request.routine.kind == .workout ? .exercises : .timers
        switch request.routine.kind {
        case .workout: workoutLoadRequest = request
        case .timer: timerLoadRequest = request
        }
    }

    /// Switches to the tab a tapped notification asked for (a Plan reminder opens Plan).
    private func showRequestedTab() {
        guard let tab = notificationRouter.requestedTab else { return }
        notificationRouter.requestedTab = nil
        showSettings = false
        selectedTab = tab
    }

    /// Shows the full guide on first launch, or a condensed "What's New" pass after an app update.
    private func presentOnboardingIfNeeded() {
#if DEBUG
        // Screenshot mode skips onboarding and What's New.
        if ScreenshotMode.isActive { return }
#endif
        let defaults = AppDefaults.store
        guard defaults.bool(forKey: hasSeenOnboardingKey) else {
            onboardingMode = .full
            showOnboarding = true
            return
        }
        // Only show What's New when something user-facing landed since the last release seen;
        // otherwise just record the new build so a silent update isn't revisited.
        let lastSeen = lastSeenRelease
        guard currentRelease != lastSeen else { return }
        if OnboardingView.hasWhatsNew(since: lastSeen) {
            onboardingLastSeen = lastSeen
            onboardingMode = .whatsNew
            showOnboarding = true
        } else {
            markOnboardingSeen()
        }
    }

    private func markOnboardingSeen() {
        let defaults = AppDefaults.store
        defaults.set(true, forKey: hasSeenOnboardingKey)
        let release = currentRelease
        defaults.set(release.version.map(String.init).joined(separator: "."), forKey: lastSeenAppVersionKey)
        defaults.set(release.build, forKey: lastSeenAppBuildKey)
    }

    private func loadSavedRoutines() {
        if let data = AppDefaults.store.data(forKey: savedRoutinesKey),
           let decoded = try? JSONDecoder().decode([Routine].self, from: data) {
            savedRoutines = decoded
        }
        moveSeriesFolders()
    }

    /// Series routines added by earlier versions sit in a folder; give them their series section.
    private func moveSeriesFolders() {
        let moved = RoutineFeed.movingSeriesFolders(in: savedRoutines, feed: RoutineFeed.shared.routines)
        if moved != savedRoutines { savedRoutines = moved }
    }

    private func persistRoutines() {
        if let data = try? JSONEncoder().encode(savedRoutines) {
            AppDefaults.store.set(data, forKey: savedRoutinesKey)
        }
    }

    /// Resolves a "saved:<uuid>" or "preloaded:<uuid>" identifier set by StartRoutineIntent
    /// (from Siri/Shortcuts) against the matching store. Preloaded routines are always workouts;
    /// saved routines carry their own `kind`.
    private func pendingRoutineRequest(for idStr: String) -> RoutineLoadRequest? {
        if idStr.hasPrefix("saved:") {
            let uuidStr = String(idStr.dropFirst("saved:".count))
            guard let uuid = UUID(uuidString: uuidStr),
                  let routine = savedRoutines.first(where: { $0.id == uuid }) else { return nil }
            return RoutineLoadRequest(routine: routine, isSavedRoutine: true, autoStart: true)
        } else if idStr.hasPrefix("preloaded:") {
            let uuidStr = String(idStr.dropFirst("preloaded:".count))
            guard let uuid = UUID(uuidString: uuidStr),
                  let preloaded = PreloadedRoutines.all.first(where: { $0.id == uuid }) else { return nil }
            let routine = Routine(name: preloaded.name, exercises: preloaded.exercises, kind: .workout)
            return RoutineLoadRequest(routine: routine, isSavedRoutine: false, autoStart: true)
        }
        return nil
    }

    private func checkPendingRoutine() {
        guard let idStr = AppDefaults.store.string(forKey: pendingRoutineKey),
              let request = pendingRoutineRequest(for: idStr) else { return }
        AppDefaults.store.removeObject(forKey: pendingRoutineKey)
        loadRoutine(request)
    }
}

#Preview {
    RootTabView()
}
