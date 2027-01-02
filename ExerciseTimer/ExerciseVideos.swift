// ExerciseVideos.swift
// Exercise demo videos. They live on Cloudflare (videos.scruggsfam.rocks/resources/*.mp4) and each
// exercise in the shared exercise file names its own (`video`), so a clip recorded for
// WorkoutRandomizer shows up here too, and a new one appears as soon as the file lists it.
//
// Three modes, set in Settings > Videos: stream when shown (the default), keep a copy of every
// video on the device for offline use, or no videos at all.

import FitnessData
import Foundation
import Observation

enum VideoMode: String, CaseIterable, Identifiable {
    case stream
    case download
    case off

    var id: String { rawValue }

    var label: String {
        switch self {
        case .stream: "Stream"
        case .download: "Download"
        case .off: "Off"
        }
    }
}

@MainActor
@Observable
final class ExerciseVideos {
    static let shared = ExerciseVideos()

    private static let modeKey = "videoMode"
    /// Where `/resources/...` paths are served from. The exercise file itself stays on the site.
    nonisolated static let videoHostURL = URL(string: "https://videos.scruggsfam.rocks/")!

    var mode: VideoMode {
        didSet { AppDefaults.store.set(mode.rawValue, forKey: Self.modeKey) }
    }

    /// Download progress while `downloadAll()` runs: (finished, total).
    private(set) var progress: (done: Int, total: Int)?
    /// How many of the file's videos are on this device.
    private(set) var downloadedCount = 0
    /// Bytes the downloaded videos take up.
    private(set) var downloadedBytes: Int64 = 0

    @ObservationIgnored private var downloadTask: Task<Void, Never>?

    private init() {
        mode = VideoMode(rawValue: AppDefaults.store.string(forKey: Self.modeKey) ?? "") ?? .stream
        refreshDownloadedStats()
    }

    // MARK: - Which video, and from where

    /// The address to play for an exercise: the downloaded copy when there is one, otherwise the
    /// site. Nil when videos are off or the exercise has none.
    func playableURL(for entry: ExerciseEntry?) -> URL? {
        guard mode != .off, let path = entry?.video, let remote = Self.remoteURL(for: path) else { return nil }
        let local = Self.localURL(for: path)
        return FileManager.default.fileExists(atPath: local.path) ? local : remote
    }

    /// The video for a routine's exercise, matched through `ExerciseDatabase`.
    func playableURL(for exercise: Exercise) -> URL? {
        playableURL(for: ExerciseDatabase.shared.entry(for: exercise))
    }

    nonisolated static func remoteURL(for path: String) -> URL? {
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed, relativeTo: videoHostURL)?.absoluteURL
    }

    nonisolated static var cacheFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ExerciseVideos", isDirectory: true)
    }

    /// Videos are kept by their file name, so the same clip used by two exercises is stored once.
    nonisolated static func localURL(for path: String) -> URL {
        cacheFolder.appendingPathComponent((path as NSString).lastPathComponent)
    }

    /// Every video path the exercise file lists for this app.
    private var allPaths: [String] {
        let entries = ExerciseDatabase.shared.library?.exercises(for: .exerciseTimer) ?? []
        return Array(Set(entries.compactMap(\.video))).sorted()
    }

    var totalCount: Int { allPaths.count }
    var isDownloading: Bool { progress != nil }

    // MARK: - Download for offline

    /// Downloads every video that isn't on the device yet, four at a time.
    func downloadAll() {
        guard downloadTask == nil else { return }
        let missing = allPaths.filter { !FileManager.default.fileExists(atPath: Self.localURL(for: $0).path) }
        guard !missing.isEmpty else { return }
        progress = (0, missing.count)
        downloadTask = Task { [self] in
            try? FileManager.default.createDirectory(at: Self.cacheFolder, withIntermediateDirectories: true)
            await withTaskGroup(of: Void.self) { group in
                var queue = missing[...]
                for _ in 0..<4 {
                    if let path = queue.popFirst() { group.addTask { await Self.download(path) } }
                }
                while await group.next() != nil {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    if let current = progress { progress = (current.done + 1, current.total) }
                    if let path = queue.popFirst() { group.addTask { await Self.download(path) } }
                }
            }
            progress = nil
            downloadTask = nil
            refreshDownloadedStats()
        }
    }

    func cancelDownloads() {
        downloadTask?.cancel()
    }

    /// Removes every downloaded video. They stream again until downloaded again.
    func removeDownloads() {
        cancelDownloads()
        try? FileManager.default.removeItem(at: Self.cacheFolder)
        refreshDownloadedStats()
    }

    /// One file: downloaded to a temporary file, then moved into place, so a cut-off download
    /// never leaves a broken video behind. A failure is skipped; it streams instead.
    private nonisolated static func download(_ path: String) async {
        guard let remote = remoteURL(for: path) else { return }
        do {
            let (temp, response) = try await URLSession.shared.download(from: remote)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                try? FileManager.default.removeItem(at: temp)
                return
            }
            let destination = localURL(for: path)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: temp, to: destination)
        } catch {
            print("ExerciseVideos: couldn't download \(path): \(error.localizedDescription)")
        }
    }

    func refreshDownloadedStats() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.cacheFolder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let videos = files.filter { $0.pathExtension.lowercased() == "mp4" }
        downloadedCount = videos.count
        downloadedBytes = videos.reduce(0) { sum, url in
            sum + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }
}
