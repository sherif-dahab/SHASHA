import SwiftUI
import UIKit
import AVKit

/// Shasha add-on for VLC: the player's cast button opens "Select a casting device"
/// with AirPlay and the Samsung / DLNA TVs on the network. A TV plays the file by itself
/// (picture, sound, subtitles), so AirPlay's audio-only problem does not apply.
enum ShashaCast {
    private static var buttons = NSHashTable<UIButton>.weakObjects()
    private static weak var sheet: UIViewController?

    @MainActor static func makeButton() -> UIButton {
        let b = UIButton(type: .custom)
        b.setImage(UIImage(named: "renderer")?.withRenderingMode(.alwaysTemplate)
                   ?? UIImage(systemName: "tv"), for: .normal)
        b.tintColor = .white
        b.accessibilityLabel = "Casting devices"
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 44).isActive = true
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true

        // AirPlay's own picker, kept invisible inside the button so we can open it from the sheet.
        let picker = AVRoutePickerView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        picker.alpha = 0.02
        picker.isUserInteractionEnabled = false
        picker.tag = 0x5A5A
        b.addSubview(picker)

        b.addAction(UIAction { [weak b] _ in ShashaCast.open(from: b) }, for: .touchUpInside)
        buttons.add(b)
        refreshButtons()
        return b
    }

    @MainActor static func refreshButtons() {
        let casting = CastModel.shared.nowPlaying != nil
        for b in buttons.allObjects {
            b.tintColor = casting ? UIColor(red: 1, green: 0.533, blue: 0, alpha: 1) : .white
        }
    }

    @MainActor static func open(from button: UIButton?) {
        let model = CastModel.shared
        model.airPlayButton = button
        let host = UIHostingController(rootView: CastRootView()
            .environmentObject(model)
            .environment(\.layoutDirection, .leftToRight)
            .preferredColorScheme(.dark))
        host.view.backgroundColor = UIColor(red: 0.11, green: 0.12, blue: 0.13, alpha: 1)
        if let s = host.sheetPresentationController {
            s.detents = model.nowPlaying == nil ? [.medium(), .large()] : [.large()]
            s.prefersGrabberVisible = true
            s.prefersEdgeAttachedInCompactHeight = true
            s.widthFollowsPreferredContentSizeWhenEdgeAttached = true
        }
        sheet = host
        present(host)
    }

    /// Grow the sheet to full height once a TV starts (the remote needs the room).
    @MainActor static func expandSheet() {
        guard let s = sheet?.sheetPresentationController else { return }
        s.animateChanges { s.detents = [.large()]; s.selectedDetentIdentifier = .large }
    }

    @MainActor static func dismissSheet(then action: (@MainActor () -> Void)? = nil) {
        if let s = sheet, s.presentingViewController != nil {
            s.dismiss(animated: true) { Task { @MainActor in action?() } }
        } else {
            action?()
        }
    }

    /// Opens the system AirPlay / Bluetooth picker.
    @MainActor static func showAirPlay(from button: UIButton?) {
        let picker = button?.viewWithTag(0x5A5A) as? AVRoutePickerView ?? {
            let p = AVRoutePickerView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            p.alpha = 0.02
            keyWindow?.addSubview(p)
            return p
        }()
        let inner = picker.subviews.compactMap { $0 as? UIButton }.first
        inner?.sendActions(for: .touchUpInside)
    }

    @MainActor static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.windows.first(where: { $0.isKeyWindow }) }
            .first
    }

    @MainActor private static func present(_ vc: UIViewController) {
        guard var top = keyWindow?.rootViewController else { return }
        while let p = top.presentedViewController, !p.isBeingDismissed { top = p }
        top.present(vc, animated: true)
    }
}

struct CastFile {
    let url: URL
    let subtitle: URL?
    let size: Int64
    var title: String { url.deletingPathExtension().lastPathComponent }
    var mime: String { NetUtils.mimeType(forExtension: url.pathExtension.lowercased()) }

