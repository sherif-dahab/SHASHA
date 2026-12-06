import Foundation
import UIKit
import MobileVLCKit

struct Track: Identifiable, Hashable {
    let id: Int32
    let name: String
}

/// Plays a file on the phone with VLCKit (MKV, AVI, embedded subtitles, Arabic SRT…).
@MainActor
final class LocalPlayer: ObservableObject {
    let item: MediaItem

    @Published var isPlaying = false
    @Published var time: Double = 0
    @Published var duration: Double = 0
    @Published var subtitleTracks: [Track] = []
    @Published var audioTracks: [Track] = []
    @Published var currentSubtitle: Int32 = -1
    @Published var currentAudio: Int32 = -1
    @Published var ended = false

    private let vlc: VLCMediaPlayer
    private var timer: Timer?
    private var closed = false

    init(item: MediaItem, startAt: Double) {
        self.item = item
        // Many Arabic .srt files are Windows-1256; VLC still prefers UTF-8 when the file is UTF-8.
        vlc = VLCMediaPlayer(options: ["--subsdec-encoding=Windows-1256"])
        let media = VLCMedia(url: item.url)
        if let sub = item.subtitle { media.addOption(":sub-file=\(sub.path)") }
        if startAt > 1 { media.addOption(":start-time=\(Int(startAt))") }
        vlc.media = media
    }

    func attach(_ view: UIView) {
        vlc.drawable = view
    }

    func play() {
        guard !closed else { return }
        vlc.play()
        startTimer()
    }

    func pause() {
        vlc.pause()
        isPlaying = false
    }

    func toggle() { vlc.isPlaying ? pause() : play() }

    func seek(to seconds: Double) {
        let s = max(0, duration > 0 ? min(seconds, duration - 1) : seconds)
        vlc.time = VLCTime(int: Int32(s * 1000))
        time = s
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

    func close() {
        guard !closed else { return }
        closed = true
        timer?.invalidate()
        timer = nil
        ResumeStore.save(item, time: time, duration: duration)
        vlc.stop()
        vlc.drawable = nil
    }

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

        if vlc.state == .ended || (vlc.state == .stopped && duration > 0 && time >= duration - 2) {
            ended = true
        }
    }

    private static func tracks(names: [Any]?, ids: [Any]?) -> [Track] {
        let n = (names ?? []).map { "\($0)" }
        let i = (ids ?? []).compactMap { ($0 as? NSNumber)?.int32Value }
        return zip(i, n).map { id, name in
            Track(id: id, name: id < 0 ? "إيقاف" : name)
        }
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
