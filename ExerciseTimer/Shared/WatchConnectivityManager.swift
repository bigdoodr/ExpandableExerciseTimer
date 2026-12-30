import Foundation
internal import Combine

#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

#if canImport(WatchConnectivity)

@MainActor
final class WatchConnectivityManager: NSObject, ObservableObject {

    static let shared = WatchConnectivityManager()
    
    @Published var receivedExercises: [Exercise] = []
    @Published var receivedCommand: WorkoutCommand?
    /// Increments on every received command, even ones identical to the last (e.g. repeated
    /// `.repsComplete` taps for consecutive sets). Views observe this instead of `receivedCommand`
    /// directly, since two back-to-back assignments of an *equal* enum value in the same run-loop
    /// tick get coalesced by SwiftUI's onChange and never fire.
    @Published var commandSequence = 0
    @Published var isWatchReachable = false
    @Published var receivedHealthKitEnabled = false
    @Published var receivedActivityType: String?
    /// Whether the exercises currently held are an Exercises-tab workout or a Timers-tab session.
    @Published var receivedSessionKind: SessionKind = .workout
    /// Time-in-zone forwarded from the watch once it ends the HealthKit session it owns.
    /// Lives here rather than in a view's `@State` because it arrives *after* the recap has
    /// replaced the workout view — any `onChange` attached to that view is torn down by then.
    @Published var completedZoneSummary: [HRZoneRecapEntry] = []
    /// The workout currently in progress (or most recently started). Used to reject a
    /// `.zoneSummary` that was computed for a *previous* workout but arrives late — see
    /// `WorkoutCommand.zoneSummary`.
    @Published private(set) var currentWorkoutID: UUID?

    private var session: WCSession?
    /// Last application context pushed, so a session-state update can be merged into it rather
    /// than wiping the exercise list / HealthKit settings that also live there.
    private var lastContext: [String: Any] = [:]
    
    override init() {
        super.init()
        if WCSession.isSupported() {
            session = WCSession.default
            session?.delegate = self
            session?.activate()
        }
    }
    
    /// Send a workout command to the counterpart
    func sendWorkoutCommand(_ command: WorkoutCommand) {
        // A new workout invalidates the previous workout's zone breakdown.
        if case .start(_, _, _, _, let workoutID) = command {
            currentWorkoutID = workoutID
            completedZoneSummary = []
        }
        guard let session, session.activationState == .activated else { return }
        guard let data = try? JSONEncoder().encode(command) else { return }
        let message: [String: Any] = [WCContextKey.workoutCommand: data]

        // Session state is "latest wins": send it live when possible, and also park the newest
        // copy in the application context so a watch that was asleep or out of range catches up
        // the moment it reconnects. Never queued with transferUserInfo — a backlog of stale
        // states replayed in order is exactly what we don't want.
        if case .sync = command {
            var context = lastContext
            context[WCContextKey.sessionSync] = data
            lastContext = context
            try? session.updateApplicationContext(context)
            if session.isReachable {
                session.sendMessage(message, replyHandler: nil, errorHandler: nil)
            }
            return
        }
        // The finished state stays parked after a session ends, so a watch that was asleep then
        // learns it's over instead of counting on. A watch that isn't following it ignores it.

        // Zone summaries are computed only once the HealthKit session has finished, which
        // routinely lands while the counterpart is backgrounded or mid-transition.
        // transferUserInfo queues reliably and delivers regardless of reachability;
        // sendMessage would silently drop it.
        if case .zoneSummary = command {
            session.transferUserInfo(message)
            return
        }

        // Never queue a timer's `.start` either: it could arrive after the timer is over and start it
        // again on the watch. The state parked above has all the watch needs to join in.
        let isTimerStart = if case .start(_, .timer, _, _, _) = command { true } else { false }

        if session.isReachable {
            session.sendMessage(message, replyHandler: nil) { error in
                print("WC sendMessage failed: \(error.localizedDescription)")
                // Only queue commands that are safe to deliver out-of-order later.
                // Never queue time-sensitive or idempotent-breaking commands.
                switch command {
                case .healthData, .stop, .pause, .resume, .repsComplete, .skipPhase, .startRest, .endRest, .wake, .undo, .sync: return
                default: break
                }
                if isTimerStart { return }
                session.transferUserInfo(message)
            }
        } else {
            // When counterpart is unreachable, only queue durable setup commands.
            switch command {
            case .healthData, .stop, .pause, .resume, .repsComplete, .skipPhase, .startRest, .endRest, .wake, .undo, .sync: return
            default: break
            }
            if isTimerStart { return }
            session.transferUserInfo(message)
        }
    }

    #if os(watchOS)
    /// The newest session state the iPhone has parked, for when the app comes to the front: one that
    /// arrived in the background may not have reached the view.
    var parkedSync: WorkoutCommand? {
        guard let data = session?.receivedApplicationContext[WCContextKey.sessionSync] as? Data else { return nil }
        return try? JSONDecoder().decode(WorkoutCommand.self, from: data)
    }

    /// The iPhone opened this app for a plain timer. Until its intervals arrive, don't offer the
    /// workout that was here before.
    func prepareForTimer() {
        guard receivedSessionKind != .timer else { return }
        receivedSessionKind = .timer
        receivedExercises = []
        receivedHealthKitEnabled = false
        receivedActivityType = nil
    }

