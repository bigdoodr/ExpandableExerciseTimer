import Foundation
import CloudKit

// MARK: - iCloud sync for workout history and the training plan
//
// Optional (off by default, Settings > iCloud). When on, every logged workout and the active
// training plan are mirrored to the person's own private CloudKit database, so another iPhone, iPad
// or Mac signed in to the same Apple Account picks up where they left off: same plan, same
// "Up Next", same "last time" weights.
//
// Why CloudKit and not Apple Health: only Apple Watch sessions are written to Health, a Mac has no
// Health data, and an HKWorkout can't carry the per-set reps and weight that progression needs.
//
// How it works (deliberately simple, no server of ours):
//   • One custom zone, `EETSync`, in the private database.
//   • `Workout` records, one per CompletedWorkout, named by its UUID; field `payload` is the JSON.
//     Workouts never change once logged, so merging is a union by id.
//   • One `Plan` record named `current`; `payload` is the plan's JSON (absent once a plan is ended)
//     and `modified` is when it was set. The newer side wins.
//   • A sync pulls the zone's changes since the last change token, applies them, then pushes
//     whatever this device still owes (ids kept in UserDefaults, so offline work goes up later).
//   • It runs at launch, when the app comes to the foreground, and a moment after a workout is
//     logged or a plan changes. There are no push subscriptions; the next foreground catches up.
//   • Clearing history with sync on deletes those records too, so it clears on every device.

@Observable
final class CloudSync {
    static let shared = CloudSync()

    nonisolated static let containerIdentifier = "iCloud.rocks.scruggsfam.productions.ExpandableExerciseTimer"
    private static let zoneName = "EETSync"
    private static let workoutType = "Workout"
    private static let planType = "Plan"
    private static let planRecordName = "current"

    enum Status: Equatable {
        case off
        case syncing
        case synced(Date)
        case unavailable(String)
        case failed(String)
    }

    private(set) var isEnabled: Bool
    private(set) var status: Status
    /// Bumped whenever a sync changes local history or the plan, so open views can reload.
    private(set) var dataRevision = 0

    // MARK: Persistent bookkeeping

    private enum Key {
        static let enabled = "iCloudSyncEnabled"
        static let pendingSaves = "cloudSync.pendingWorkoutSaves"
        static let pendingDeletes = "cloudSync.pendingWorkoutDeletes"
        static let planDirty = "cloudSync.planDirty"
        static let planModified = "cloudSync.planModified"
        static let changeToken = "cloudSync.changeToken"
        static let zoneReady = "cloudSync.zoneReady"
        static let lastSynced = "cloudSync.lastSynced"
    }

    private let defaults = AppDefaults.store
    private let history = WorkoutHistoryStore.shared
    private let plans = TrainingPlanStore.shared
    /// Created only once sync is turned on, so a build without the iCloud entitlement never touches CloudKit.
    @ObservationIgnored private var container: CKContainer?
    @ObservationIgnored private var isSyncing = false
    @ObservationIgnored private var needsAnotherPass = false
    @ObservationIgnored private var pendingSyncTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    private init() {
        let on = AppDefaults.store.bool(forKey: Key.enabled)
        isEnabled = on
        if on, let last = AppDefaults.store.object(forKey: Key.lastSynced) as? Date {
            status = .synced(last)
        } else {
            status = on ? .syncing : .off
        }
    }

    private var zoneID: CKRecordZone.ID { CKRecordZone.ID(zoneName: Self.zoneName, ownerName: CKCurrentUserDefaultName) }
    private var cloud: CKContainer {
        if let container { return container }
        let made = CKContainer(identifier: Self.containerIdentifier)
        container = made
        return made
    }
    private var database: CKDatabase { cloud.privateCloudDatabase }

    // MARK: Lifecycle

