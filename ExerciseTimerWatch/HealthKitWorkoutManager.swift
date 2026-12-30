import Foundation
import HealthKit
internal import Combine

@MainActor
final class HealthKitWorkoutManager: NSObject, ObservableObject {
    static let shared = HealthKitWorkoutManager()

    let healthStore = HKHealthStore()

    @Published var isWorkoutActive = false
    @Published var heartRate: Double = 0
    @Published var activeCalories: Double = 0
    @Published var startError: String?
    @Published var isAuthorized = false
    /// Estimated max heart rate derived from user's date of birth (220 − age).
    /// Falls back to 185 BPM if DOB is unavailable. Used as fallback zone boundary seed.
    @Published var maxHeartRate: Double = HRZoneCalculator.defaultMaxHR
    /// Age computed from HealthKit's date of birth. `nil` whenever it can't be read — permission
    /// denied, not yet granted, or no birthday set in Health — which looks identical from this
    /// API, so the Settings UI words it as "not available" rather than guessing which case it is.
    @Published var age: Int? = nil
    /// Most recent resting heart rate sample, used to seed an extra low "resting" zone below the
    /// standard 50%-of-max boundary. `nil` if unavailable (permission denied, no data yet, etc.),
    /// in which case the fallback zone config falls back to the standard 5 zones with no resting tier.
    @Published var restingHeartRate: Double? = nil
    /// The person's preferred heart-rate zone boundaries from Health Settings (automatic or
    /// manual, whichever is active there) — the same zones a workout actually uses when this app
    /// doesn't override them with its own manual zones. `nil` when the person hasn't configured
    /// zones in Health at all, or on devices below iOS/watchOS 27. `HeartRateZonesView` reads this
    /// so Settings always shows the zones the Health app considers authoritative.
    @Published var preferredHRZoneBoundaries: [Double]? = nil
    /// Zero-based index of the current HR zone, driven by HealthKit's live zone delegate.
    @Published var currentHRZoneIndex: Int? = nil
    /// The finished HKWorkout after endWorkout() completes; provides zoneGroupsByType for recap.
    @Published var finishedWorkout: HKWorkout? = nil
    /// Time-in-zone snapshot taken from the live builder immediately before it is torn down.
    /// `finishWorkout()` is asynchronous and can hand back a workout whose zone groups aren't
    /// populated yet; the live builder always has the data. Fallback for `zoneRecapEntries()`.
    private var liveZoneSnapshot: [HRZoneRecapEntry] = []

    /// Throttle for forwarding health data to iPhone via WatchConnectivity
    private var lastHealthDataForward: Date = .distantPast

    private var workoutSession: HKWorkoutSession?

    // Stored as Any? so the stored property doesn't require @available
    private var liveWorkoutBuilder: Any?

    // Unused legacy slot kept to avoid breaking any future migration code
    private var legacyWorkoutBuilder: Any?

    func requestAuthorization() async {
        guard HKHealthStore.isHealthDataAvailable() else {
            print("HealthKit is not available on this device")
            startError = "HealthKit not available"
            isAuthorized = false
            return
        }

        let typesToShare: Set<HKSampleType> = [HKObjectType.workoutType()]
        let typesToRead: Set<HKObjectType> = [
            HKObjectType.quantityType(forIdentifier: .heartRate)!,
            HKObjectType.quantityType(forIdentifier: .activeEnergyBurned)!,
            HKObjectType.characteristicType(forIdentifier: .dateOfBirth)!,
            HKObjectType.quantityType(forIdentifier: .restingHeartRate)!
        ]

        do {
            try await healthStore.requestAuthorization(toShare: typesToShare, read: typesToRead)

            // Read permissions may show as .notDetermined for privacy even if granted.
            // Check write permission as a proxy for overall authorization.
            let writeStatus = healthStore.authorizationStatus(for: HKObjectType.workoutType())
            isAuthorized = (writeStatus == .sharingAuthorized)

            if !isAuthorized {
                print("HealthKit write authorization status: \(writeStatus.rawValue)")
                startError = "HealthKit permission denied. Please grant access in Settings."
            } else {
                print("HealthKit authorization granted")
                startError = nil
            }
        } catch {
            print("HealthKit authorization failed: \(error)")
            startError = "Authorization failed: \(error.localizedDescription)"
            isAuthorized = false
        }

        // Attempt DOB fetch regardless of write auth — characteristic reads are separate.
        fetchMaxHeartRate()
        await fetchRestingHeartRate()
        await fetchPreferredHRZoneBoundaries()
    }

