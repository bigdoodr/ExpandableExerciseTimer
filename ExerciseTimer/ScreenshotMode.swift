#if DEBUG
import SwiftUI
import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

// MARK: - Screenshot mode
//
// DEBUG-only support for capturing App Store screenshots deterministically.
//
//   -screenshotMode              seeded, isolated data; no onboarding; frozen clock
//   -screenshotScene <name>      jump straight to one scene (see `ScreenshotScene`)
//
// Nothing here changes session or plan behaviour: it builds a `SessionEngine` with explicit
// dates, wraps it in a `SessionController` that never starts its ticker, and seeds a throwaway
// history, plan, UserDefaults suite and (on iOS) fake Health values.

@MainActor
enum ScreenshotMode {
    // MARK: Flags

    static let isActive = ProcessInfo.processInfo.arguments.contains("-screenshotMode")

    static let scene: ScreenshotScene? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-screenshotScene"), args.indices.contains(i + 1) else { return nil }
        return ScreenshotScene(rawValue: args[i + 1])
    }()

    /// `-screenshotLive`: the session scene runs with a ticking clock (for video clips).
    static let isLive = ProcessInfo.processInfo.arguments.contains("-screenshotLive")

    static var opensPlanSheet: Bool { scene == .overview }
    static var opensCreatePlan: Bool { scene == .createPlan }
    static var opensBrowse: Bool { scene == .browse }

    static var initialTab: AppTab {
        switch scene {
        case .plan, .createPlan: return .plan
        case .routines, .browse: return .routines
        case .library: return .library
        case .timer: return .timers
        default: return .exercises
        }
    }

    // MARK: Mac window

