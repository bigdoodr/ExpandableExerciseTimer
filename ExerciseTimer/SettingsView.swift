import SwiftUI

/// App-wide preferences, opened as a sheet from the gear on the Exercises and Timers tabs.
struct SettingsView: View {
#if canImport(UIKit)
    @AppStorage("keepScreenAwake", store: AppDefaults.store) private var keepScreenAwake = false
    @AppStorage("enableBackgroundAudio", store: AppDefaults.store) private var enableBackgroundAudio = false
#endif
    /// Called when the person taps "View Onboarding Guide". The guide opens once this sheet closes.
    var onShowOnboarding: () -> Void = {}
    /// Forwarded to `HeartRateZonesView` so a manual-zone edit can re-push the exercise list (and
    /// the now-updated zone settings it's bundled with) to the watch.
    var onZoneSettingsChanged: () -> Void = {}
    @State private var showClearHistoryConfirm = false
    @State private var historyCount = WorkoutHistoryStore.shared.workouts.count
    @Environment(\.dismiss) private var dismiss
    @Bindable private var videos = ExerciseVideos.shared
    private let sync = CloudSync.shared
    @AppStorage(PlanReminders.enabledKey, store: AppDefaults.store) private var planRemindersOn = false
    @AppStorage(PlanReminders.timeKey, store: AppDefaults.store) private var planReminderMinutes = PlanReminders.defaultMinutes
    @State private var notificationsDenied = false