    /// Reads the person's preferred heart-rate zone configuration straight from Health Settings —
    /// the same configuration `applyZoneConfiguration(to:)` defers to when starting a workout —
    /// so `HeartRateZonesView` can display the zones that are actually authoritative instead of
    /// recomputing its own from age. Leaves `preferredHRZoneBoundaries` nil if the person hasn't
    /// configured zones in Health, or on OS versions below the API's 27.0 availability.
    func fetchPreferredHRZoneBoundaries() async {
        guard #available(iOS 27.0, watchOS 27.0, *) else {
            preferredHRZoneBoundaries = nil
            return
        }
        guard let hrType = HKQuantityType.quantityType(forIdentifier: .heartRate) else { return }
        let bpm = HKUnit.count().unitDivided(by: .minute())
        guard let config = try? await healthStore.preferredWorkoutZoneConfiguration(for: hrType) else {
            preferredHRZoneBoundaries = nil
            return
        }
        // Each zone but the last carries the upper boundary between it and the next zone.
        preferredHRZoneBoundaries = config.zones.compactMap { $0.maximum?.doubleValue(for: bpm) }
    }

    /// Computes max heart rate as 220 − age using the user's HealthKit date of birth.
    /// Used as the boundary seed when the person has no preferred zone config in Health Settings.
    func fetchMaxHeartRate() {
        do {
            let dob = try healthStore.dateOfBirthComponents()
            if let computedAge = HRZoneCalculator.age(from: dob), computedAge > 10, computedAge < 100 {
                age = computedAge
                maxHeartRate = HRZoneCalculator.maxHR(age: computedAge)
            } else {
                age = nil
            }
        } catch {
            // Keep default if DOB is unavailable or not granted
            age = nil
        }
    }

    /// Fetches the most recent resting heart rate sample, used to seed an extra "resting" zone
    /// boundary below the standard 50%-of-max cutoff. Leaves `restingHeartRate` nil on failure
    /// (no data yet, permission denied, etc.) — callers treat that as "no resting zone available."
    func fetchRestingHeartRate() async {
        guard let type = HKQuantityType.quantityType(forIdentifier: .restingHeartRate) else { return }
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        let samples: [HKSample]? = try? await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: nil, limit: 1, sortDescriptors: [sort]) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: samples)
                }
            }
            healthStore.execute(query)
        }
        if let sample = samples?.first as? HKQuantitySample {
            restingHeartRate = sample.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        }
    }

    /// Ends a session that was prepared but never started, so a plain timer doesn't run with a
    /// leftover workout session behind it. A workout that's under way is left alone.
    func discardPreparedSession() {
        guard let session = workoutSession, session.state == .notStarted || session.state == .prepared else { return }
        workoutSession = nil
        session.end()
    }

    /// Forgets the last workout's results, so a plain timer's recap doesn't show them.
    func clearLastWorkout() {
        guard !isWorkoutActive, liveWorkoutBuilder == nil else { return }
        finishedWorkout = nil
        liveZoneSnapshot = []
        heartRate = 0
        activeCalories = 0
        startError = nil
    }

    /// Prepares a workout session without starting it, causing watchOS to surface the app on wrist raise.
    /// Call this on receipt of the `.wake` command so the Watch app is ready before the user acts.
    func prepareWorkoutSession(with configuration: HKWorkoutConfiguration) async {
        guard workoutSession == nil else { return }
#if os(watchOS)
        do {
            let session = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
            session.delegate = self
            self.workoutSession = session
            session.prepare()
        } catch {
            print("Failed to prepare workout session: \(error)")
        }
#endif
    }

    func startWorkoutSession(with configuration: HKWorkoutConfiguration) async {
        startError = nil
        finishedWorkout = nil
        liveZoneSnapshot = []
        currentHRZoneIndex = nil

        do {
            // On watchOS, HKWorkoutSession + HKLiveWorkoutBuilder have been available
            // since watchOS 5 — no runtime availability check is needed.
            // On iOS, this API requires iOS 26+.
#if os(watchOS)
            // Reuse a session already in .prepared state (set up by prepareWorkoutSession on .wake),
            // so the Watch app stays surfaced without a visible gap.
            let session: HKWorkoutSession
            if let existing = workoutSession, existing.state == .prepared {
                session = existing
            } else {
                if workoutSession != nil { await cleanupSession() }
                session = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
                session.delegate = self
                self.workoutSession = session
            }
            let builder = session.associatedWorkoutBuilder()
            builder.dataSource = HKLiveWorkoutDataSource(
                healthStore: healthStore,
                workoutConfiguration: configuration
            )
            builder.delegate = self
            self.liveWorkoutBuilder = builder

            // Guarded: zoneConfiguration(for:), setCustomZoneConfiguration, and
            // HKWorkoutZoneConfiguration are all new in watchOS 27.
            if #available(watchOS 27.0, *) {
                await applyZoneConfiguration(to: builder)
            }

            let startDate = Date()
            session.startActivity(with: startDate)
            try await builder.beginCollection(at: startDate)
            isWorkoutActive = true
#else
            // Force-clean any stale session from a previous workout
            if workoutSession != nil {
                await cleanupSession()
            }
            if #available(iOS 26.0, *) {
                let session = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
                let builder = session.associatedWorkoutBuilder()
                builder.dataSource = HKLiveWorkoutDataSource(
                    healthStore: healthStore,
                    workoutConfiguration: configuration
                )
                session.delegate = self
                builder.delegate = self
                self.workoutSession = session
                self.liveWorkoutBuilder = builder
                if #available(iOS 27.0, *) {
                    await applyZoneConfiguration(to: builder)
                }
                let startDate = Date()
                session.startActivity(with: startDate)
                try await builder.beginCollection(at: startDate)
                isWorkoutActive = true
            } else {
                startError = "Workout sessions require iOS 26.0 or later"
                print("HealthKit workout sessions require iOS 26.0+")
            }
