import AVKit
import Combine
import SwiftUI

// The window owns playback. Full-screen transitions can detach the view temporarily.
@MainActor
final class VideoPlayback {
    let player = AVPlayer()
    private var observers = Set<AnyCancellable>()

    init(url: URL, onFailure: @escaping @MainActor () -> Void) {
        let item = AVPlayerItem(url: url)
        let failed = NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
            .map { _ in () }
        item.publisher(for: \.status)
            .filter { $0 == .failed }
            .map { _ in () }
            .merge(with: failed)
            .receive(on: DispatchQueue.main)
            .first()
            .sink { _ in onFailure() }
            .store(in: &observers)
        player.replaceCurrentItem(with: item)
        player.play()
    }

    func togglePause() {
        if player.timeControlStatus == .paused {
            if let item = player.currentItem, item.duration.isNumeric, item.currentTime() >= item.duration {
                player.seek(to: .zero)
            }
            player.play()
        } else {
            player.pause()
        }
    }

    func stop() {
        observers.removeAll()
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}

struct VideoPlayerView: NSViewRepresentable {
    let playback: VideoPlayback

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.videoGravity = .resizeAspect
        view.showsFullScreenToggleButton = false
        view.allowsPictureInPicturePlayback = false
        return view
    }

    // Report only the available viewport, regardless of the movie's native dimensions.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AVPlayerView, context: Context) -> CGSize? {
        let size = proposal.replacingUnspecifiedDimensions(by: .zero)
        return size.width.isFinite && size.height.isFinite ? size : nil
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== playback.player { view.player = playback.player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player = nil
    }
}
