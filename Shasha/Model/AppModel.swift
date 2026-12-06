import Foundation
import SwiftUI
import UIKit

@MainActor
final class AppModel: ObservableObject {
    // Library
    @Published var items: [MediaItem] = []
    @Published var importing = false

    // TVs
    @Published var devices: [TVDevice] = []
    @Published var scanning = false
    @Published var selected: TVDevice?

    // Playback on TV
    @Published var nowPlaying: MediaItem?
    @Published var state = ""          // UPnP transport state
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var volume: Int?
    @Published var busy = false

    @Published var errorMessage: String?
    @Published var showDevices = false
    @Published var showPlayer = false

    // Playback on the phone
    @Published var local: LocalPlayer?
    @Published var localExpanded = false

    private var pendingCast: MediaItem?
    private var pendingStart: Double = 0
    private var pollTask: Task<Void, Never>?
    private let lastDeviceKey = "lastDeviceLocation"

    var isPlaying: Bool { state == "PLAYING" || state == "TRANSITIONING" }

    init() {
        refreshLibrary()
        Task { await restoreLastDevice() }
    }

    // MARK: Library

    func refreshLibrary() { items = Library.load() }

    func importFiles(_ urls: [URL]) {
        importing = true
        Task.detached(priority: .userInitiated) {
            var failures = 0
            for u in urls { if (try? Library.importFile(u)) == nil { failures += 1 } }
            await MainActor.run {
                self.importing = false
                self.refreshLibrary()
                if failures > 0 { self.errorMessage = "مقدرتش أضيف \(failures) ملف" }
            }
        }
    }

    func delete(_ item: MediaItem) {
        Library.delete(item)
        refreshLibrary()
    }

    // MARK: Devices

    func scan() async {
        guard !scanning else { return }
        scanning = true
        let found = await Discovery.scan()
        devices = found
        scanning = false
        if selected == nil, found.count == 1 { choose(found[0]) }
    }

    func connect(ip raw: String) async {
        // Accept Arabic-Indic digits and separators typed on an Arabic keyboard.
        let arabic: [Character: Character] = [
            "٠": "0", "١": "1", "٢": "2", "٣": "3", "٤": "4", "٥": "5", "٦": "6", "٧": "7", "٨": "8", "٩": "9",
            "٫": ".", "،": ".", ",": ".",
        ]
        let ip = String(raw.map { arabic[$0] ?? $0 }).trimmingCharacters(in: .whitespaces)
        scanning = true
        let d = await Discovery.connect(ip: ip)
        scanning = false
        if let d = d {
            if !devices.contains(d) { devices.append(d) }
            choose(d)
        } else {
            errorMessage = "ملقتش تلفزيون على العنوان ده. اتأكد إن التلفزيون شغال وعلى نفس الواي فاي."
        }
    }

    func choose(_ d: TVDevice) {
        selected = d
        UserDefaults.standard.set(d.location.absoluteString, forKey: lastDeviceKey)
        showDevices = false
        if let item = pendingCast {
            pendingCast = nil
            let start = pendingStart
            Task { await cast(item, startAt: start) }
        }
    }

    private func restoreLastDevice() async {
        guard let s = UserDefaults.standard.string(forKey: lastDeviceKey), let url = URL(string: s),
              let d = await Discovery.describe(url) else { return }
        if selected == nil {
            selected = d
            if !devices.contains(d) { devices.append(d) }
        }
    }

    // MARK: Playback

    /// Plays on the phone, resuming where the movie was left.
    func open(_ item: MediaItem) {
        if let current = local, current.item.url == item.url {
            localExpanded = true
            return
        }
        local?.close()
        let p = LocalPlayer(item: item, startAt: ResumeStore.position(for: item))
        p.onEnded = { [weak self] in self?.closeLocal() }
        local = p
        localExpanded = true
    }

    func closeLocal() {
        local?.close()
        localExpanded = false
        local = nil
        if nowPlaying == nil { UIApplication.shared.isIdleTimerDisabled = false }
    }

