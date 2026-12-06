import Foundation
import Network
import UIKit

/// The DNS profile that sends every app's lookups through AdGuard DNS,
/// which answers ad and tracker domains with nothing.
enum DNSProfile {
    static let fileName = "ShashaBlock-DNS.mobileconfig"

    static let data = Data("""
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
        <key>PayloadContent</key>
        <array>
            <dict>
                <key>DNSSettings</key>
                <dict>
                    <key>DNSProtocol</key>
                    <string>HTTPS</string>
                    <key>ServerURL</key>
                    <string>https://dns.adguard-dns.com/dns-query</string>
                    <key>ServerAddresses</key>
                    <array>
                        <string>94.140.14.14</string>
                        <string>94.140.15.15</string>
                        <string>2a10:50c0::ad1:ff</string>
                        <string>2a10:50c0::ad2:ff</string>
                    </array>
                </dict>
                <key>PayloadDisplayName</key>
                <string>Shasha Block DNS</string>
                <key>PayloadIdentifier</key>
                <string>com.shasha.block.dns.settings</string>
                <key>PayloadType</key>
                <string>com.apple.dnsSettings.managed</string>
                <key>PayloadUUID</key>
                <string>6F1C2A3E-58B4-4D7A-9C21-3E8F0B5D7A41</string>
                <key>PayloadVersion</key>
                <integer>1</integer>
            </dict>
        </array>
        <key>PayloadDescription</key>
        <string>Blocks ads and trackers in all apps using AdGuard DNS.</string>
        <key>PayloadDisplayName</key>
        <string>Shasha Block</string>
        <key>PayloadIdentifier</key>
        <string>com.shasha.block.dns</string>
        <key>PayloadRemovalDisallowed</key>
        <false/>
        <key>PayloadType</key>
        <string>Configuration</string>
        <key>PayloadUUID</key>
        <string>B2D4E6F8-1A3C-4E5F-8071-92A4B6C8D0E2</string>
        <key>PayloadVersion</key>
        <integer>1</integer>
    </dict>
    </plist>
    """.utf8)

    /// A copy on disk, for the "save to Files" fallback.
    static func fileURL() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try data.write(to: url, options: .atomic)
        return url
    }
}

/// Serves the profile on localhost so Safari can open it: iOS only offers to
/// install a profile that Safari downloads (or that is opened from Files).
@MainActor
final class ProfileServer {
    static let shared = ProfileServer()

    private var listener: NWListener?
    private var port: UInt16?
    private var background: UIBackgroundTaskIdentifier = .invalid

    func openInSafari() {
        // Keep serving for a little while after Safari takes over the screen.
        if background == .invalid {
            background = UIApplication.shared.beginBackgroundTask { [weak self] in
                Task { @MainActor in self?.endBackground() }
            }
        }
        if let port {
            open(port)
            return
        }
        do {
            let listener = try NWListener(using: .tcp, on: .any)
            listener.newConnectionHandler = { conn in Self.serve(conn) }
            listener.stateUpdateHandler = { [weak self] state in
                guard case .ready = state, let p = listener.port?.rawValue else { return }
                Task { @MainActor in
                    self?.port = p
                    self?.open(p)
                }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            endBackground()
        }
    }

    private func open(_ port: UInt16) {
        guard let url = URL(string: "http://127.0.0.1:\(port)/\(DNSProfile.fileName)") else { return }
        UIApplication.shared.open(url)
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    nonisolated private static func serve(_ conn: NWConnection) {
        conn.start(queue: .main)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { _, _, _, _ in
            let body = DNSProfile.data
            let head = "HTTP/1.1 200 OK\r\n"
                + "Content-Type: application/x-apple-aspen-config\r\n"
                + "Content-Length: \(body.count)\r\n"
                + "Connection: close\r\n\r\n"
            conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
        }
    }
}