#if os(macOS)
    /// Sizes the main window for an App Store capture: the biggest 16:10 App Store size that fits,
    /// on a Retina display when one is connected. The app does this itself, so the
    /// capture script needs no Accessibility permission to resize it.
    static func sizeMacWindow() {
        guard isActive else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { return }
            // The biggest App Store Mac size (16:10: 2880 x 1800, 2560 x 1600, 1440 x 900 or 1280 x 800
            // pixels) whose window fits the screen. 2880 x 1800 needs a 1440 x 900-point window, which a
            // display scaled to 1352 x 878 points can't show, so that display gets 2560 x 1600.
            let screen = NSScreen.screens.first(where: { $0.backingScaleFactor >= 2 }) ?? window.screen ?? NSScreen.main
            // Everything below the menu bar, the Dock's space included: the window may sit behind the Dock,
            // because the capture is of the window itself. Leaving the Dock's space out would make a
            // 1440 x 900-point window too tall for a 1512 x 982-point screen.
            let visible = screen.map { NSRect(x: $0.frame.minX, y: $0.frame.minY, width: $0.frame.width,
                                               height: $0.visibleFrame.maxY - $0.frame.minY) }
                ?? NSRect(x: 0, y: 0, width: 1440, height: 940)
            let scale = max(screen?.backingScaleFactor ?? 1, 1)
            let pixelSizes: [NSSize] = [NSSize(width: 2880, height: 1800), NSSize(width: 2560, height: 1600),
                                        NSSize(width: 1440, height: 900), NSSize(width: 1280, height: 800)]
            let size = pixelSizes.map { NSSize(width: $0.width / scale, height: $0.height / scale) }
                .first { $0.width <= visible.width && $0.height <= visible.height } ?? NSSize(width: 640, height: 400)
            window.setFrame(NSRect(x: visible.minX, y: visible.maxY - size.height, width: size.width, height: size.height),
                            display: true)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
#endif

    // MARK: Isolated storage

    /// A fresh temporary directory for `WorkoutHistoryStore` and `TrainingPlanStore`; `nil` when off.
    static let storeDirectory: URL? = {
        guard isActive else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("EETScreenshotMode", isDirectory: true)
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// A separate UserDefaults suite, wiped on every launch.
    static let defaultsSuite: UserDefaults? = {
        let name = "com.bigdoodr.ExerciseTimer.screenshotMode"
        UserDefaults().removePersistentDomain(forName: name)
        return UserDefaults(suiteName: name)
    }()

    // MARK: Entry point

    static func prepareIfNeeded() {
        guard isActive else { return }
        #if canImport(UIKit)
        UIView.setAnimationsEnabled(false)
        UIApplication.shared.isIdleTimerDisabled = true
        #endif
        seedDefaults()
        seedHistoryAndPlan()
        fakeHealth()
    }

    // MARK: Seed: routines

    static let upperPush = ScreenshotScenes.upperPush
    static let legDay = ScreenshotScenes.legDay
    static let metCon = ScreenshotScenes.metCon
    static let tabata = ScreenshotScenes.tabata

    private static func seedDefaults() {
        let defaults = AppDefaults.store
        let routines = [
            Routine(name: "Upper Push", exercises: upperPush, kind: .workout),
            Routine(name: "Leg Day", exercises: legDay, kind: .workout),
            Routine(name: "Friday MetCon", exercises: metCon, kind: .workout),
            Routine(name: "Tabata", exercises: tabata, kind: .timer),
        ]
        if let data = try? JSONEncoder().encode(routines) { defaults.set(data, forKey: "savedRoutines") }
        // The builder tabs open on something real rather than an empty row.
        if let data = try? JSONEncoder().encode(upperPush) { defaults.set(data, forKey: "savedExercises") }
        if let data = try? JSONEncoder().encode(tabata) { defaults.set(data, forKey: "savedTimers") }
        defaults.set(true, forKey: "keepScreenAwake")
        // The Library scene: two of the person's own exercises at the top, and a few starred moves.
        defaults.set(["Sandbag Over Shoulder", "Sled Push"], forKey: "customExercises_v1")
        defaults.set(["catalog:barbell-bench-press", "catalog:close-grip-push-ups", "catalog:db-flat-bench-press",
                      "catalog:db-overhead-press", "custom:sled push"], forKey: "favoriteExercises_v1")
    }

    // MARK: Seed: history and plan

    /// When the capture was launched. Every seeded date is relative to it, and every scene's
    /// engine starts at it, so "last time" lookups (which only consider earlier workouts) work.
    static let base = ScreenshotScenes.base

    private typealias SetSpec = (reps: Int?, weight: Double?)

    private static func completedWorkout(daysAgo: Double, name: String, duration: TimeInterval,
                                         exercises: [Exercise], sets: [[SetSpec]],
                                         planSession: PlanSessionRef? = nil, at date: Date? = nil) -> CompletedWorkout {
        let when = date ?? base.addingTimeInterval(-daysAgo * 86_400)
        var records: [SetRecord] = []
        for (index, exercise) in exercises.enumerated() where sets.indices.contains(index) {
            for (n, spec) in sets[index].enumerated() {
                records.append(SetRecord(exerciseID: exercise.id, exerciseIndex: index, exerciseName: exercise.name,
                                         round: n + 1, reps: spec.reps, weight: spec.weight, weightUnit: exercise.weightUnit,
                                         activeDuration: exercise.isTimeBased ? exercise.exerciseDuration : 40,
                                         skipped: false, completedAt: when))
            }
        }
        return CompletedWorkout(date: when, kind: .workout, routineName: name, duration: duration,
                                completedNaturally: true, records: records, planSession: planSession)
    }

    private static func seedHistoryAndPlan() {
        var workouts: [CompletedWorkout] = []
        let none: SetSpec = (nil, nil)

        // Upper Push, three weeks running. The latest Bench Press hits every rep at 135 lb, so the
        // "try 140 lb" hint shows on the Bench Press card.
        func upper(_ days: Double, bench: [SetSpec], press: [SetSpec], incline: [SetSpec], pushdown: [SetSpec]) -> CompletedWorkout {
            completedWorkout(daysAgo: days, name: "Upper Push", duration: 2_700, exercises: upperPush,
                             sets: [bench, press, incline, pushdown])
        }
        workouts.append(upper(21, bench: [(9, 125), (8, 125), (8, 125)], press: [(8, 80), (8, 80), (8, 80)],
                              incline: [(12, 45), (11, 45), (10, 45)], pushdown: [(15, 45), (14, 45), (12, 45)]))
        workouts.append(upper(14, bench: [(10, 130), (9, 130), (8, 130)], press: [(10, 80), (9, 80), (8, 80)],
                              incline: [(12, 50), (11, 50), (10, 50)], pushdown: [(15, 50), (13, 50), (12, 50)]))
        workouts.append(upper(7, bench: [(10, 135), (10, 135), (10, 135)], press: [(10, 85), (9, 85), (8, 85)],
                              incline: [(12, 50), (11, 50), (11, 50)], pushdown: [(15, 50), (14, 50), (12, 50)]))

        // Leg Day twice, deadlift topping out at 275 lb (the recap scene beats it with 295).
        func legs(_ days: Double, squat: [SetSpec], deadlift: [SetSpec]) -> CompletedWorkout {
            completedWorkout(daysAgo: days, name: "Leg Day", duration: 3_000, exercises: legDay,
                             sets: [squat, deadlift, [none, none, none], [none, none, none], [(15, 90), (15, 90), (15, 90)]])
        }
        workouts.append(legs(19, squat: [(8, 215), (8, 215), (7, 215), (6, 215)], deadlift: [(5, 265), (5, 265), (5, 265)]))
        workouts.append(legs(12, squat: [(8, 225), (7, 225), (6, 225), (6, 225)], deadlift: [(5, 275), (5, 275), (5, 275)]))

        // Friday MetCon: eight rounds before the 12:00 cap.
        let rounds: [SetSpec] = Array(repeating: (10, 40), count: 8)
        workouts.append(completedWorkout(daysAgo: 5, name: "Friday MetCon", duration: 720, exercises: metCon,
                                         sets: [rounds, Array(repeating: (15, nil), count: 8), Array(repeating: (15, 53), count: 8)]))

        // The active plan: Build Muscle, dumbbells, three days a week anchored on the launch day
        // (today, today + 2, today + 4, wrapping round the week), started 7 days ago. Sessions 0–2
        // fall 7, 5 and 3 days ago and are done and tagged; session 3 (Week 2 · Build, Full Body B)
        // falls today, so Up Next always says "Today".
        var options = PlanGenerator.Options()
        options.goal = .muscle
        options.equipment = .dumbbells
        let calendar = Calendar.current
        let today = calendar.component(.weekday, from: base)   // 1 = Sunday … 7 = Saturday
        options.weekdays = [0, 2, 4].map { (today - 1 + $0) % 7 + 1 }.sorted()
        options.startDate = calendar.date(byAdding: .day, value: -7, to: base) ?? base.addingTimeInterval(-7 * 86_400)
        let plan = PlanGenerator.make(options)

        let planWeights: [String: Double] = [
            "Goblet Squat": 50, "DB Bench Press": 45, "One-Arm DB Row": 50, "DB Romanian Deadlift": 50, "DB Shoulder Press": 35,
            "DB Split Squat": 30, "Incline DB Press": 45, "DB Pullover": 40, "DB Hip Thrust": 50, "DB Lateral Raise": 15,
        ]
        let sessions = plan.sessions()
        for index in 0..<3 where sessions.indices.contains(index) {
            let session = sessions[index]
            let template = plan.workouts[session.workoutIndex]
            // Incline DB Press and DB Pullover hit the top of the 8–12 range, so the next session
            // suggests a heavier pair; the rest stay inside the range.
            let sets: [[SetSpec]] = template.exercises.map { e in
                guard !e.isTimeBased else { return Array(repeating: none, count: e.sets) }
                let reps = (e.name == "Incline DB Press" || e.name == "DB Pullover") ? 12 : 10
                return Array(repeating: (reps, planWeights[e.name]), count: e.sets)
            }
            // Early evening on the day the session was planned for (always in the past: 7, 5 and 3 days ago).
            let finished = session.date.addingTimeInterval(18 * 3_600)
            workouts.append(completedWorkout(daysAgo: 0, name: "\(template.name) · Week \(session.week)", duration: 2_400,
                                             exercises: template.exercises, sets: sets,
                                             planSession: PlanSessionRef(planID: plan.id, index: session.index),
                                             at: finished))
        }

        // The store returns "last time" by walking backwards, so add oldest first.
        for workout in workouts.sorted(by: { $0.date < $1.date }) { WorkoutHistoryStore.shared.add(workout) }
        TrainingPlanStore.shared.save(plan)
    }

    // MARK: Fake Health

    private static func fakeHealth() {
        #if os(iOS) && canImport(HealthKit)
        let hk = HealthKitWorkoutManager.shared
        hk.heartRate = 142
        hk.activeCalories = 186
        hk.currentHRZoneIndex = 2
        hk.isWorkoutActive = true
        // So the Settings tab doesn't wear a "!" badge for a missing age.
        hk.age = 34
        #if canImport(WatchConnectivity)
        // The recap reads its zone breakdown from here (forwarded from the watch in real use).
        let bounds: [(Double?, Double?)] = [(95, 114), (114, 133), (133, 152), (152, 171), (171, nil)]
        let seconds: [TimeInterval] = [190, 400, 845, 330, 45]   // Z1 3:10, Z2 6:40, Z3 14:05, Z4 5:30, Z5 0:45
        WatchConnectivityManager.shared.completedZoneSummary = (0..<5).map {
            HRZoneRecapEntry(zoneIndex: $0, duration: seconds[$0], minBPM: bounds[$0].0, maxBPM: bounds[$0].1)
        }
        #endif
        #endif
    }

    // MARK: Scenes

    private static var controllers: [SessionKind: SessionController] = [:]

    /// The frozen session for `kind`, if the requested scene is a session scene of that kind.
    static func controller(for kind: SessionKind) -> SessionController? {
        guard isActive, let scene, scene.sessionKind == kind else { return nil }
        if let existing = controllers[kind] { return existing }
        let built = makeController(for: scene)
        controllers[kind] = built
        return built
    }

    private static func makeController(for scene: ScreenshotScene) -> SessionController {
        // `controller(for:)` only routes session scenes here, so the shared builder always has one.
        guard let frozen = isLive ? ScreenshotScenes.liveSession(for: scene) : ScreenshotScenes.session(for: scene) else {
            preconditionFailure("\(scene) is not a session scene")
        }
        return SessionController(frozenEngine: frozen.engine, now: frozen.now, kind: frozen.kind,
                                 routineName: frozen.routineName, history: WorkoutHistoryStore.shared, live: isLive)
    }
}
#endif