    /// Phone player: stop the picture when the app goes to the background, keep the sound.
    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background: local?.enterBackground()
        case .active:
            local?.enterForeground()
            didBecomeActive()
        default: break
        }
    }

    /// Sends to the TV, asking which TV first if none is chosen.
    func castTapped(_ item: MediaItem, at start: Double = 0) {
        if selected == nil {
            pendingCast = item
            pendingStart = start
            showDevices = true
        } else {
            Task { await cast(item, startAt: start) }
        }
    }

    /// From the phone player: close it, then continue the same movie on the TV.
    func castFromLocal(_ item: MediaItem, at time: Double) {
        closeLocal()
        // Let the full-screen player finish closing before showing the next sheet.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            self?.castTapped(item, at: time)
        }
    }

    func cast(_ item: MediaItem, startAt: Double = 0) async {
        guard let tv = selected else { return }
        busy = true
        defer { busy = false }
        do {
            let urls = try MediaServer.shared.publish(item.url, subtitle: item.subtitle)
            KeepAlive.shared.start()
            UIApplication.shared.isIdleTimerDisabled = true
            nowPlaying = item
            position = 0
            duration = 0
            state = "TRANSITIONING"
            showPlayer = true
            try await TVController(device: tv).load(media: urls.media, title: item.title, mime: item.mime,
                                                    size: item.size, subtitle: urls.subtitle)
            startPolling()
            if startAt > 5 { Task { await seekWhenPlaying(startAt) } }
        } catch {
            errorMessage = describe(error)
            if state == "TRANSITIONING" { state = "" }
        }
    }

    /// TVs ignore Seek until the movie has actually started, so wait for PLAYING first.
    private func seekWhenPlaying(_ seconds: Double) async {
        guard let tv = selected else { return }
        let c = TVController(device: tv)
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if (try? await c.transportState()) == "PLAYING" {
                try? await c.seek(to: seconds)
                position = seconds
                return
            }
        }
    }

    func togglePlay() async {
        guard let tv = selected else { return }
        let c = TVController(device: tv)
        let wasPlaying = isPlaying
        await run {
            if wasPlaying { try await c.pause() } else { try await c.play() }
        }
        state = wasPlaying ? "PAUSED_PLAYBACK" : "PLAYING"
    }

    func seek(to s: Double) async {
        guard let tv = selected else { return }
        position = s
        await run { try await TVController(device: tv).seek(to: s) }
    }

    func skip(_ delta: Double) async {
        await seek(to: max(0, min(duration > 0 ? duration - 1 : .infinity, position + delta)))
    }

    func changeVolume(_ delta: Int) async {
        guard let tv = selected else { return }
        let c = TVController(device: tv)
        await run {
            let v = try await c.volume() + delta
            try await c.setVolume(v)
            self.volume = max(0, min(100, v))
        }
    }

    func stop() async {
        if let tv = selected { await run { try await TVController(device: tv).stop() } }
        endSession()
    }

    private func endSession() {
        pollTask?.cancel()
        pollTask = nil
        nowPlaying = nil
        state = ""
        position = 0
        duration = 0
        showPlayer = false
        KeepAlive.shared.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var stoppedCount = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self = self, let tv = self.selected, self.nowPlaying != nil else { return }
                let c = TVController(device: tv)
                if let s = try? await c.transportState() {
                    self.state = s
                    // The TV stopped by itself (movie ended or another app took over).
                    stoppedCount = (s == "STOPPED" || s == "NO_MEDIA_PRESENT") ? stoppedCount + 1 : 0
                    if stoppedCount >= 5 { self.endSession(); return }
                }
                if let (p, d) = try? await c.position() {
                    self.position = p
                    if d > 0 { self.duration = d }
                }
            }
        }
    }

    private func run(_ op: () async throws -> Void) async {
        do { try await op() } catch { errorMessage = describe(error) }
    }

    private func describe(_ error: Error) -> String {
        if let u = error as? URLError {
            switch u.code {
            case .timedOut, .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet:
                return "مش قادر أوصل للتلفزيون. اتأكد إنه شغال وعلى نفس الواي فاي."
            default: break
            }
        }
        return error.localizedDescription
    }

    /// Called when the app returns to the foreground: the server socket may have been closed.
    func didBecomeActive() {
        refreshLibrary()
        if nowPlaying != nil { try? MediaServer.shared.startIfNeeded() }
    }
}
