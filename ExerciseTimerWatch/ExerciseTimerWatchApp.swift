import SwiftUI
import HealthKit
import WatchConnectivity

@main
struct ExerciseTimerWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) var delegate
    
    @StateObject private var connectivityManager = WatchConnectivityManager.shared
    @StateObject private var healthKitManager = HealthKitWorkoutManager.shared
    
    init() {
        #if DEBUG
        // Screenshot mode: no permission prompt over the capture.
        if ProcessInfo.processInfo.arguments.contains("-screenshotMode") { return }
        #endif
        // Request HealthKit authorization at app launch
        Task {
            await HealthKitWorkoutManager.shared.requestAuthorization()
        }
    }
    
    var body: some Scene {
        WindowGroup {
            WatchWorkoutView()
                .environmentObject(connectivityManager)
                .environmentObject(healthKitManager)
        }
        // The iPhone sent something while the app was in the background, such as a paused timer.
        .backgroundTask(.watchConnectivity) {
            await WatchConnectivityManager.shared.finishPendingContent()
        }
    }
}

final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        WatchTimerAlerts.shared.install()
    }

    /// Called when the iPhone launches this app via HKHealthStore.startWatchApp(with:).
    /// Only PREPARE the session here — the user hasn't tapped Start yet, and preparing
    /// keeps the app surfaced on wrist raise. startWorkoutSession() reuses the
    /// .prepared session when the workout actually begins.
    ///
    /// A plain timer opens the app the same way but gets no session: even a prepared one makes
    /// watchOS treat the timer as a workout, which can turn on the Fitness Focus.
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { @MainActor in
            if HealthKitWorkoutManager.isTimerLaunch(workoutConfiguration) {
                HealthKitWorkoutManager.shared.discardPreparedSession()
                WatchConnectivityManager.shared.prepareForTimer()
                return
            }
            await HealthKitWorkoutManager.shared.prepareWorkoutSession(with: workoutConfiguration)
        }
    }
}
