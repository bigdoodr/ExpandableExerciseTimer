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

    var body: some View {
        LoopingPlayerRepresentable(url: url, gravity: gravity)
            .accessibilityLabel("Exercise demonstration video")
    }
}

/// Owns the queue player and its looper, so the loop is seamless.
final class LoopingPlayer {
    let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private(set) var url: URL?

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
    }

    func stop() {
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

    func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        view.playerLayer.player = view.looping.player
        view.playerLayer.videoGravity = gravity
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

    func makeNSView(context: Context) -> PlayerLayerNSView {
        let view = PlayerLayerNSView()
        view.playerLayer.player = view.looping.player
        view.playerLayer.videoGravity = gravity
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
