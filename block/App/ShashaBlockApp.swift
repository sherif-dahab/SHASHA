import SafariServices
import SwiftUI
import UIKit

@main
struct ShashaBlockApp: App {
    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(\.layoutDirection, .rightToLeft)
                .preferredColorScheme(.dark)
        }
    }
}

private let orange = Color(red: 1, green: 0.533, blue: 0)

@MainActor
final class BlockerModel: ObservableObject {
    @Published var safariOn: Bool?
    @Published var message: String?
    @Published var busy = false

    /// Read from the embedded content-blocker extension (not the popup one), since a
    /// re-signing tool may change bundle ids.
    let identifier: String = {
        let plugins = Bundle.main.builtInPlugInsURL
        let bundles = (plugins.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? [])
            .filter { $0.pathExtension == "appex" }
            .compactMap { Bundle(url: $0) }
        let blocker = bundles.first {
            let ext = $0.object(forInfoDictionaryKey: "NSExtension") as? [String: Any]
            return ext?["NSExtensionPointIdentifier"] as? String == "com.apple.Safari.content-blocker"
        }
        return blocker?.bundleIdentifier ?? "com.shasha.block.content"
    }()

    func refreshState() {
        SFContentBlockerManager.getStateOfContentBlocker(withIdentifier: identifier) { state, _ in
            Task { @MainActor in self.safariOn = state?.isEnabled ?? false }
        }
    }

    func reload() {
        busy = true
        message = nil
        SFContentBlockerManager.reloadContentBlocker(withIdentifier: identifier) { error in
            Task { @MainActor in
                self.busy = false
                if let error {
                    self.message = "حصلت مشكلة في تحميل القايمة: \(error.localizedDescription)"
                } else {
                    self.message = "تمام ✅ القايمة اتحمّلت في Safari."
                }
                self.refreshState()
            }
        }
    }
}

struct HomeView: View {
    @StateObject private var model = BlockerModel()
    @Environment(\.scenePhase) private var phase
    @State private var shareURL: URL?

    var body: some View {
        NavigationView {
            List {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.system(size: 40))
                            .foregroundColor(orange)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Shasha Block").font(.title2.bold())
                            Text("منع الإعلانات في Safari وفي التطبيقات")
                                .font(.subheadline).foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                }

                safariSection
                popupsSection
                appsSection

                Section {
                    Text("قايمة Safari مبنية من EasyList وListe AR وقوايم uBlock وAdGuard Popups. فلتر التطبيقات بيستخدم AdGuard DNS.")
                        .font(.footnote).foregroundColor(.secondary)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .navigationViewStyle(.stack)
        .tint(orange)
        .onAppear { model.refreshState() }
        .onChange(of: phase) { if $0 == .active { model.refreshState() } }
        .sheet(item: $shareURL) { ShareSheet(url: $0) }
    }

    private var safariSection: some View {
        Section {
            HStack {
                Label("الحالة", systemImage: "safari")
                Spacer()
                switch model.safariOn {
                case true?: Text("شغّال ✅").foregroundColor(.green)
                case false?: Text("مقفول").foregroundColor(.red)
                case nil: ProgressView()
                }
            }
            if model.safariOn != true {
                VStack(alignment: .leading, spacing: 6) {
                    Text("عشان تشغّله:").bold()
                    Text("١. افتح الإعدادات ← Safari ← الإضافات (Extensions)")
                    Text("   (في iOS 18: الإعدادات ← التطبيقات ← Safari ← الإضافات)")
                        .foregroundColor(.secondary)
                    Text("٢. فعّل Shasha Block")
                    Text("٣. ارجع هنا")
                }
                .font(.callout)
                Button("افتح الإعدادات") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            }
            Button {
                model.reload()
            } label: {
                HStack {
                    Text("حمّل القايمة تاني")
                    if model.busy { Spacer(); ProgressView() }
                }
            }
            .disabled(model.busy)
            if let message = model.message {
                Text(message).font(.footnote)
            }
        } header: {
            Text("١. إعلانات Safari")
        }
    }

    private var popupsSection: some View {
        Section {
            Text("بيمنع المواقع (زي مواقع المباريات) إنها تفتحلك صفحة إعلانات لما تدوس على المشغّل.")
                .font(.callout)
            VStack(alignment: .leading, spacing: 6) {
                Text("عشان تشغّله:").bold()
                Text("١. الإعدادات ← Safari ← الإضافات ← Shasha Popup Block ← فعّله")
                Text("٢. في نفس الصفحة: كل المواقع (All Websites) ← سماح (Allow)")
            }
            .font(.callout)
            Button("افتح الإعدادات") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Text("لو موقع معيّن محتاج يفتح صفحة تانية (زي تسجيل الدخول)، دوس على \"aA\" في Safari ← إدارة الإضافات، واقفله للموقع ده.")
                .font(.footnote).foregroundColor(.secondary)
        } header: {
            Text("٢. الصفحات المنبثقة")
        }
    }

    private var appsSection: some View {
        Section {
            Text("بيمنع إعلانات أغلب الألعاب والتطبيقات، على الواي فاي وبيانات الموبايل.")
                .font(.callout)
            Button {
                ProfileServer.shared.openInSafari()
            } label: {
                Label("سطّب فلتر التطبيقات", systemImage: "arrow.down.app")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("بعد ما تدوس:").bold()
                Text("١. Safari هيسألك ← اختار Allow / سماح")
                Text("٢. روح الإعدادات ← \"تم تنزيل ملف التعريف\" ← تثبيت")
                Text("٣. لو طلب: الإعدادات ← عام ← VPN وإدارة الأجهزة ← DNS ← اختار Shasha Block")
            }
            .font(.callout)
            Button("لو مافتحش: احفظ الملف في Files وافتحه من هناك") {
                shareURL = try? DNSProfile.fileURL()
            }
            .font(.footnote)
            Text("❗ مش بيقدر يمنع إعلانات YouTube وInstagram وFacebook، لأنها جاية من نفس سيرفرات المحتوى.\nعشان تشيله: الإعدادات ← عام ← VPN وإدارة الأجهزة ← Shasha Block ← إزالة.")
                .font(.footnote).foregroundColor(.secondary)
        } header: {
            Text("٣. إعلانات التطبيقات")
        }
    }
}

extension URL: Identifiable {
    public var id: String { absoluteString }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
