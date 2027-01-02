import Foundation
import UserNotifications
import WatchKit

/// Taps the wrist at each phase change of a plain timer.
///
/// A timer has no workout session (that's what turned on the Fitness Focus), so watchOS suspends the
/// app once the wrist is down and it can't play haptics itself. Local notifications still arrive.
/// The iPhone schedules the same ones under the same identifiers, which is how the system knows a
/// pair is one alert. Workouts don't need this: their session keeps the app running.
@MainActor
final class WatchTimerAlerts: NSObject, UNUserNotificationCenterDelegate {
    static let shared = WatchTimerAlerts()

    /// The newest state of the session being followed.
    private var current: SessionSync?
    private var scheduledIDs: [String] = []

    /// Call at launch.
    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// Call while the app is on screen; the system can't ask from the background. Alerts added before
    /// the person allows them are dropped, so this schedules them again afterwards.
    func requestPermission() {
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            schedule()
        }
    }

    /// Replaces the pending alerts with the ones this state leads to: none for a workout, or while
    /// paused, resting without a timer, or finished.
    func update(_ sync: SessionSync) {
        if let current, sync.workoutID == current.workoutID {
            guard sync.revision > current.revision else { return }
        } else if sync.state.isFinished {
            return   // left over from earlier, not the session being followed
        }
        current = sync
        schedule()
    }

    private func schedule() {
        removePending()
        guard let current, current.kind == .timer, !current.state.isPaused, !current.state.isFinished else { return }
        let now = Date()
        // Catch up first: the state may be from a phase or two ago.
        var engine = SessionEngine(exercises: current.exercises, state: current.state)
        engine.tick(now: now)
        for alert in engine.upcomingAlerts(kind: .timer, after: now) {
            scheduledIDs.append(alert.identifier)
            UNUserNotificationCenter.current().add(alert.request(from: now))
        }
    }

    /// The person ended the session on the watch.
    func cancel() {
        current?.state.isFinished = true
        removePending()
    }

    private func removePending() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: scheduledIDs)
        scheduledIDs = []
    }

    // Completion-handler form for the reason given in `NotificationRouter`.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async {
            // On screen and awake, the timer view plays its own haptic. With the wrist down the app
            // can still be in front but inactive, and its haptics don't play.
            completionHandler(WKApplication.shared().applicationState == .active ? [] : [.banner, .sound])
        }
    }
}