#endif
        } catch {
            print("Failed to start workout session: \(error)")
            startError = error.localizedDescription
            workoutSession?.end()
            workoutSession = nil
            liveWorkoutBuilder = nil
        }
    }

    /// Sets the heart-rate zone boundaries this workout should use, in priority order: this app's
    /// own manual zones (set in Settings), then whatever the person already has in Health
    /// Settings (left alone by doing nothing — the Health app is the source of truth for
    /// `HeartRateZonesView` too, via `fetchPreferredHRZoneBoundaries()`), then a 220−age (or
    /// default-185) fallback — only reached when neither of the first two applies. A resting-HR
    /// boundary is prepended to the fallback when available, splitting the lowest tier into a
    /// distinct resting zone.
    @available(iOS 27.0, watchOS 27.0, *)
    private func applyZoneConfiguration(to builder: HKLiveWorkoutBuilder) async {
        let hrType = HKQuantityType.quantityType(forIdentifier: .heartRate)!
        let bpm = HKUnit.count().unitDivided(by: .minute())

        if let manualBounds = HRZoneStore.load().upperBounds, !manualBounds.isEmpty {
            let boundaries = manualBounds.map { HKQuantity(unit: bpm, doubleValue: $0) }
            try? await builder.setCustomZoneConfiguration(
                HKWorkoutZoneConfiguration(quantityType: hrType, zoneBoundaries: boundaries),
                for: hrType
            )
            return
        }

        // Leave the person's own Health Settings zones in place if they have any.
        guard (try? await builder.zoneConfiguration(for: hrType)) == nil else { return }

        let maxHR = maxHeartRate
        var boundaryValues = HRZoneCalculator.boundaries(maxHR: maxHR)
        // Prepend a resting-HR boundary below the standard 50%-of-max cutoff when we
        // have a real reading for this person — splits the old catch-all zone 1 into a
        // distinct resting tier plus the standard Recovery zone (see recap zone list).
        if let restingHR = restingHeartRate, restingHR > 0, restingHR < boundaryValues[0] {
            boundaryValues.insert(restingHR, at: 0)
        }
        let boundaries = boundaryValues.map { HKQuantity(unit: bpm, doubleValue: $0) }
        try? await builder.setCustomZoneConfiguration(
            HKWorkoutZoneConfiguration(quantityType: hrType, zoneBoundaries: boundaries),
            for: hrType
        )
    }

    private func cleanupSession() async {
        let session = workoutSession
        workoutSession = nil
        isWorkoutActive = false
        session?.end()

#if os(watchOS)
        if let builder = liveWorkoutBuilder as? HKLiveWorkoutBuilder {
            liveWorkoutBuilder = nil
            do {
                try await builder.endCollection(at: Date())
                _ = try await builder.finishWorkout()
            } catch {
                print("Error cleaning up session: \(error)")
            }
        }
#else
        if #available(iOS 26.0, *),
           let builder = liveWorkoutBuilder as? HKLiveWorkoutBuilder {
            liveWorkoutBuilder = nil
            do {
                try await builder.endCollection(at: Date())
                _ = try await builder.finishWorkout()
            } catch {
                print("Error cleaning up session: \(error)")
            }
        }
#endif
        legacyWorkoutBuilder = nil
    }

    func pauseWorkout() {
        workoutSession?.pause()
    }

    func resumeWorkout() {
        workoutSession?.resume()
    }

    func endWorkout() async {
        // Clear the previous workout's results — but only when this call actually owns a live
        // builder to produce new ones. endWorkout() runs twice for a single workout on the
        // watch-initiated stop path (the watch ends locally, then the iPhone echoes .stop back),
        // and the second call must not wipe what the first one captured.
        if liveWorkoutBuilder != nil {
            finishedWorkout = nil
            liveZoneSnapshot = []
        }

        let session = workoutSession
        workoutSession = nil
        isWorkoutActive = false
        heartRate = 0
        activeCalories = 0
        currentHRZoneIndex = nil

        session?.end()

#if os(watchOS)
        if let builder = liveWorkoutBuilder as? HKLiveWorkoutBuilder {
            liveWorkoutBuilder = nil
            // Snapshot time-in-zone off the live builder before endCollection tears it down.
            liveZoneSnapshot = zoneEntries(fromLiveBuilder: builder)
            do {
                try await builder.endCollection(at: Date())
                finishedWorkout = try await builder.finishWorkout()
            } catch {
                print("Failed to end workout: \(error)")
            }
        }
#else
        if #available(iOS 26.0, *),
           let builder = liveWorkoutBuilder as? HKLiveWorkoutBuilder {
            liveWorkoutBuilder = nil
            do {
                try await builder.endCollection(at: Date())
                finishedWorkout = try await builder.finishWorkout()
            } catch {
                print("Failed to end workout: \(error)")
            }
        }
#endif
        legacyWorkoutBuilder = nil
    }

    /// What the iPhone passes to `startWatchApp(with:)` to open the watch app for a plain timer.
    /// `startWatchApp` is the only way to open it and always takes a workout configuration, so
    /// timers are marked by an unknown location (workouts are always indoor). The mark travels with
    /// the launch itself, so it can't arrive late the way a separate message could.
    static var timerLaunchConfiguration: HKWorkoutConfiguration {
        let config = HKWorkoutConfiguration()
        config.activityType = .other
        config.locationType = .unknown
        return config
    }

    static func isTimerLaunch(_ configuration: HKWorkoutConfiguration) -> Bool {
        configuration.locationType == .unknown
    }

    static func workoutConfiguration(for activityTypeName: String?) -> HKWorkoutConfiguration {
        let config = HKWorkoutConfiguration()
        config.activityType = activityType(from: activityTypeName)
        config.locationType = .indoor
        return config
    }

    private static func activityType(from name: String?) -> HKWorkoutActivityType {
        guard let name else { return .other }
        switch name {
        case WorkoutActivityOption.traditionalStrengthTraining.rawValue:
            return .traditionalStrengthTraining
        case WorkoutActivityOption.highIntensityIntervalTraining.rawValue:
            return .highIntensityIntervalTraining
        case WorkoutActivityOption.yoga.rawValue:
            return .yoga
        case WorkoutActivityOption.flexibility.rawValue:
            return .flexibility
        case WorkoutActivityOption.coreTraining.rawValue:
            return .coreTraining
        case WorkoutActivityOption.functionalStrengthTraining.rawValue:
            return .functionalStrengthTraining
        case WorkoutActivityOption.mixedCardio.rawValue:
            return .mixedCardio
        default:
            return .other
        }
    }
}