    /// Hooks the stores up (for sync and Plan reminders) and runs a first sync. Call once at launch.
    func start() {
        guard !started else { return }
        started = true
        history.didAdd = { [weak self] workout in
            guard let self else { return }
            if self.isEnabled {
                self.pendingSaves.insert(workout.id)
                self.scheduleSync()
            }
            PlanReminders.reschedule()
        }
        history.didDelete = { [weak self] ids in
            guard let self else { return }
            if self.isEnabled {
                self.pendingSaves.subtract(ids)
                self.pendingDeletes.formUnion(ids)
                self.scheduleSync()
            }
            PlanReminders.reschedule()
        }
        plans.didChange = { [weak self] _ in
            guard let self else { return }
            // Recorded even with sync off, so turning it on later knows which plan is newer.
            self.planModified = Date()
            if self.isEnabled {
                self.planDirty = true
                self.scheduleSync()
            }
            PlanReminders.reschedule()
        }
        PlanReminders.reschedule()
        if isEnabled { Task { await syncNow() } }
    }

    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        isEnabled = on
        defaults.set(on, forKey: Key.enabled)
        if on {
            // Offer everything on this device; the pull that runs first decides whose plan is newer.
            pendingSaves = Set(history.workouts.map(\.id))
            pendingDeletes = []
            planDirty = plans.plan != nil
            changeToken = nil
            Task { await syncNow() }
        } else {
            pendingSyncTask?.cancel()
            pendingSaves = []
            pendingDeletes = []
            planDirty = false
            changeToken = nil
            status = .off
        }
    }

    /// Clears history here and, with sync on, on every device (after picking up anything not seen yet).
    func clearHistory() async {
        if isEnabled { await syncNow() }
        history.deleteAll()
        if isEnabled { await syncNow() }
    }

    private func scheduleSync() {
        pendingSyncTask?.cancel()
        pendingSyncTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    // MARK: Sync

    func syncNow() async {
#if DEBUG
        if ScreenshotMode.isActive { return }
#endif
        guard isEnabled else { return }
        if isSyncing { needsAnotherPass = true; return }
        isSyncing = true
        repeat {
            needsAnotherPass = false
            await syncOnce()
        } while needsAnotherPass && isEnabled
        isSyncing = false
    }

    private func syncOnce() async {
        status = .syncing
        do {
            let account = try await cloud.accountStatus()
            guard account == .available else {
                status = .unavailable(Self.describe(account))
                return
            }
            try await ensureZone()
            let changed = try await pull()
            try await push()
            let now = Date()
            defaults.set(now, forKey: Key.lastSynced)
            status = .synced(now)
            if changed {
                dataRevision += 1
                PlanReminders.reschedule()
            }
        } catch {
            status = .failed(Self.describe(error))
        }
    }

    private func ensureZone() async throws {
        guard !defaults.bool(forKey: Key.zoneReady) else { return }
        _ = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
        defaults.set(true, forKey: Key.zoneReady)
    }

    /// Applies every change since the last token. Returns whether local data changed.
    private func pull() async throws -> Bool {
        var token = changeToken
        var moreComing = true
        var retries = 0
        var incoming: [CompletedWorkout] = []
        var removed = Set<UUID>()
        var newestPlan: CKRecord?
        let decoder = JSONDecoder()

        while moreComing {
            do {
                let (modifications, deletions, newToken, more) = try await database.recordZoneChanges(inZoneWith: zoneID, since: token)
                for (_, modification) in modifications {
                    guard case .success(let change) = modification else { continue }
                    let record = change.record
                    switch record.recordType {
                    case Self.workoutType:
                        if let data = record["payload"] as? Data,
                           let workout = try? decoder.decode(CompletedWorkout.self, from: data) {
                            incoming.append(workout)
                        }
                    case Self.planType where record.recordID.recordName == Self.planRecordName:
                        newestPlan = record
                    default:
                        break
                    }
                }
                for deletion in deletions where deletion.recordType == Self.workoutType {
                    if let id = UUID(uuidString: deletion.recordID.recordName) { removed.insert(id) }
                }
                token = newToken
                moreComing = more
            } catch let error as CKError where retries < 2 && error.code == .changeTokenExpired {
                retries += 1
                token = nil
            } catch let error as CKError where retries < 2 && (error.code == .zoneNotFound || error.code == .userDeletedZone) {
                // The zone is gone (for example iCloud data was reset): make it again and re-offer everything here.
                retries += 1
                defaults.set(false, forKey: Key.zoneReady)
                try await ensureZone()
                token = nil
                pendingSaves = Set(history.workouts.map(\.id))
                planDirty = plans.plan != nil
            }
        }

        var changed = false
        // Something this device still has to upload wins over a deletion from elsewhere.
        removed.subtract(pendingSaves)
        if history.remove(ids: removed) { changed = true }
        if history.merge(incoming.filter { !pendingDeletes.contains($0.id) && !removed.contains($0.id) }) { changed = true }

        if let record = newestPlan {
            let remoteModified = record["modified"] as? Date ?? .distantPast
            if !planDirty || remoteModified > (planModified ?? .distantPast) {
                let remotePlan = (record["payload"] as? Data).flatMap { try? decoder.decode(TrainingPlan.self, from: $0) }?.fittedToRoutines()
                if remotePlan != plans.plan {
                    plans.save(remotePlan, notify: false)
                    changed = true
                }
                planModified = remoteModified
                planDirty = false
            }
        }

        changeToken = token
        return changed
    }

    /// Uploads what this device owes: new workouts, cleared workouts and a changed plan.
    private func push() async throws {
        let encoder = JSONEncoder()
        let byID = Dictionary(history.workouts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Anything no longer here (trimmed or cleared) has nothing to upload.
        pendingSaves = pendingSaves.filter { byID[$0] != nil }

        var records: [CKRecord] = pendingSaves.compactMap { id in
            guard let workout = byID[id], let data = try? encoder.encode(workout) else { return nil }
            let record = CKRecord(recordType: Self.workoutType, recordID: CKRecord.ID(recordName: id.uuidString, zoneID: zoneID))
            record["payload"] = data
            record["date"] = workout.date
            return record
        }
        if planDirty {
            let record = CKRecord(recordType: Self.planType, recordID: CKRecord.ID(recordName: Self.planRecordName, zoneID: zoneID))
            if let plan = plans.plan, let data = try? encoder.encode(plan) {
                record["payload"] = data
            }
            record["modified"] = planModified ?? Date()
            records.append(record)
        }
        let deletions = pendingDeletes.map { CKRecord.ID(recordName: $0.uuidString, zoneID: zoneID) }

        var firstError: Error?
        for start in stride(from: 0, to: max(records.count, deletions.count), by: 200) {
            let saveBatch = Array(records[min(start, records.count)..<min(start + 200, records.count)])
            let deleteBatch = Array(deletions[min(start, deletions.count)..<min(start + 200, deletions.count)])
            let (saveResults, deleteResults) = try await database.modifyRecords(saving: saveBatch, deleting: deleteBatch,
                                                                                 savePolicy: .allKeys, atomically: false)
            for (recordID, result) in saveResults {
                switch result {
                case .success:
                    if recordID.recordName == Self.planRecordName { planDirty = false }
                    else if let id = UUID(uuidString: recordID.recordName) { pendingSaves.remove(id) }
                case .failure(let error):
                    firstError = firstError ?? error
                }
            }
            for (recordID, result) in deleteResults {
                guard let id = UUID(uuidString: recordID.recordName) else { continue }
                switch result {
                case .success:
                    pendingDeletes.remove(id)
                case .failure(let error):
                    // Already gone is as good as deleted.
                    if (error as? CKError)?.code == .unknownItem { pendingDeletes.remove(id) }
                    else { firstError = firstError ?? error }
                }
            }
        }
        if let firstError { throw firstError }
    }

    // MARK: Stored state

    private var pendingSaves: Set<UUID> {
        get { Set((defaults.stringArray(forKey: Key.pendingSaves) ?? []).compactMap(UUID.init(uuidString:))) }
        set { defaults.set(newValue.map(\.uuidString), forKey: Key.pendingSaves) }
    }

    private var pendingDeletes: Set<UUID> {
        get { Set((defaults.stringArray(forKey: Key.pendingDeletes) ?? []).compactMap(UUID.init(uuidString:))) }
        set { defaults.set(newValue.map(\.uuidString), forKey: Key.pendingDeletes) }
    }

    private var planDirty: Bool {
        get { defaults.bool(forKey: Key.planDirty) }
        set { defaults.set(newValue, forKey: Key.planDirty) }
    }

    private var planModified: Date? {
        get { defaults.object(forKey: Key.planModified) as? Date }
        set { defaults.set(newValue, forKey: Key.planModified) }
    }

    private var changeToken: CKServerChangeToken? {
        get {
            guard let data = defaults.data(forKey: Key.changeToken) else { return nil }
            return try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
        }
        set {
            if let newValue, let data = try? NSKeyedArchiver.archivedData(withRootObject: newValue, requiringSecureCoding: true) {
                defaults.set(data, forKey: Key.changeToken)
            } else {
                defaults.removeObject(forKey: Key.changeToken)
            }
        }
    }

    // MARK: Messages

    private static func describe(_ status: CKAccountStatus) -> String {
        switch status {
        case .noAccount: return "Sign in to iCloud in Settings to sync."
        case .restricted: return "iCloud is restricted on this device."
        case .temporarilyUnavailable: return "iCloud is temporarily unavailable. EET will try again later."
        default: return "Couldn't check your iCloud account."
        }
    }

    private static func describe(_ error: Error) -> String {
        guard let error = error as? CKError else { return error.localizedDescription }
        switch error.code {
        case .networkUnavailable, .networkFailure: return "No connection. EET will sync when you're back online."
        case .quotaExceeded: return "Your iCloud storage is full."
        case .notAuthenticated: return "Sign in to iCloud in Settings to sync."
        case .serviceUnavailable, .requestRateLimited, .zoneBusy: return "iCloud is busy. EET will try again later."
        default: return error.localizedDescription
        }
    }
}
