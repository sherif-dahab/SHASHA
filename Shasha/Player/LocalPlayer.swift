import Foundation
import UIKit
import AVFoundation
import MediaPlayer
import MobileVLCKit

struct Track: Identifiable, Hashable {
    let id: Int32
    let name: String
}

/// Plays a file on the phone with VLCKit (MKV, AVI, embedded subtitles, Arabic SRT…).
/// Owned by AppModel so playback continues while minimized or in the background.
@MainActor
final class LocalPlayer: ObservableObject {
    let item: MediaItem

    /// The single view VLC draws into. It is moved between the full-screen player and the mini player.
    let videoView: UIView = {
        let v = UIView()
        v.backgroundColor = .black
        v.isUserInteractionEnabled = false
        return v
    }()

    @Published var isPlaying = false
    @Published var time: Double = 0
    @Published var duration: Double = 0
    @Published var subtitleTracks: [Track] = []
    @Published var audioTracks: [Track] = []
    @Published var currentSubtitle: Int32 = -1
    @Published var currentAudio: Int32 = -1
    @Published var ended = false
    var onEnded: (() -> Void)?

    private let vlc: VLCMediaPlayer
    private var timer: Timer?
    private var started = false
    private var closed = false
    private var savedVideoTrack: Int32?

    init(item: MediaItem, startAt: Double) {
        self.item = item
        // Many Arabic .srt files are Windows-1256; VLC still prefers UTF-8 when the file is UTF-8.
        vlc = VLCMediaPlayer(options: ["--subsdec-encoding=Windows-1256"])
        let media = VLCMedia(url: item.url)
        if let sub = item.subtitle { media.addOption(":sub-file=\(sub.path)") }
        if startAt > 1 { media.addOption(":start-time=\(Int(startAt))") }
        vlc.media = media
        vlc.drawable = videoView
    }

    func start() {
        guard !started, !closed else { return }
        started = true
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        setupRemoteCommands()
        play()
    }

    func play() {
        guard !closed else { return }
        vlc.play()
        isPlaying = true
        startTimer()
    }

    func pause() {
        vlc.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func toggle() { vlc.isPlaying ? pause() : play() }

    func seek(to seconds: Double) {
        let s = max(0, duration > 0 ? min(seconds, duration - 1) : seconds)
        vlc.time = VLCTime(int: Int32(s * 1000))
        time = s
        updateNowPlaying()
    }

    func skip(_ delta: Double) { seek(to: time + delta) }

    func setSubtitle(_ id: Int32) {
        vlc.currentVideoSubTitleIndex = id
        currentSubtitle = id
    }

    func setAudio(_ id: Int32) {
        vlc.currentAudioTrackIndex = id
        currentAudio = id
    }

    /// iOS does not allow drawing video in the background; keep the sound going without the picture.
    func enterBackground() {
        guard !closed, savedVideoTrack == nil else { return }
        savedVideoTrack = vlc.currentVideoTrackIndex
        vlc.currentVideoTrackIndex = -1
    }

    func enterForeground() {
        guard !closed, let t = savedVideoTrack else { return }
        savedVideoTrack = nil
        vlc.currentVideoTrackIndex = t
    }

    func close() {
        guard !closed else { return }
        closed = true
        timer?.invalidate()
        timer = nil
        ResumeStore.save(item, time: time, duration: duration)
        vlc.stop()
        vlc.drawable = nil
        videoView.removeFromSuperview()
        teardownRemoteCommands()
    }

    // MARK: - Polling

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard !closed else { return }
        isPlaying = vlc.isPlaying
        let t = Double(vlc.time.intValue) / 1000
        if t > 0 { time = t }
        if let len = vlc.media?.length.intValue, len > 0 { duration = Double(len) / 1000 }

        let subs = Self.tracks(names: vlc.videoSubTitlesNames, ids: vlc.videoSubTitlesIndexes)
        if subs != subtitleTracks { subtitleTracks = subs }
        let auds = Self.tracks(names: vlc.audioTrackNames, ids: vlc.audioTrackIndexes)
        if auds != audioTracks { audioTracks = auds }
        currentSubtitle = vlc.currentVideoSubTitleIndex
        currentAudio = vlc.currentAudioTrackIndex
        updateNowPlaying()

        if !ended, vlc.state == .ended || (vlc.state == .stopped && duration > 0 && time >= duration - 2) {
            ended = true
            onEnded?()
        }
    }

    private static func tracks(names: [Any]?, ids: [Any]?) -> [Track] {
        let n = (names ?? []).map { "\($0)" }
        let i = (ids ?? []).compactMap { ($0 as? NSNumber)?.int32Value }
        return zip(i, n).map { id, name in
            Track(id: id, name: id < 0 ? "إيقاف" : name)
        }
    }

    // MARK: - Lock screen / Control Center

    private var remoteCommands: [MPRemoteCommand] {
        let c = MPRemoteCommandCenter.shared()
        return [c.playCommand, c.pauseCommand, c.togglePlayPauseCommand,
                c.skipForwardCommand, c.skipBackwardCommand, c.changePlaybackPositionCommand]
    }

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        teardownRemoteCommands()
        c.skipForwardCommand.preferredIntervals = [10]
        c.skipBackwardCommand.preferredIntervals = [10]
        c.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.play() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        c.skipForwardCommand.addTarget { [weak self] _ in Task { @MainActor in self?.skip(10) }; return .success }
        c.skipBackwardCommand.addTarget { [weak self] _ in Task { @MainActor in self?.skip(-10) }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let t = e.positionTime
            Task { @MainActor in self?.seek(to: t) }
            return .success
        }
        for cmd in remoteCommands { cmd.isEnabled = true }
    }

    private func teardownRemoteCommands() {
        for cmd in remoteCommands { cmd.removeTarget(nil) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func updateNowPlaying() {
        guard started, !closed else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: item.title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
    }
}

/// Remembers where each movie was left, like VLC does.
enum ResumeStore {
    private static let key = "resumePositions"

    static func position(for item: MediaItem) -> Double {
        (UserDefaults.standard.dictionary(forKey: key)?[item.url.lastPathComponent] as? Double) ?? 0
    }

    static func save(_ item: MediaItem, time: Double, duration: Double) {
        var d = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        let name = item.url.lastPathComponent
        if time > 30, duration <= 0 || time < duration - 60 {
            d[name] = time
        } else {
            d[name] = nil
        }
        UserDefaults.standard.set(d, forKey: key)
    }
}