extension HealthKitWorkoutManager: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession,
                                     didChangeTo toState: HKWorkoutSessionState,
                                     from fromState: HKWorkoutSessionState,
                                     date: Date) {
        Task { @MainActor in
            switch toState {
            case .running:
                self.isWorkoutActive = true
            case .ended:
                if self.isWorkoutActive {
                    self.isWorkoutActive = false
                }
            default:
                break
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession,
                                     didFailWithError error: any Error) {
        print("Workout session failed: \(error)")
    }
}

// MARK: - Live Workout Builder Delegate

// On watchOS, HKLiveWorkoutBuilderDelegate is available unconditionally (watchOS 5+).
// On iOS, it requires iOS 26+.
#if os(watchOS)
extension HealthKitWorkoutManager: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {
        // Events collected automatically
    }

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder,
                                     didCollectDataOf collectedTypes: Set<HKSampleType>) {
        for type in collectedTypes {
            guard let quantityType = type as? HKQuantityType else { continue }
            let statistics = workoutBuilder.statistics(for: quantityType)

            Task { @MainActor in
                switch quantityType {
                case HKQuantityType.quantityType(forIdentifier: .heartRate):
                    if let statistics, let quantity = statistics.mostRecentQuantity() {
                        self.heartRate = quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
                    }
                    // Derive current zone on @MainActor using the stored builder so
                    // zoneGroup(for:) is called on the correct thread (previously calling
                    // it from a nonisolated context caused intermittent nil returns that
                    // left the zone stuck at Z1 after first entering it).
                    if #available(watchOS 27.0, *),
                       let builder = self.liveWorkoutBuilder as? HKLiveWorkoutBuilder,
                       let hrType = HKQuantityType.quantityType(forIdentifier: .heartRate),
                       let group = builder.zoneGroup(for: hrType),
                       !group.configuration.zones.isEmpty {
                        let bpm = HKUnit.count().unitDivided(by: .minute())
                        let zones = group.configuration.zones
                        // Walk zones low→high; enter the first zone whose maximum exceeds HR.
                        // Zone maximums are always set except for the last (highest) zone.
                        var idx = zones.count - 1
                        for (i, zone) in zones.enumerated() {
                            if let max = zone.maximum, self.heartRate < max.doubleValue(for: bpm) {
                                idx = i
                                break
                            }
                        }
                        self.currentHRZoneIndex = idx
                    }
                case HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned):
                    if let statistics, let quantity = statistics.sumQuantity() {
                        self.activeCalories = quantity.doubleValue(for: .kilocalorie())
                    }
                default:
                    break
                }
                // Forward data to iPhone in the background (throttled to every 2s).
                // This ensures metrics arrive even when the watch screen is off.
                self.forwardHealthDataIfNeeded()
            }
        }
    }
}

