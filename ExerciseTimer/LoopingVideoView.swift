import AVFoundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A muted, looping exercise clip with no playback controls, for the Library and the workout
/// screen. It keeps playing the same clip when the view updates, and switches cleanly when the
/// URL changes. Muted, so it never interrupts the person's music.
struct LoopingVideoView: View {
    let url: URL
    var gravity: AVLayerVideoGravity = .resizeAspect

#if DEBUG
    /// Screenshot captures wait for "video.playing", set once the clip has played past its first
    /// frame, so a capture never shows a black or loading video.
    @State private var playing = false
#endif

    var body: some View {
#if DEBUG
        LoopingPlayerRepresentable(url: url, gravity: gravity, onPlaying: { playing = true })
            .accessibilityLabel("Exercise demonstration video")
            .overlay(alignment: .topLeading) {
                // A tiny marker of its own: an identifier on the player view itself isn't
                // always visible to UI tests.
                if playing {
                    Color.clear.frame(width: 2, height: 2)
                        .accessibilityElement()
                        .accessibilityLabel("video playing")
                        .captureID("video.playing")
                        .allowsHitTesting(false)
                }
            }
#else
        LoopingPlayerRepresentable(url: url, gravity: gravity)
            .accessibilityLabel("Exercise demonstration video")
#endif
    }
}

/// Owns the queue player and its looper, so the loop is seamless.
final class LoopingPlayer {
    let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private(set) var url: URL?
#if DEBUG
    /// Called once, on the main queue, when the current clip has played past its first frame.
    var onPlaying: (() -> Void)?
    private var timeObserver: Any?
#endif

    init() {
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
    }

    func load(_ newURL: URL) {
        guard newURL != url else { return }
        url = newURL
        player.removeAllItems()
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: newURL))
        player.play()
#if DEBUG
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if onPlaying != nil {
            timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
                                                          queue: .main) { [weak self] time in
                MainActor.assumeIsolated {   // the observer runs on the main queue
                    guard let self, time.seconds > 0.5, let callback = self.onPlaying else { return }
                    self.onPlaying = nil
                    callback()
                }
            }
        }
#endif
    }

    func stop() {
#if DEBUG
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
#endif
        player.pause()
        looper = nil
        player.removeAllItems()
        url = nil
    }
}

#if canImport(UIKit)
private struct LoopingPlayerRepresentable: UIViewRepresentable {
    let url: URL
    let gravity: AVLayerVideoGravity
#if DEBUG
    var onPlaying: (() -> Void)? = nil
#endif

    func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        view.playerLayer.player = view.looping.player
        view.playerLayer.videoGravity = gravity
#if DEBUG
        view.looping.onPlaying = onPlaying
#endif
        view.looping.load(url)
        return view
    }

    func updateUIView(_ view: PlayerLayerUIView, context: Context) {
        view.playerLayer.videoGravity = gravity
        view.looping.load(url)
    }

    static func dismantleUIView(_ view: PlayerLayerUIView, coordinator: ()) {
        view.looping.stop()
    }
}

final class PlayerLayerUIView: UIView {
    let looping = LoopingPlayer()
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

#elseif canImport(AppKit)
private struct LoopingPlayerRepresentable: NSViewRepresentable {
    let url: URL
    let gravity: AVLayerVideoGravity
#if DEBUG
    var onPlaying: (() -> Void)? = nil
#endif

    func makeNSView(context: Context) -> PlayerLayerNSView {
        let view = PlayerLayerNSView()
        view.playerLayer.player = view.looping.player
        view.playerLayer.videoGravity = gravity
#if DEBUG
        view.looping.onPlaying = onPlaying
#endif
        view.looping.load(url)
        return view
    }

    func updateNSView(_ view: PlayerLayerNSView, context: Context) {
        view.playerLayer.videoGravity = gravity
        view.looping.load(url)
    }

    static func dismantleNSView(_ view: PlayerLayerNSView, coordinator: ()) {
        view.looping.stop()
    }
}

final class PlayerLayerNSView: NSView {
    let looping = LoopingPlayer()
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        playerLayer.frame = bounds
    }
}
#endif