    init(url: URL) {
        self.url = url
        size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let base = url.deletingPathExtension()
        subtitle = ["srt", "SRT", "Srt"].map { base.appendingPathExtension($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

@MainActor
final class CastModel: ObservableObject {
    static let shared = CastModel()

    @Published var devices: [TVDevice] = []
    @Published var scanning = false
    @Published var selected: TVDevice?
    @Published var pending: CastFile?
    @Published var nowPlaying: CastFile?
    @Published var state = ""
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var volume: Int?
    @Published var busy = false
    @Published var errorMessage: String?

    private var startAt: Double = 0
    private var pollTask: Task<Void, Never>?
    private let lastDeviceKey = "shashaLastTV"

    var isPlaying: Bool { state == "PLAYING" || state == "TRANSITIONING" }

    weak var airPlayButton: UIButton?

    /// Sends the movie VLC is playing now to the TV. Like AirPlay, VLC keeps running on the
    /// phone (muted) and its controls drive the TV: pause, seek, swipes, volume.
    func castCurrent(to tv: TVDevice) async {
        let svc = PlaybackService.sharedInstance()
        guard let url = svc.currentlyPlayingMedia?.url, url.isFileURL else {
            errorMessage = "التلفزيون بيشغّل الملفات اللي على الموبايل بس، مش الفيديوهات اللي من النت أو من سيرفر."
            return
        }
        pending = CastFile(url: url)
        startAt = phoneTime()
        await cast(to: tv)
    }

    // MARK: Mirroring VLC's player to the TV

    private var mirrorTask: Task<Void, Never>?
    private var mirrorURL: URL?
    private var tvReady = false
    private var savedAudioTrack: Int?
    private var lastPhoneTime: Double = 0
    private var lastPhonePlaying = false
    private var lastTick = Date()
    private var lastAction = Date.distantPast
    private var volumeObservation: NSKeyValueObservation?
    private var lastOutputVolume: Float = 0
    private var volumeSteps: Float = 0
    private var missingTicks = 0

    private func phoneTime() -> Double {
        let svc = PlaybackService.sharedInstance()
        let t = Double(svc.playbackPosition) * Double(svc.mediaDuration) / 1000
        return t.isFinite && t > 0 ? t : 0
    }

    private func startMirror(_ url: URL) {
        mirrorTask?.cancel()
        mirrorURL = url
        tvReady = false
        lastPhoneTime = phoneTime()
        lastPhonePlaying = PlaybackService.sharedInstance().isPlaying
        lastTick = Date()
        mirrorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self = self, self.nowPlaying != nil else { return }
                await self.mirrorTick()
            }
        }
        let session = AVAudioSession.sharedInstance()
        lastOutputVolume = session.outputVolume
        volumeSteps = 0
        volumeObservation = session.observe(\.outputVolume, options: [.new]) { [weak self] s, _ in
            let v = s.outputVolume
            Task { @MainActor in self?.phoneVolumeChanged(v) }
        }
    }

    /// The TV started playing: line it up with the phone and mute the phone.
    private func tvDidStart() {
        guard !tvReady else { return }
        tvReady = true
        let svc = PlaybackService.sharedInstance()
        savedAudioTrack = svc.indexOfCurrentAudioTrack
        svc.disableAudio()
        lastAction = Date()
        lastPhoneTime = phoneTime()
        lastPhonePlaying = svc.isPlaying
        lastTick = Date()
    }

    private func mirrorTick() async {
        let svc = PlaybackService.sharedInstance()
        let url = svc.currentlyPlayingMedia?.url
        // VLC briefly has no media while it switches files; only act once it stays that way.
        missingTicks = url == nil ? missingTicks + 1 : 0
        if url == nil && missingTicks < 4 { return }
        if url != mirrorURL {
            if let next = url, next.isFileURL, let tv = selected {
                // VLC moved to the next file: send that one too.
                restoreAudio()
                pending = CastFile(url: next)
                startAt = 0
                await cast(to: tv)
            } else {
                // The phone player was closed: stop the TV too, like AirPlay.
                await stop()
            }
            return
        }
        guard tvReady, let tv = selected else { return }
        let c = TVController(device: tv)
        let now = Date()
        let t = phoneTime()
        let playing = svc.isPlaying
        let expected = lastPhoneTime + (lastPhonePlaying ? now.timeIntervalSince(lastTick) : 0)

        if abs(t - expected) > 3 {
            // Seek bar, double tap or swipe on the phone.
            try? await c.seek(to: t)
            position = t
            lastAction = Date()
        }
        if playing != lastPhonePlaying {
            if playing { try? await c.play(); state = "PLAYING" } else { try? await c.pause(); state = "PAUSED_PLAYBACK" }
            lastAction = Date()
        } else if Date().timeIntervalSince(lastAction) > 3 {
            // Paused or played with the TV's own remote: follow it on the phone.
            if state == "PAUSED_PLAYBACK" && playing {
                svc.pause()
                lastAction = Date()
            } else if state == "PLAYING" && !playing {
                svc.play()
                lastAction = Date()
            } else if playing, state == "PLAYING", position > 0, svc.mediaDuration > 0,
                      Date().timeIntervalSince(lastAction) > 8, abs(position - t) > 6 {
                // Keep the phone's picture and time in step with what the TV shows
                // (also covers seeking with the TV's remote).
                svc.playbackPosition = Float(position * 1000 / Double(svc.mediaDuration))
            }
        }
        lastPhoneTime = phoneTime()
        lastPhonePlaying = svc.isPlaying
        lastTick = Date()
    }

    /// Phone volume buttons / VLC's volume swipe change the TV's volume.
    private func phoneVolumeChanged(_ v: Float) {
        volumeSteps += (v - lastOutputVolume) * 16
        lastOutputVolume = v
        let steps = Int(volumeSteps.rounded(.towardZero))
        guard steps != 0, tvReady, let tv = selected else { return }
        volumeSteps -= Float(steps)
        Task {
            let c = TVController(device: tv)
            if let cur = try? await c.volume() {
                let nv = max(0, min(100, cur + steps))
                try? await c.setVolume(nv)
                self.volume = nv
            }
        }
    }

    private func restoreAudio() {
        guard let saved = savedAudioTrack else { return }
        savedAudioTrack = nil
        let svc = PlaybackService.sharedInstance()
        if svc.currentlyPlayingMedia?.url == mirrorURL {
            svc.selectAudioTrack(at: max(0, saved))
        }
    }

    private func stopMirror() {
        mirrorTask?.cancel()
        mirrorTask = nil
        volumeObservation = nil
        restoreAudio()
        mirrorURL = nil
        tvReady = false
    }

    func restoreLastDevice() async {
        guard selected == nil, let s = UserDefaults.standard.string(forKey: lastDeviceKey),
              let url = URL(string: s), let d = await Discovery.describe(url) else { return }
        if selected == nil { selected = d }
        if !devices.contains(d) { devices.insert(d, at: 0) }
    }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        let found = await Discovery.scan()
        for d in found where !devices.contains(d) { devices.append(d) }
        scanning = false
    }

    func connect(ip raw: String) async {
        let arabic: [Character: Character] = [
            "٠": "0", "١": "1", "٢": "2", "٣": "3", "٤": "4", "٥": "5", "٦": "6", "٧": "7", "٨": "8", "٩": "9",
            "٫": ".", "،": ".", ",": ".",
        ]
        let ip = String(raw.map { arabic[$0] ?? $0 }).trimmingCharacters(in: .whitespaces)
        scanning = true
        let d = await Discovery.connect(ip: ip)
        scanning = false
        if let d = d {
            if !devices.contains(d) { devices.insert(d, at: 0) }
            await castCurrent(to: d)
        } else {
            errorMessage = "ملقتش تلفزيون على العنوان ده. اتأكد إن التلفزيون شغال وعلى نفس الواي فاي."
        }
    }

    func cast(to tv: TVDevice) async {
        guard let file = pending else { return }
        selected = tv
        UserDefaults.standard.set(tv.location.absoluteString, forKey: lastDeviceKey)
        busy = true
        defer { busy = false }
        do {
            let urls = try MediaServer.shared.publish(file.url, subtitle: file.subtitle)
            KeepAlive.shared.start()
            UIApplication.shared.isIdleTimerDisabled = true
            nowPlaying = file
            pending = nil
            position = 0
            duration = 0
            state = "TRANSITIONING"
            ShashaCast.refreshButtons()
            ShashaCast.dismissSheet()
            try await TVController(device: tv).load(media: urls.media, title: file.title, mime: file.mime,
                                                    size: file.size, subtitle: urls.subtitle)
            startPolling()
            startMirror(file.url)
            Task { await seekWhenPlaying() }
        } catch {
            errorMessage = describe(error)
            if state == "TRANSITIONING" { endSession() }
        }
    }

    /// TVs ignore Seek until the movie has actually started: wait for PLAYING,
    /// then jump to where the phone is now.
    private func seekWhenPlaying() async {
        guard let tv = selected else { return }
        let c = TVController(device: tv)
        for _ in 0..<30 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard nowPlaying != nil else { return }
            if (try? await c.transportState()) == "PLAYING" {
                let t = phoneTime()
                if t > 3 { try? await c.seek(to: t) }
                position = t
                if !PlaybackService.sharedInstance().isPlaying { try? await c.pause(); state = "PAUSED_PLAYBACK" }
                tvDidStart()
                return
            }
        }
        tvDidStart()
    }

