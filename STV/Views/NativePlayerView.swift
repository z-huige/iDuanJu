import SwiftUI
import AVFoundation
import AVKit

/// Long-form video in Apple's own player UI (`AVPlayerViewController`), presented modally
/// full-screen: native scrubber, speed, PiP and AirPlay, and the system close button top-left —
/// none of the custom chrome/gesture stack, and no home-grown back button to overlap native
/// controls. The `AVPlayer` is the coordinator's existing one, so source resolution, the
/// loopback proxy/pre-buffer, failover and history saving all keep working exactly as before —
/// only the controls change.
struct NativePlayerView: UIViewControllerRepresentable {
    let player: AVPlayer
    var onPiPChange: (Bool) -> Void = { _ in }
    /// The native full-screen presentation is ending (system close button, or PiP taking over).
    var onEndFullScreen: () -> Void = {}
    /// User tapped the PiP window to come back; call the handler once re-presented.
    var onRestorePiP: (@escaping (Bool) -> Void) -> Void = { $0(false) }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPiPChange: onPiPChange, onEndFullScreen: onEndFullScreen, onRestorePiP: onRestorePiP)
    }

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
        context.coordinator.onEndFullScreen = onEndFullScreen
        context.coordinator.onRestorePiP = onRestorePiP
    }

    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: Coordinator) {
        // Detach so the native layer stops rendering; playback state stays with the coordinator,
        // whose teardown (page exit) pauses/saves as usual.
        vc.player = nil
    }

    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        var onPiPChange: (Bool) -> Void
        var onEndFullScreen: () -> Void
        var onRestorePiP: (@escaping (Bool) -> Void) -> Void
        init(onPiPChange: @escaping (Bool) -> Void,
             onEndFullScreen: @escaping () -> Void,
             onRestorePiP: @escaping (@escaping (Bool) -> Void) -> Void) {
            self.onPiPChange = onPiPChange
            self.onEndFullScreen = onEndFullScreen
            self.onRestorePiP = onRestorePiP
        }

        func playerViewControllerWillEndFullScreenPresentation(_ playerViewController: AVPlayerViewController) {
            onEndFullScreen()
        }

        func playerViewController(_ playerViewController: AVPlayerViewController,
                                  restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
            onRestorePiP(completionHandler)
        }

        func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
            onPiPChange(true)
        }

        func playerViewControllerWillStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
            onPiPChange(false)
        }
    }
}