    /// Keeps a background wake-up going until what the iPhone sent has been handled.
    func finishPendingContent() async {
        for _ in 0..<20 where session?.activationState != .activated || session?.hasContentPending == true {
            try? await Task.sleep(for: .milliseconds(200))
        }
        try? await Task.sleep(for: .milliseconds(300))
    }
    #endif
    
    /// Update application context with exercise list (reliable, persisted delivery).
    /// `hrZoneSettings` isn't defaulted to `HRZoneStore.load()` because a default-argument
    /// expression is evaluated in a nonisolated context, which can't reference this module's
    /// (MainActor-isolated by default) declarations — callers pass it explicitly instead.
    func updateContext(exercises: [Exercise], kind: SessionKind, healthKitEnabled: Bool, activityType: String?, hrZoneSettings: HRZoneSettings) {
        guard let session, session.activationState == .activated else { return }
        guard let exerciseData = try? JSONEncoder().encode(exercises) else { return }

        var context: [String: Any] = [
            WCContextKey.exercises: exerciseData,
            WCContextKey.healthKitEnabled: healthKitEnabled,
            WCContextKey.sessionKind: kind.rawValue
        ]
        if let activityType {
            context[WCContextKey.activityType] = activityType
        }
        if let zoneData = try? JSONEncoder().encode(hrZoneSettings) {
            context[WCContextKey.hrZoneSettings] = zoneData
        }

        // Keep any in-flight session state alongside the refreshed exercise list.
        if let sync = lastContext[WCContextKey.sessionSync] { context[WCContextKey.sessionSync] = sync }
        lastContext = context
        try? session.updateApplicationContext(context)
    }
    
    private func handleReceivedMessage(_ message: [String: Any]) {
        if let exerciseData = message[WCContextKey.exercises] as? Data,
           let exercises = try? JSONDecoder().decode([Exercise].self, from: exerciseData) {
            Task { @MainActor in
                self.receivedExercises = exercises
            }
        }
        
        // Extract HealthKit settings from context
        if let hkEnabled = message[WCContextKey.healthKitEnabled] as? Bool {
            Task { @MainActor in
                self.receivedHealthKitEnabled = hkEnabled
            }
        }
        if let actType = message[WCContextKey.activityType] as? String {
            Task { @MainActor in
                self.receivedActivityType = actType
            }
        }
        if let kindRaw = message[WCContextKey.sessionKind] as? String,
           let kind = SessionKind(rawValue: kindRaw) {
            Task { @MainActor in
                self.receivedSessionKind = kind
            }
        }
        // Written straight to this device's own UserDefaults under the same key HRZoneStore
        // reads from, so HealthKitWorkoutManager doesn't need to know whether it's running
        // standalone (reading its own settings) or receiving a phone-synced copy.
        if let zoneData = message[WCContextKey.hrZoneSettings] as? Data,
           let zoneSettings = try? JSONDecoder().decode(HRZoneSettings.self, from: zoneData) {
            HRZoneStore.save(zoneSettings)
        }

        // A session state parked in the application context (see `sendWorkoutCommand`).
        if let syncData = message[WCContextKey.sessionSync] as? Data,
           let command = try? JSONDecoder().decode(WorkoutCommand.self, from: syncData) {
            #if os(watchOS)
            if case .sync(let sync) = command { WatchTimerAlerts.shared.update(sync) }
            #endif
            Task { @MainActor in
                self.receivedCommand = command
                self.commandSequence += 1
            }
        }

        if let commandData = message[WCContextKey.workoutCommand] as? Data,
           let command = try? JSONDecoder().decode(WorkoutCommand.self, from: commandData) {
            #if os(watchOS)
            if case .sync(let sync) = command { WatchTimerAlerts.shared.update(sync) }
            #endif
            Task { @MainActor in
                self.receivedCommand = command
                self.commandSequence += 1
                // Also extract exercises from start command
                if case .start(let exercises, let kind, _, _, let workoutID) = command {
                    self.receivedExercises = exercises
                    self.receivedSessionKind = kind
                    self.currentWorkoutID = workoutID
                    // A new workout invalidates the previous workout's zone breakdown.
                    self.completedZoneSummary = []
                }
                // Stored on the manager rather than in a view's @State: this arrives after the
                // recap has replaced the workout view, so an onChange on that view is already gone.
                // Only accepted if it matches the workout currently in progress — `.zoneSummary` is
                // sent via `transferUserInfo` (queued, best-effort) and can arrive after a later
                // workout has already started, in which case it's stale and must be discarded.
                if case .zoneSummary(let zones, let workoutID) = command, workoutID == self.currentWorkoutID {
                    self.completedZoneSummary = zones
                }
            }
        }
    }
}

extension WatchConnectivityManager: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        Task { @MainActor in
            self.isWatchReachable = session.isReachable
        }
    }
    
    #if os(iOS)
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
    #endif
    
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        Task { @MainActor in
            self.handleReceivedMessage(message)
        }
    }
    
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in
            self.handleReceivedMessage(applicationContext)
        }
    }
    
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        Task { @MainActor in
            self.handleReceivedMessage(userInfo)
        }
    }
    
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.isWatchReachable = session.isReachable
        }
    }
}
#endif