    func togglePlay() async {
        let svc = PlaybackService.sharedInstance()
        if tvReady, svc.currentlyPlayingMedia?.url == mirrorURL {
            if svc.isPlaying { svc.pause() } else { svc.play() }
        }
        lastPhonePlaying = svc.isPlaying
        guard let tv = selected else { return }
        let c = TVController(device: tv)
        let wasPlaying = isPlaying
        await run {
            if wasPlaying { try await c.pause() } else { try await c.play() }
        }
        state = wasPlaying ? "PAUSED_PLAYBACK" : "PLAYING"
    }

    func seek(to s: Double) async {
        let svc = PlaybackService.sharedInstance()
        if tvReady, svc.currentlyPlayingMedia?.url == mirrorURL, svc.mediaDuration > 0 {
            svc.playbackPosition = Float(s * 1000 / Double(svc.mediaDuration))
            lastPhoneTime = s
            lastTick = Date()
        }
        lastAction = Date()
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

    func endSession() {
        stopMirror()
        pollTask?.cancel()
        pollTask = nil
        nowPlaying = nil
        state = ""
        position = 0
        duration = 0
        KeepAlive.shared.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        ShashaCast.refreshButtons()
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var stoppedCount = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self = self, let tv = self.selected, self.nowPlaying != nil else { return }
                if UIApplication.shared.applicationState == .active { try? MediaServer.shared.startIfNeeded() }
                let c = TVController(device: tv)
                if let s = try? await c.transportState() {
                    self.state = s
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
}

// MARK: - Views

private let orange = Color(red: 1, green: 0.533, blue: 0)

struct CastRootView: View {
    @EnvironmentObject var model: CastModel

    var body: some View {
        Group {
            if model.nowPlaying != nil {
                CastRemoteView(close: { ShashaCast.dismissSheet() })
                    .environment(\.layoutDirection, .rightToLeft)
            } else {
                CastPickerView()
            }
        }
        .tint(orange)
        .alert("حصلت مشكلة", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("تمام", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

/// Looks like VLC's "Select a casting device" sheet.
struct CastPickerView: View {
    @EnvironmentObject var model: CastModel
    @State private var ip = ""
    @State private var showIP = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Select a casting device")
                    .font(.title3.bold())
                    .foregroundColor(.white)
                    .padding(.top, 26)
                    .padding(.bottom, 16)
                Divider().background(Color.gray)

                row(icon: Image(systemName: "airplayvideo"), title: "AirPlay or Bluetooth") {
                    let b = model.airPlayButton
                    ShashaCast.dismissSheet { ShashaCast.showAirPlay(from: b) }
                }

                HStack(spacing: 18) {
                    castIcon.foregroundColor(.gray)
                    Text("Casting devices").foregroundColor(.gray)
                    Spacer()
                    if model.scanning || model.busy {
                        ProgressView()
                    } else {
                        Button { Task { await model.scan() } } label: {
                            Image(systemName: "arrow.clockwise").foregroundColor(.gray)
                        }
                    }
                }
                .font(.body)
                .padding(.vertical, 16)

                ForEach(model.devices) { d in
                    row(icon: Image(systemName: "tv"), title: d.name,
                        subtitle: d.model.isEmpty ? d.host : "\(d.model) • \(d.host)",
                        checked: model.selected == d) {
                        Task { await model.castCurrent(to: d) }
                    }
                    .padding(.leading, 20)
                    .disabled(model.busy)
                }

                if model.devices.isEmpty && !model.scanning {
                    Text("ملقتش تلفزيون. اتأكد إن التلفزيون شغال وعلى نفس الواي فاي.")
                        .font(.footnote)
                        .foregroundColor(.gray)
                        .environment(\.layoutDirection, .rightToLeft)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.leading, 20)
                        .padding(.bottom, 8)
                }

                if showIP {
                    HStack {
                        TextField("192.168.1.20", text: $ip)
                            .keyboardType(.numbersAndPunctuation)
                            .disableAutocorrection(true)
                            .textInputAutocapitalization(.never)
                            .padding(10)
                            .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 8))
                        Button("Connect") { Task { await model.connect(ip: ip) } }
                            .disabled(ip.trimmingCharacters(in: .whitespaces).isEmpty || model.scanning)
                    }
                    .padding(.leading, 20)
                    .padding(.vertical, 8)
                    Text("IP التلفزيون: Settings ← General ← Network ← Network Status ← IP Settings")
                        .font(.caption)
                        .foregroundColor(.gray)
                        .padding(.leading, 20)
                } else {
                    Button { showIP = true } label: {
                        Text("Enter TV IP address").font(.subheadline).foregroundColor(orange)
                    }
                    .padding(.leading, 20)
                    .padding(.vertical, 8)
                }
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 20)
        }
        .task {
            await model.restoreLastDevice()
            await model.scan()
        }
    }

    private var castIcon: some View {
        Group {
            if let img = UIImage(named: "renderer") {
                Image(uiImage: img).renderingMode(.template)
            } else {
                Image(systemName: "tv")
            }
        }
        .frame(width: 30)
    }

    private func row(icon: Image, title: String, subtitle: String? = nil, checked: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 18) {
                icon.font(.title2).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let s = subtitle { Text(s).font(.caption).foregroundColor(.gray) }
                }
                Spacer()
                if checked { Image(systemName: "checkmark").foregroundColor(orange) }
            }
            .foregroundColor(.white)
            .padding(.vertical, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct CastRemoteView: View {
    @EnvironmentObject var model: CastModel
    let close: () -> Void
    @State private var scrubbing = false
    @State private var scrub: Double = 0

    private var shownPosition: Double { scrubbing ? scrub : model.position }

    var body: some View {
        VStack(spacing: 22) {
            HStack {
                Button { close() } label: { Image(systemName: "chevron.down").font(.title3.bold()) }
                    .foregroundColor(.white)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)

            Spacer(minLength: 0)

            Image(systemName: "tv").font(.system(size: 80)).foregroundColor(orange)

            VStack(spacing: 6) {
                Text(model.nowPlaying?.title ?? "")
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                Label(model.selected?.name ?? "", systemImage: "tv")
                    .font(.subheadline)
                    .foregroundColor(.gray)
            }
            .padding(.horizontal, 24)

            VStack(spacing: 22) {
                VStack(spacing: 4) {
                    Slider(
                        value: Binding(get: { shownPosition }, set: { scrub = $0 }),
                        in: 0...max(model.duration, 1),
                        onEditingChanged: { editing in
                            if editing {
                                scrub = model.position
                                scrubbing = true
                            } else {
                                let target = scrub
                                scrubbing = false
                                Task { await model.seek(to: target) }
                            }
                        }
                    )
                    .disabled(model.duration <= 0)
                    HStack {
                        Text(NetUtils.formatTime(shownPosition))
                        Spacer()
                        Text(NetUtils.formatTime(model.duration))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.gray)
                }

                HStack(spacing: 44) {
                    Button { Task { await model.skip(-10) } } label: {
                        Image(systemName: "gobackward.10").font(.system(size: 30))
                    }
                    Button { Task { await model.togglePlay() } } label: {
                        Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 72))
                            .foregroundColor(orange)
                    }
                    Button { Task { await model.skip(30) } } label: {
                        Image(systemName: "goforward.30").font(.system(size: 30))
                    }
                }
                .foregroundColor(.white)

                HStack(spacing: 36) {
                    Button { Task { await model.changeVolume(-3) } } label: {
                        Image(systemName: "speaker.wave.1.fill").font(.title2)
                    }
                    Button { Task { await model.stop(); close() } } label: {
                        Label("إيقاف", systemImage: "stop.fill")
                            .font(.headline)
                            .padding(.horizontal, 20).padding(.vertical, 10)
                            .background(Color(white: 0.18), in: Capsule())
                    }
                    Button { Task { await model.changeVolume(3) } } label: {
                        Image(systemName: "speaker.wave.3.fill").font(.title2)
                    }
                }
                .foregroundColor(.white)
            }
            .padding(.horizontal, 24)
            .environment(\.layoutDirection, .leftToRight)

            if model.state == "TRANSITIONING" {
                ProgressView("التلفزيون بيحمّل الفيلم…").foregroundColor(.gray)
            } else if let v = model.volume {
                Text("الصوت: \(v)").font(.caption).foregroundColor(.gray)
            }

            Spacer(minLength: 0)

            Text("تقدر تقفل الشاشة دي أو شاشة الموبايل عادي. وتقدر تتحكم من مشغّل VLC نفسه: إيقاف، تقديم، سحب، وزراير الصوت. ترجع للريموت ده من زرار الكاست البرتقاني. متقفلش VLC من قايمة التطبيقات وإلا الفيلم هيقف.")
                .font(.footnote)
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
    }
}