extension HealthKitWorkoutManager {
    /// Builds the finished workout's time-in-zone breakdown as plain values, so it can be forwarded
    /// to the iPhone over WatchConnectivity (the iPhone can't read `HKWorkout.zoneGroupsByType`
    /// itself when the watch — not the iPhone — owns the HealthKit session).
    func zoneRecapEntries() -> [HRZoneRecapEntry] {
        if #available(watchOS 27.0, *),
           let hrType = HKQuantityType.quantityType(forIdentifier: .heartRate),
           let zoneGroups = finishedWorkout?.zoneGroupsByType,
           let zoneGroup = zoneGroups[hrType] {
            let bpm = HKUnit.count().unitDivided(by: .minute())
            let entries = zoneGroup.zoneDurations.enumerated().map { index, zoneDuration in
                HRZoneRecapEntry(
                    zoneIndex: index,
                    duration: zoneDuration.duration,
                    minBPM: zoneDuration.zone.minimum?.doubleValue(for: bpm),
                    maxBPM: zoneDuration.zone.maximum?.doubleValue(for: bpm)
                )
            }
            if !entries.isEmpty { return entries }
        }
        // Fall back to the snapshot taken from the live builder before it was discarded.
        return liveZoneSnapshot
    }

    /// Reads time-in-zone straight off a live builder. Called just before the builder is
    /// discarded so the recap still has data if `finishWorkout()` hasn't populated
    /// `zoneGroupsByType` by the time it returns.
    func zoneEntries(fromLiveBuilder builder: HKLiveWorkoutBuilder) -> [HRZoneRecapEntry] {
        guard #available(watchOS 27.0, *),
              let hrType = HKQuantityType.quantityType(forIdentifier: .heartRate),
              let group = builder.zoneGroup(for: hrType) else { return [] }
        let bpm = HKUnit.count().unitDivided(by: .minute())
        return group.zoneDurations.enumerated().map { index, zoneDuration in
            HRZoneRecapEntry(
                zoneIndex: index,
                duration: zoneDuration.duration,
                minBPM: zoneDuration.zone.minimum?.doubleValue(for: bpm),
                maxBPM: zoneDuration.zone.maximum?.doubleValue(for: bpm)
            )
        }
    }

