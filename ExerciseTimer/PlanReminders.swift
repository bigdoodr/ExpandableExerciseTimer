import Foundation
import UserNotifications
import Observation

// MARK: - Plan-day reminders
//
// An optional local notification on each day the active plan has a workout, at a time the
// person picks in Settings. Everything is scheduled on-device with one-shot calendar triggers (at
// most the next `maximumPending`, as iOS keeps only 64 pending notifications), and rescheduled
// whenever something that changes the answer happens: the setting, a new or ended plan, a logged
// workout, a sync from another device, or the app coming to the foreground.
//
// Which workout a reminder names follows the same rule as "Up Next": sessions are done in order and
// dates are a guide, so the first upcoming plan day names the first session not done yet, the second
// names the second, and so on. A day whose session is already done gets no reminder, and neither
// does today once a plan workout has been logged today.

enum PlanReminders {
    static let enabledKey = "planRemindersEnabled"
    /// Minutes after midnight, local time.
    static let timeKey = "planReminderMinutes"
    static let defaultMinutes = 8 * 60
    static let maximumPending = 60
    nonisolated static let identifierPrefix = "planReminder."

    struct Reminder: Equatable {
        var identifier: String
        var fireDate: Date
        var title: String
        var body: String
    }

    /// The reminders to have pending right now. Pure, so it can be tested with a fixed clock.
    static func upcoming(plan: TrainingPlan, history: [CompletedWorkout], minutesAfterMidnight: Int,
                         now: Date, calendar: Calendar = .current) -> [Reminder] {
        let sessions = plan.sessions(calendar: calendar)
        let done = plan.completedIndices(in: history)
        let notDone = sessions.filter { !done.contains($0.index) }
        let trainedToday = history.contains {
            $0.planSession?.planID == plan.id && calendar.isDate($0.date, inSameDayAs: now)
        }
        let minutes = min(max(minutesAfterMidnight, 0), 24 * 60 - 1)

        let days: [(session: PlannedSession, fire: Date)] = notDone.compactMap { session in
            guard let fire = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: session.date),
                  fire > now else { return nil }
            if trainedToday && calendar.isDate(session.date, inSameDayAs: now) { return nil }
            return (session, fire)
        }

        return days.prefix(maximumPending).enumerated().map { k, day in
            // The k-th plan day still ahead gets the k-th session not done yet.
            let session = notDone[min(k, notDone.count - 1)]
            let workoutName = plan.workouts.indices.contains(session.workoutIndex)
                ? plan.workouts[session.workoutIndex].name : "Workout"
            return Reminder(identifier: "\(identifierPrefix)\(plan.id.uuidString).\(day.session.index)",
                            fireDate: day.fire,
                            title: "Plan day: \(workoutName)",
                            body: "Week \(session.week) of \(plan.weeks) · \(plan.name). Open the Plan tab when you're ready.")
        }
    }

    /// Replaces every pending plan reminder with the current set (none when the setting is off or
    /// there's no plan). Safe to call often.
    static func reschedule() {
#if DEBUG
        if ScreenshotMode.isActive { return }
#endif
        let defaults = AppDefaults.store
        let enabled = defaults.bool(forKey: enabledKey)
        let minutes = defaults.object(forKey: timeKey) as? Int ?? defaultMinutes
        let reminders: [Reminder]
        if enabled, let plan = TrainingPlanStore.shared.plan {
            reminders = upcoming(plan: plan, history: WorkoutHistoryStore.shared.workouts,
                                 minutesAfterMidnight: minutes, now: Date())
        } else {
            reminders = []
        }

        Task {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            let stale = pending.map(\.identifier).filter { $0.hasPrefix(identifierPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: stale)
            for reminder in reminders {
                let content = UNMutableNotificationContent()
                content.title = reminder.title
                content.body = reminder.body
                content.sound = .default
                let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.fireDate)
                let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
                try? await center.add(UNNotificationRequest(identifier: reminder.identifier, content: content, trigger: trigger))
            }
        }
    }

    /// Asks for permission to notify. Returns false if the person said no (now or earlier).
    static func requestPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional: return true
        case .denied: return false
        default: return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
    }

    /// Whether notifications are currently turned off for the app in system Settings.
    static func isDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }
}

// MARK: - Opening a reminder

/// The app's notification delegate. Tapping a Plan-day reminder asks the root view to show the
/// Plan tab, and reminders that arrive while the app is open still show as a banner. Rest and set
/// alerts from a running session don't, since the session itself is on screen.
@Observable
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()

    /// Set when a tapped notification wants a tab shown; the root view switches to it and clears it.
    /// Kept until then, so a tap that launches the app still lands once the root view appears.
    var requestedTab: AppTab?

    /// Call at launch, before the app finishes launching, so a tap that launched the app is delivered.
    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    // These use the completion-handler forms on purpose. With the `async` forms, Swift calls UIKit's
    // completion handler from a background thread, and UIKit crashes the app when a notification is
    // tapped ("Call must be made on main thread").

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let opensPlan = response.notification.request.identifier.hasPrefix(PlanReminders.identifierPrefix)
        DispatchQueue.main.async {
            if opensPlan { self.requestedTab = .plan }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(Self.presentationOptions(forIdentifier: notification.request.identifier))
    }

    /// How a notification that arrives while the app is open is shown. The running session already
    /// shows and sounds each phase change, so its rest and set alerts are only for when the app is
    /// in the background.
    nonisolated static func presentationOptions(forIdentifier identifier: String) -> UNNotificationPresentationOptions {
        identifier.hasPrefix(SessionController.notificationPrefix) ? [] : [.banner, .list, .sound]
    }
}
