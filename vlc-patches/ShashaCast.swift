import SwiftUI
import UIKit

/// Shasha add-on for VLC: a TV button in the player that sends the current file
/// to a Samsung / DLNA TV, which then plays it by itself (picture, sound, subtitles).
enum ShashaCast {
    @MainActor static func makeButton() -> UIButton {
        let b = UIButton(type: .system)
        let cfg = UIImage.SymbolConfiguration(pointSize: 19, weight: .regular)
        b.setImage(UIImage(systemName: "tv", withConfiguration: cfg), for: .normal)
        b.tintColor = .white
        b.accessibilityLabel = "TV"
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 40).isActive = true
        b.addAction(UIAction { _ in ShashaCast.start() }, for: .touchUpInside)
        return b
    }

    @MainActor static func start() {
        let model = CastModel.shared
        if model.nowPlaying == nil {
            let svc = PlaybackService.sharedInstance()
            guard let url = svc.currentlyPlayingMedia?.url, url.isFileURL else {
                alert("الزرار ده بيبعت الملفات اللي على الموبايل بس. الفيديوهات اللي من النت أو من سيرفر مش بتتبعت بيه.")
                return
            }
            let seconds = Double(svc.playbackPosition) * Double(svc.mediaDuration) / 1000
            svc.pause()
            model.prepare(file: url, startAt: seconds.isFinite ? seconds : 0)
        }
        present(UIHostingController(rootView: CastRootView()
            .environmentObject(model)
            .environment(\.layoutDirection, .rightToLeft)
            .preferredColorScheme(.dark)))
    }

    @MainActor private static func present(_ vc: UIViewController) {
        guard var top = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.windows.first(where: { $0.isKeyWindow }) })
            .first?.rootViewController else { return }
        while let p = top.presentedViewController, !p.isBeingDismissed { top = p }
        top.present(vc, animated: true)
    }

    @MainActor private static func alert(_ text: String) {
        let a = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "تمام", style: .cancel))
        present(a)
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

    func prepare(file: URL, startAt: Double) {
        pending = CastFile(url: file)
        self.startAt = startAt
        Task { await restoreLastDevice() }
    }

    private func restoreLastDevice() async {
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
            await cast(to: d)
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
            try await TVController(device: tv).load(media: urls.media, title: file.title, mime: file.mime,
                                                    size: file.size, subtitle: urls.subtitle)
            startPolling()
            let start = startAt
            if start > 5 { Task { await seekWhenPlaying(start) } }
        } catch {
            errorMessage = describe(error)
            if state == "TRANSITIONING" { endSession() }
        }
    }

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

    func endSession() {
        pollTask?.cancel()
        pollTask = nil
        nowPlaying = nil
        state = ""
        position = 0
        duration = 0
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
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if model.nowPlaying != nil {
                CastRemoteView(close: { dismiss() })
            } else {
                CastDevicesView(close: { dismiss() })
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

struct CastDevicesView: View {
    @EnvironmentObject var model: CastModel
    let close: () -> Void
    @State private var ip = ""

    var body: some View {
        NavigationView {
            List {
                Section {
                    if model.devices.isEmpty && !model.scanning {
                        Text("ملقتش تلفزيونات. اتأكد إن التلفزيون شغال وعلى نفس الواي فاي، ودوس تحديث.")
                            .font(.callout).foregroundColor(.gray)
                    }
                    ForEach(model.devices) { d in
                        Button { Task { await model.cast(to: d) } } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "tv").font(.title3).foregroundColor(orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(d.name).foregroundColor(.white)
                                    Text(d.model.isEmpty ? d.host : "\(d.model) • \(d.host)")
                                        .font(.caption).foregroundColor(.gray)
                                }
                                Spacer()
                                if model.selected == d {
                                    Image(systemName: "checkmark.circle.fill").foregroundColor(orange)
                                }
                            }
                        }
                        .disabled(model.busy)
                    }
                } header: {
                    HStack {
                        Text("دوس على التلفزيون يبدأ يعرض")
                        if model.scanning || model.busy { ProgressView().padding(.leading, 6) }
                    }
                }

                Section {
                    TextField("مثلاً 192.168.1.20", text: $ip)
                        .keyboardType(.numbersAndPunctuation)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                        .environment(\.layoutDirection, .leftToRight)
                    Button("اتصل بالعنوان ده") { Task { await model.connect(ip: ip) } }
                        .disabled(ip.trimmingCharacters(in: .whitespaces).isEmpty || model.scanning)
                } header: {
                    Text("أو اكتب عنوان التلفزيون (IP)")
                } footer: {
                    Text("تلاقيه في التلفزيون: Settings ← General ← Network ← Network Status ← IP Settings")
                }

                Section {
                    Text("• أول مرة الموبايل هيسألك عن \"Local Network\": دوس Allow. لو رفضت بالغلط: Settings ← Privacy & Security ← Local Network ← فعّل VLC.")
                    Text("• أول مرة تبعت فيلم، التلفزيون ممكن يطلع رسالة بيسأل تسمح للجهاز: اختار Allow بالريموت.")
                } header: {
                    Text("لو التلفزيون مش ظاهر")
                }
                .font(.footnote)
                .foregroundColor(.gray)
            }
            .navigationTitle("اعرض على التلفزيون")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("قفل") { close() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await model.scan() } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(model.scanning)
                }
            }
            .task { await model.scan() }
        }
        .navigationViewStyle(.stack)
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

            Text("تقدر تقفل الشاشة دي أو شاشة الموبايل عادي. ترجع للريموت ده من زرار 📺 في المشغّل. متقفلش VLC من قايمة التطبيقات وإلا الفيلم هيقف.")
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