    /// Forwards current health data to iPhone via WatchConnectivity, throttled to every 2 seconds.
    func forwardHealthDataIfNeeded() {
        guard isWorkoutActive else { return }
        let now = Date()
        guard now.timeIntervalSince(lastHealthDataForward) >= 2.0 else { return }
        lastHealthDataForward = now
        WatchConnectivityManager.shared.sendWorkoutCommand(
            .healthData(heartRate: heartRate, activeCalories: activeCalories, hrZoneIndex: currentHRZoneIndex)
        )
    }
}
#else
@available(iOS 26.0, *)
extension HealthKitWorkoutManager: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {
        // Events collected automatically
    }

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder,
                                     didCollectDataOf collectedTypes: Set<HKSampleType>) {
        for type in collectedTypes {
            guard let quantityType = type as? HKQuantityType else { continue }
            let statistics = workoutBuilder.statistics(for: quantityType)

            Task { @MainActor in
                switch quantityType {
                case HKQuantityType.quantityType(forIdentifier: .heartRate):
                    if let statistics, let quantity = statistics.mostRecentQuantity() {
                        self.heartRate = quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
                    }
                case HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned):
                    if let statistics, let quantity = statistics.sumQuantity() {
                        self.activeCalories = quantity.doubleValue(for: .kilocalorie())
                    }
                default:
                    break
                }
            }
        }
    }
}
#endif
