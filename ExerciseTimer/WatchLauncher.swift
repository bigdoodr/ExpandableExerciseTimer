#if canImport(WatchConnectivity)
import Foundation
import WatchConnectivity
#if canImport(HealthKit)
import HealthKit
#endif

/// Opens the watch app from the iPhone. `HKHealthStore.startWatchApp(with:)` is the only API that
/// can; it delivers the configuration to `WatchAppDelegate.handle(_:)` on the watch.
enum WatchLauncher {
    static func open(kind: SessionKind, activityType: String?) {
#if os(iOS) && canImport(HealthKit)
        #if DEBUG
        if ScreenshotMode.isActive { return }   // no Health permission prompt over a recording
        #endif
        guard HKHealthStore.isHealthDataAvailable() else { return }
        // Opening the watch app needs a workout configuration even for a plain timer; the timer one
        // tells the watch not to begin a workout session.
        let config = kind == .workout
            ? HealthKitWorkoutManager.workoutConfiguration(for: activityType)
            : HealthKitWorkoutManager.timerLaunchConfiguration
        HealthKitWorkoutManager.shared.healthStore.startWatchApp(with: config) { success, error in
            if let error {
                print("startWatchApp failed: \(error.localizedDescription)")
            } else if !success {
                print("startWatchApp reported failure (watch app may not be installed)")
            }
        }
#endif
    }
}
#endif