    var body: some View {
        NavigationStack {
            Form {
#if !os(macOS)
                // Mac has no Health data, so heart rate zones don't apply there.
                Section {
                    NavigationLink {
                        HeartRateZonesView(onSettingsChanged: onZoneSettingsChanged)
                    } label: {
                        HStack {
                            Image(systemName: "heart.fill")
                            Text("Heart Rate Zones")
                        }
                    }
                }
#endif
                videoSection

                remindersSection

                iCloudSection

                Section {
                    NavigationLink {
                        CustomExercisesView()
                    } label: {
                        HStack {
                            Image(systemName: "person.crop.circle")
                            Text("My Exercises")
                        }
                    }
                }
#if canImport(UIKit)
                Section(footer: Text("Prevents the display from sleeping while a session is active. This does not keep the app running in the background.")) {
                    Toggle(isOn: $keepScreenAwake) {
                        HStack {
                            Image(systemName: keepScreenAwake ? "moon.zzz.fill" : "moon.zzz")
                            Text("Keep Screen Awake")
                        }
                    }
                    .toggleStyle(.switch)
                }

                Section(footer: Text("Keeps a low-level audio session active so timers and sounds continue while the screen is locked or the app is backgrounded. May increase battery usage.")) {
                    Toggle(isOn: $enableBackgroundAudio) {
                        HStack {
                            Image(systemName: enableBackgroundAudio ? "speaker.wave.2.fill" : "speaker.slash")
                            Text("Background Audio")
                        }
                    }
                    .toggleStyle(.switch)
                }
#endif
                Section(footer: Text(sync.isEnabled
                                     ? "Logged sets power \"Last time\" and progression suggestions. Synced with iCloud."
                                     : "Logged sets power \"Last time\" and progression suggestions. Stored only on this device.")) {
                    NavigationLink {
                        WorkoutHistoryView(onDelete: { historyCount = WorkoutHistoryStore.shared.workouts.count })
                    } label: {
                        LabeledContent("Workout History", value: "\(historyCount) logged")
                    }
                    Button("Clear Workout History", role: .destructive) { showClearHistoryConfirm = true }
                        .disabled(historyCount == 0)
                }
                .confirmationDialog("Clear all logged workouts?", isPresented: $showClearHistoryConfirm, titleVisibility: .visible) {
                    Button("Clear History", role: .destructive) {
                        historyCount = 0
                        Task {
                            await sync.clearHistory()
                            historyCount = WorkoutHistoryStore.shared.workouts.count
                        }
                    }
                } message: {
                    Text(sync.isEnabled
                         ? "This removes every logged set on all your devices that sync with iCloud. Saved routines aren't affected. This can't be undone."
                         : "This removes every logged set. Saved routines aren't affected. This can't be undone.")
                }
                .onAppear { historyCount = WorkoutHistoryStore.shared.workouts.count }
                .onChange(of: sync.dataRevision) { _, _ in historyCount = WorkoutHistoryStore.shared.workouts.count }

                Section {
                    Button {
                        onShowOnboarding()
                    } label: {
                        HStack {
                            Image(systemName: "questionmark.circle")
                            Text("View Onboarding Guide")
                        }
                    }
                }
            }
            .groupedFormOnMac()
            .navigationTitle("Settings")
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .macSheetSize(minWidth: 520, minHeight: 600)
    }

    // MARK: Plan-day reminders

    private var remindersFooter: String {
        if notificationsDenied {
#if os(macOS)
            return "Notifications are off for this app. Turn them on in System Settings > Notifications to get Plan reminders."
#else
            return "Notifications are off for this app. Turn them on in Settings > Notifications to get Plan reminders."
#endif
        }
        return "While a plan is active, you get a notification on each day it has a workout, naming the one that's up next. Days you've already trained are skipped."
    }

    private var planRemindersBinding: Binding<Bool> {
        Binding {
            planRemindersOn
        } set: { on in
            guard on else {
                planRemindersOn = false
                PlanReminders.reschedule()
                return
            }
            Task {
                let granted = await PlanReminders.requestPermission()
                notificationsDenied = !granted
                planRemindersOn = granted
                PlanReminders.reschedule()
            }
        }
    }

    private var reminderTimeBinding: Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: planReminderMinutes / 60, minute: planReminderMinutes % 60,
                                  second: 0, of: Date()) ?? Date()
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            planReminderMinutes = (parts.hour ?? 8) * 60 + (parts.minute ?? 0)
            PlanReminders.reschedule()
        }
    }

    @ViewBuilder
    private var remindersSection: some View {
        Section {
            Toggle(isOn: planRemindersBinding) {
                HStack {
                    Image(systemName: planRemindersOn ? "bell.badge.fill" : "bell")
                    Text("Plan Day Reminders")
                }
            }
            .toggleStyle(.switch)
            if planRemindersOn {
                DatePicker("Remind Me At", selection: reminderTimeBinding, displayedComponents: .hourAndMinute)
            }
        } header: {
            Text("Reminders")
        } footer: {
            Text(remindersFooter)
        }
        .task { notificationsDenied = await PlanReminders.isDenied() }
    }

    // MARK: iCloud

    private var syncStatusText: String {
        switch sync.status {
        case .off: return "Off"
        case .syncing: return "Syncing…"
        case .synced(let date): return "Synced " + date.formatted(.relative(presentation: .named))
        case .unavailable(let message), .failed(let message): return message
        }
    }

    @ViewBuilder
    private var iCloudSection: some View {
        Section {
            Toggle(isOn: Binding(get: { sync.isEnabled }, set: { sync.setEnabled($0) })) {
                HStack {
                    Image(systemName: sync.isEnabled ? "icloud.fill" : "icloud")
                    Text("Sync with iCloud")
                }
            }
            .toggleStyle(.switch)
            if sync.isEnabled {
                LabeledContent("Status") {
                    Text(syncStatusText).multilineTextAlignment(.trailing)
                }
                Button("Sync Now") { Task { await sync.syncNow() } }
                    .disabled(sync.status == .syncing)
            }
        } header: {
            Text("iCloud")
        } footer: {
            Text("Keeps your logged workouts and your Plan the same on every iPhone, iPad and Mac signed in to your Apple Account, so you pick up where you left off. Saved in your own iCloud; the developer can't see it.")
        }
    }

    private var videoFooter: String {
        switch videos.mode {
        case .stream: "Exercise videos play from the internet when you open them."
        case .download: "Keeps a copy of every exercise video on this device, so they play without a connection."
        case .off: "No exercise videos in the Library or during workouts."
        }
    }

    @ViewBuilder
    private var videoSection: some View {
        Section {
            Picker(selection: $videos.mode) {
                ForEach(VideoMode.allCases) { Text($0.label).tag($0) }
            } label: {
                HStack {
                    Image(systemName: "play.rectangle")
                    Text("Videos")
                }
            }
            if videos.mode == .download {
                if let progress = videos.progress {
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))) {
                        Text("Downloading \(progress.done) of \(progress.total)")
                    }
                    Button("Stop Downloading", role: .cancel) { videos.cancelDownloads() }
                } else if videos.downloadedCount < videos.totalCount {
                    Button("Download \(videos.totalCount - videos.downloadedCount) Videos") { videos.downloadAll() }
                } else {
                    LabeledContent("Downloaded", value: "All \(videos.totalCount) videos")
                }
            }
            if videos.downloadedCount > 0 && videos.progress == nil {
                LabeledContent("On This Device", value: ByteCountFormatter.string(fromByteCount: videos.downloadedBytes, countStyle: .file))
                Button("Remove Downloaded Videos", role: .destructive) { videos.removeDownloads() }
            }
        } header: {
            Text("Videos")
        } footer: {
            Text(videoFooter)
        }
        .onAppear { videos.refreshDownloadedStats() }
    }
}
