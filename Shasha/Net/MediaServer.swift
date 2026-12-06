import Foundation
import Network

/// A tiny HTTP server that serves local files to the TV, with Range support so the TV can seek.
final class MediaServer {
    static let shared = MediaServer()

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "shasha.server")
    private let lock = NSLock()
    private var files: [String: URL] = [:]      // path -> file
    private var captions: [String: String] = [:] // media path -> caption path
    private(set) var port: UInt16 = 0

    private init() {}

    func startIfNeeded() throws {
        if listener != nil, port != 0 { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let l: NWListener
        if let fixed = NWEndpoint.Port(rawValue: 8899), let tryFixed = try? NWListener(using: params, on: fixed) {
            l = tryFixed
        } else {
            l = try NWListener(using: params)
        }
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.port = l.port?.rawValue ?? 0
                ready.signal()
            case .failed:
                self?.listener = nil
                self?.port = 0
                ready.signal()
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        listener = l
        l.start(queue: queue)
        _ = ready.wait(timeout: .now() + 3)
        if port == 0 { throw NSError(domain: "Shasha", code: 1, userInfo: [NSLocalizedDescriptionKey: "مقدرتش أشغّل السيرفر جوه التطبيق"]) }
    }

    /// Restarts the listener, e.g. after the app was suspended and the socket died.
    func restart() throws {
        listener?.cancel()
        listener = nil
        port = 0
        try startIfNeeded()
    }

    /// Publishes a file and returns its URL as the TV should fetch it.
    func publish(_ file: URL, subtitle: URL?) throws -> (media: URL, subtitle: URL?) {
        try startIfNeeded()
        guard let ip = NetUtils.wifiIPv4() else {
            throw NSError(domain: "Shasha", code: 2, userInfo: [NSLocalizedDescriptionKey: "الموبايل مش متوصّل بالواي فاي"])
        }
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        let ext = file.pathExtension.isEmpty ? "bin" : file.pathExtension.lowercased()
        let mediaPath = "/media/\(id).\(ext)"
        var subPath: String?
        lock.lock()
        files[mediaPath] = file
        if let subtitle = subtitle {
            let p = "/sub/\(id).srt"
            files[p] = subtitle
            captions[mediaPath] = p
            subPath = p
        }
        lock.unlock()
        let base = "http://\(ip):\(port)"
        return (URL(string: base + mediaPath)!, subPath.flatMap { URL(string: base + $0) })
    }

    // MARK: - Connections

    private func handle(_ conn: NWConnection) {
        let q = DispatchQueue(label: "shasha.conn")
        conn.start(queue: q)
        readRequest(conn, buffer: Data())
    }

    private func readRequest(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, done, error in
            guard let self = self else { return }
            var buf = buffer
            if let data = data { buf.append(data) }
            if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buf[buf.startIndex..<end.lowerBound], as: UTF8.self)
                self.respond(conn, head: head)
            } else if done || error != nil || buf.count > 64 * 1024 {
                conn.cancel()
            } else {
                self.readRequest(conn, buffer: buf)
            }
        }
    }

    private func respond(_ conn: NWConnection, head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let first = lines.first?.split(separator: " ") ?? []
        guard first.count >= 2 else { return sendStatus(conn, 400, "Bad Request") }
        let method = String(first[0]).uppercased()
        var path = String(first[1])
        if let q = path.firstIndex(of: "?") { path = String(path[..<q]) }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let c = line.firstIndex(of: ":") else { continue }
            let k = line[..<c].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
            headers[k] = v
        }

        lock.lock()
        let file = files[path]
        let captionPath = captions[path]
        lock.unlock()

        guard method == "GET" || method == "HEAD" else { return sendStatus(conn, 405, "Method Not Allowed") }
        guard let file = file,
              let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value else {
            return sendStatus(conn, 404, "Not Found")
        }

        var start: Int64 = 0
        var end: Int64 = max(0, size - 1)
        var partial = false
        if let range = headers["range"], range.lowercased().hasPrefix("bytes=") {
            let spec = range.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
            let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 {
                if parts[0].isEmpty, let suffix = Int64(parts[1]) {
                    start = max(0, size - suffix)
                } else if let s = Int64(parts[0]) {
                    start = s
                    if let e = Int64(parts[1]) { end = min(e, size - 1) }
                }
                partial = true
            }
        }
        if size == 0 || start > end || start >= size {
            return sendRaw(conn, "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(size)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", close: true)
        }

        let length = end - start + 1
        let mime = NetUtils.mimeType(forExtension: file.pathExtension)
        var h = partial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
        h += "Content-Type: \(mime)\r\n"
        h += "Content-Length: \(length)\r\n"
        if partial { h += "Content-Range: bytes \(start)-\(end)/\(size)\r\n" }
        h += "Accept-Ranges: bytes\r\n"
        h += "Connection: close\r\n"
        h += "Server: Shasha/1.0 UPnP/1.0 DLNADOC/1.50\r\n"
        if !path.hasPrefix("/sub/") {
            h += "transferMode.dlna.org: Streaming\r\n"
            h += "contentFeatures.dlna.org: DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000\r\n"
            if let cp = captionPath, let host = headers["host"] {
                h += "CaptionInfo.sec: http://\(host)\(cp)\r\n"
            }
        }
        h += "\r\n"

        conn.send(content: Data(h.utf8), completion: .contentProcessed { [weak self] err in
            guard err == nil, method == "GET" else { conn.cancel(); return }
            guard let fh = try? FileHandle(forReadingFrom: file) else { conn.cancel(); return }
            do { try fh.seek(toOffset: UInt64(start)) } catch { try? fh.close(); conn.cancel(); return }
            self?.stream(conn, fh, remaining: length)
        })
    }

    private func stream(_ conn: NWConnection, _ fh: FileHandle, remaining: Int64) {
        if remaining <= 0 {
            try? fh.close()
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
            return
        }
        let chunk = Int(min(remaining, 512 * 1024))
        let data: Data
        do {
            data = try fh.read(upToCount: chunk) ?? Data()
        } catch {
            try? fh.close(); conn.cancel(); return
        }
        if data.isEmpty { try? fh.close(); conn.cancel(); return }
        conn.send(content: data, completion: .contentProcessed { [weak self] err in
            if err != nil { try? fh.close(); conn.cancel(); return }
            self?.stream(conn, fh, remaining: remaining - Int64(data.count))
        })
    }

    private func sendStatus(_ conn: NWConnection, _ code: Int, _ text: String) {
        sendRaw(conn, "HTTP/1.1 \(code) \(text)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", close: true)
    }

    private func sendRaw(_ conn: NWConnection, _ s: String, close: Bool) {
        conn.send(content: Data(s.utf8), completion: .contentProcessed { _ in if close { conn.cancel() } })
    }
}
