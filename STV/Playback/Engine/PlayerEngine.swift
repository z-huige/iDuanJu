import AVFoundation
import AVKit
import UIKit
import VideoToolbox

/// The app plays everything with the system player (AVPlayer) only. This is the pre-load check for
/// containers and codecs AVFoundation cannot decode cleanly on iOS, so the player can say so with a
/// toast instead of spinning into a load timeout.
enum SystemPlayerSupport {
    /// True when stream metadata indicates a 4K / 2160p class asset.
    static func isHighResolution4K(_ stream: HGStream?) -> Bool {
        guard let stream else { return false }
        if let w = stream.width, w >= 3200 { return true }
        if let h = stream.height, h >= 2000 { return true }
        let q = (stream.quality ?? "").lowercased()
        return q.contains("4k") || q.contains("2160") || q.contains("uhd")
    }

    /// Approximate vertical resolution score used to prefer graceful quality downgrade (e.g. 4K -> 1080P -> 720P).
    static func resolutionRank(_ stream: HGStream?) -> Int {
        guard let stream else { return 0 }
        if let w = stream.width, let h = stream.height, w > 0, h > 0 {
            return min(w, h)
        }
        let q = (stream.quality ?? "").lowercased()
        if q.contains("4k") || q.contains("2160") || q.contains("uhd") { return 2160 }
        if q.contains("2k") || q.contains("1440") { return 1440 }
        if q.contains("1080") || q.contains("蓝光") || q.contains("原画") { return 1080 }
        if q.contains("720") || q.contains("超清") { return 720 }
        if q.contains("480") || q.contains("高清") { return 480 }
        if q.contains("360") || q.contains("标清") { return 360 }
        return 0
    }

    /// Display name of the format the system player cannot play, or nil when it can.
    /// An empty string means "unsupported, but the exact format is unknown" (toast without a name).
    static func unsupportedFormatName(_ stream: HGStream?, container: MediaContainer) -> String? {
        if container == .dash { return "DASH" }
        if container == .unsupported { return containerName(stream) }
        guard let stream else { return nil }
        if let rawCodec = stream.codec?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !rawCodec.isEmpty {
            let unsupportedVideo: [(String, String)] = [
                ("vp09", "VP9"), ("vp9", "VP9"), ("vp8", "VP8"), ("vc-1", "VC-1"), ("vc1", "VC-1"),
                ("wmv", "WMV"), ("mpeg1", "MPEG-1"), ("mpeg2", "MPEG-2"), ("xvid", "Xvid"),
                ("divx", "DivX"), ("theora", "Theora"), ("h263", "H.263"), ("rv40", "RMVB"), ("rmvb", "RMVB"),
            ]
            if let hit = unsupportedVideo.first(where: { rawCodec.contains($0.0) }) { return hit.1 }
            if rawCodec.contains("dvhe.07") || rawCodec.contains("dvh1.07")
                || (rawCodec.contains("dolby") && rawCodec.contains("7"))
                || (rawCodec.contains("dv") && rawCodec.contains("p7")) {
                return "杜比视界 P7"
            }
            if rawCodec == "av1" || rawCodec.contains("av01") {
                if container == .hls || !VTIsHardwareDecodeSupported(0x61763031) { return "AV1" }
            }
            if isHighResolution4K(stream), (rawCodec.contains("hdr10+") || rawCodec.contains("dovi") || rawCodec.contains("dolby")) {
                return rawCodec.contains("hdr10+") ? "HDR10+" : "杜比视界"
            }
        }
        if let rawAudio = stream.audio?.codec?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !rawAudio.isEmpty {
            let unsupportedAudio: [(String, String)] = [
                ("truehd", "TrueHD"), ("dts", "DTS"), ("dca", "DTS"), ("mlp", "TrueHD"),
                ("vorbis", "Vorbis"), ("wma", "WMA"), ("ape", "APE"),
            ]
            if let hit = unsupportedAudio.first(where: { rawAudio.contains($0.0) }) { return hit.1 }
        }
        return nil
    }

    /// Best-effort container name from the stream's format hint, for the toast.
    private static func containerName(_ stream: HGStream?) -> String {
        let f = (stream?.format ?? "").lowercased()
        let known: [(String, String)] = [
            ("matroska", "MKV"), ("mkv", "MKV"), ("flv", "FLV"), ("webm", "WebM"),
            ("mp2t", "TS"), ("mpegts", "TS"), ("x-msvideo", "AVI"), ("avi", "AVI"),
            ("x-ms-wmv", "WMV"), ("wmv", "WMV"), ("rmvb", "RMVB"), ("rtmp", "RTMP"), ("rtsp", "RTSP"),
        ]
        if let hit = known.first(where: { f.contains($0.0) }) { return hit.1 }
        let plain = f.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        if !plain.isEmpty, !plain.contains("/"), plain.count <= 8 { return plain.uppercased() }
        return ""
    }
}

