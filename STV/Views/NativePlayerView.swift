import SwiftUI
import AVFoundation
import AVKit

/// Long-form video in Apple's own player UI (`AVPlayerViewController`): native scrubber, speed,
/// PiP and AirPlay, none of the custom chrome/gesture stack. The `AVPlayer` is the coordinator's
/// existing one, so source resolution, the loopback proxy/pre-buffer, failover and history saving
/// all keep working exactly as before — only the controls change.
struct NativePlayerView: UIViewControllerRepresentable {
    let player: AVPlayer
    var onPiPChange: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(onPiPChange: onPiPChange) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = true
        vc.videoGravity = .resizeAspect
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        // The coordinator publishes Now Playing itself (title/episode/artwork); don't let AVKit
        // overwrite it with the bare item metadata.
        vc.updatesNowPlayingInfoCenter = false
        vc.delegate = context.coordinator
        vc.view.backgroundColor = .black
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== player { vc.player = player }
        context.coordinator.onPiPChange = onPiPChange
    }

    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: Coordinator) {
        // Detach so the native layer stops rendering; playback state stays with the coordinator,
        // whose teardown (page exit) pauses/saves as usual.
        vc.player = nil
    }

    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        var onPiPChange: (Bool) -> Void
        init(onPiPChange: @escaping (Bool) -> Void) { self.onPiPChange = onPiPChange }

        func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
            onPiPChange(true)
        }

        func playerViewControllerWillStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
            onPiPChange(false)
        }
    }
}