/// One audio / subtitle track, from an `AVMediaSelectionOption`.
struct MediaTrack: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    var language: String? = nil

    /// "中文 · AAC 2.0" style title from the pieces an engine knows.
    static func title(name: String, language: String?, codec: String?, channels: Int, index: Int) -> String {
        var parts: [String] = []
        let code = language?.lowercased() ?? ""
        let lang = ["", "und", "unk", "mis", "zxx", "mul"].contains(code) ? nil : Locale.current.localizedString(forLanguageCode: code)
        // Demuxer placeholder names ("UND (aac)", "eng (ac3)") add nothing over language + codec.
        let synthesized = name.range(of: #"^[A-Za-z]{2,3} \([^)]*\)$"#, options: .regularExpression) != nil
        let name = synthesized ? "" : name
        if !name.isEmpty { parts.append(name) } else if let lang { parts.append(lang) } else { parts.append("轨道 \(index + 1)") }
        if let lang, !name.isEmpty, !name.contains(lang) { parts.append(lang) }
        if let codec, !codec.isEmpty { parts.append(codec.uppercased() + (channels > 0 ? " " + PlayerTech.channelLabel(channels) : "")) }
        return parts.isEmpty ? "轨道 \(index + 1)" : parts.joined(separator: " · ")
    }
}

/// The playback core behind `PlaybackCoordinator` (the system player; a protocol so tests can
/// substitute a fake). Main-actor, drives one video surface the coordinator mounts and polls.
@MainActor protocol PlayerEngine: AnyObject {
    /// Called after `load` returned when the item fails later (never for a superseded load).
    var onFailed: ((Error?) -> Void)? { get set }
    var onEnded: (() -> Void)? { get set }
    /// Called when the engine seamlessly auto-advances to the pre-queued next episode (passes the episode index).
    var onSeamlessAdvance: ((Int) -> Void)? { get set }
    /// Explicit transport requests from native or software PiP controls.
    var onPlaybackRequested: ((Bool) -> Void)? { get set }
    var surface: UIView { get }

    /// Mount the source paused at `start`. Throws when it cannot be opened (the coordinator falls back).
    func load(_ src: PlaybackCoordinator.Source, stream: HGStream?, start: Double?, title: String) async throws
    /// Pre-queues the next episode for gapless transition without interrupting current playback.
    @discardableResult func enqueueNext(_ src: PlaybackCoordinator.Source, stream: HGStream?, index: Int, title: String) -> Bool
    /// Removes any pre-queued next episode without interrupting current playback.
    func clearQueuedNext()
    /// Advances immediately to the pre-queued next episode (used when user manually swipes to an already-queued `i+1`).
    @discardableResult func advanceToQueuedNext(expectedIndex: Int) -> Bool
    func play(rate: Double)
    func pause()
    func setRate(_ rate: Double)
    func seek(to seconds: Double) async
    /// Drop the current item (leaving the player / reopening).
    func stop()

    var currentTime: Double { get }
    var duration: Double { get }
    var bufferedUntil: Double { get }
    var presentationSize: CGSize { get }
    /// True once the current item has actually started rendering/advancing playback (not merely parsed duration/metadata).
    var hasRenderedFrame: Bool { get }
    /// True when a video source opened and began advancing audio, yet dropped or lacks a decodable video track (e.g. HEVC in MPEG-TS HLS on AVPlayer).
    var droppedVideoTrack: Bool { get }
    /// False when an active inline video playback session loses its rendered surface / video track mid-playback (black screen with audio running).
    var isVideoSurfaceHealthy: Bool { get }
    /// Attempts a seamless in-place video surface/output recovery (re-attaching the AVPlayerLayer) without reloading the episode.
    func recoverVideoSurface()
    var isWaiting: Bool { get }
    var isSeeking: Bool { get }
    var isPaused: Bool { get }
    var muted: Bool { get set }
    var maxRate: Double { get }
    var fill: Bool { get set }

    var audioTracks: [MediaTrack] { get }
    var selectedAudio: Int? { get }
    var subtitleTracks: [MediaTrack] { get }
    var selectedSubtitle: Int? { get }
    func selectAudio(_ id: Int)
    func selectSubtitle(_ id: Int?)
    /// Cue text the host draws (nil when nothing is selected or the platform renders the subtitles).
    var subtitleText: String? { get }

    func tech(stream: HGStream?) async -> PlayerTech
    /// The AVPlayer playing right now, if any (Now Playing session).
    var avPlayer: AVPlayer? { get }
    /// PiP controller for the current picture route; `pipIdentity` changes when it must be rebuilt.
    var pipIdentity: ObjectIdentifier? { get }
    func makePiPController() -> AVPictureInPictureController?
    func setPiPActive(_ active: Bool)
    /// Short route note for the tech strip.
    var routeLabel: String { get }
    /// Audio-only background playback mode (detach video layer / disable video track while backgrounded, #123).
    func setBackgroundAudioOnly(_ enabled: Bool)
}

extension PlayerEngine {
    var onSeamlessAdvance: ((Int) -> Void)? {
        get { nil }
        set {}
    }
    @discardableResult func enqueueNext(_ src: PlaybackCoordinator.Source, stream: HGStream?, index: Int, title: String) -> Bool { false }
    func clearQueuedNext() {}
    @discardableResult func advanceToQueuedNext(expectedIndex: Int) -> Bool { false }
    var hasRenderedFrame: Bool { !isWaiting && !isPaused && presentationSize.width > 0 }
    var droppedVideoTrack: Bool { false }
    var isVideoSurfaceHealthy: Bool { true }
    var isSeeking: Bool { false }
    func recoverVideoSurface() {}
    func setBackgroundAudioOnly(_ enabled: Bool) {}
}
