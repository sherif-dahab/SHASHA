import Foundation

struct TVDevice: Identifiable, Hashable {
    var id: String { location.absoluteString }
    let name: String
    let model: String
    let location: URL
    let avTransportURL: URL
    let renderingControlURL: URL?
    var host: String { location.host ?? "" }
}

/// Finds DLNA renderers (smart TVs).
///
/// iOS blocks multicast for apps without a special Apple entitlement, so besides the normal
/// SSDP multicast we also send unicast M-SEARCH to every address in the subnet and probe the
/// port Samsung TVs use for their renderer description (9197/dmr).
enum Discovery {
    static let avTransportType = "urn:schemas-upnp-org:service:AVTransport:1"

    static func scan(seconds: Double = 4) async -> [TVDevice] {
        let hosts = NetUtils.subnetHosts()
        async let ssdpLocations = ssdpSweep(hosts: hosts, seconds: seconds)
        async let samsungLocations = probeSamsung(hosts: hosts)
        var locations = Set(await ssdpLocations)
        locations.formUnion(await samsungLocations)

        var devices: [TVDevice] = []
        await withTaskGroup(of: TVDevice?.self) { group in
            for loc in locations { group.addTask { await describe(loc) } }
            for await d in group { if let d = d { devices.append(d) } }
        }
        // Same TV can answer on several URLs; keep one per host.
        var seen = Set<String>()
        return devices
            .sorted { $0.name < $1.name }
            .filter { seen.insert($0.host).inserted }
    }

    /// Tries a single IP typed by the user.
    static func connect(ip: String) async -> TVDevice? {
        let ip = ip.trimmingCharacters(in: .whitespaces)
        for candidate in ["http://\(ip):9197/dmr", "http://\(ip):7676/smp_14_"] {
            if let url = URL(string: candidate), let d = await describe(url) { return d }
        }
        let locs = await ssdpSweep(hosts: [ip], seconds: 2.5)
        for loc in locs { if let d = await describe(loc) { return d } }
        return nil
    }

    // MARK: - SSDP

    private static func ssdpSweep(hosts: [String], seconds: Double) async -> [URL] {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: ssdpSweepBlocking(hosts: hosts, seconds: seconds))
            }
        }
    }

    private static func ssdpSweepBlocking(hosts: [String], seconds: Double) -> [URL] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }

        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = 0 // any port, any address (struct is zeroed)
        let bound = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { return [] }

        var tv = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        func send(to ip: String, multicast: Bool) {
            var msg = "M-SEARCH * HTTP/1.1\r\n"
            msg += multicast ? "HOST: 239.255.255.250:1900\r\n" : "HOST: \(ip):1900\r\n"
            msg += "MAN: \"ssdp:discover\"\r\n"
            if multicast { msg += "MX: 2\r\n" }
            msg += "ST: \(avTransportType)\r\n"
            msg += "USER-AGENT: iOS/15 UPnP/1.1 Shasha/1.0\r\n\r\n"
            let bytes = Array(msg.utf8)
            var dest = sockaddr_in()
            dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            dest.sin_family = sa_family_t(AF_INET)
            dest.sin_port = in_port_t(1900).bigEndian
            guard inet_pton(AF_INET, ip, &dest.sin_addr) == 1 else { return }
            _ = withUnsafePointer(to: &dest) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        var found = Set<URL>()
        var buf = [UInt8](repeating: 0, count: 8192)
        func drain() {
            while true {
                let n = recv(fd, &buf, buf.count, MSG_DONTWAIT)
                if n <= 0 { break }
                if let loc = location(from: String(decoding: buf[0..<n], as: UTF8.self)) { found.insert(loc) }
            }
        }

        // Two passes, since UDP can drop packets.
        for _ in 0..<2 {
            send(to: "239.255.255.250", multicast: true)
            for ip in hosts {
                send(to: ip, multicast: false)
                drain()
            }
        }

        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let n = recv(fd, &buf, buf.count, 0) // blocks up to 250ms
            if n > 0, let loc = location(from: String(decoding: buf[0..<n], as: UTF8.self)) { found.insert(loc) }
        }
        return Array(found)
    }

    private static func location(from response: String) -> URL? {
        for line in response.components(separatedBy: "\r\n") {
            let lower = line.lowercased()
            if lower.hasPrefix("location:") {
                let v = line.dropFirst("location:".count).trimmingCharacters(in: .whitespaces)
                return URL(string: v)
            }
        }
        return nil
    }

    // MARK: - Samsung direct probe

    private static func probeSamsung(hosts: [String]) async -> [URL] {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 3
        config.httpMaximumConnectionsPerHost = 1
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var result: [URL] = []
        await withTaskGroup(of: URL?.self) { group in
            for ip in hosts {
                group.addTask {
                    guard let url = URL(string: "http://\(ip):9197/dmr") else { return nil }
                    guard let (data, resp) = try? await session.data(from: url),
                          (resp as? HTTPURLResponse)?.statusCode == 200,
                          String(decoding: data, as: UTF8.self).contains("AVTransport") else { return nil }
                    return url
                }
            }
            for await u in group { if let u = u { result.append(u) } }
        }
        return result
    }

    // MARK: - Device description

    static func describe(_ location: URL) async -> TVDevice? {
        var req = URLRequest(url: location)
        req.timeoutInterval = 4
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        let parser = DescriptionParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse() || !parser.services.isEmpty else { return nil }

        let base = parser.urlBase.flatMap { URL(string: $0) } ?? location
        func resolve(_ s: String) -> URL? {
            if s.lowercased().hasPrefix("http") { return URL(string: s) }
            return URL(string: s, relativeTo: base)?.absoluteURL
        }
        guard let av = parser.services.first(where: { $0.type.contains("AVTransport") }),
              let avURL = resolve(av.control) else { return nil }
        let rc = parser.services.first(where: { $0.type.contains("RenderingControl") }).flatMap { resolve($0.control) }
        let name = parser.friendlyName.isEmpty ? (location.host ?? "TV") : parser.friendlyName
        return TVDevice(name: name, model: parser.modelName, location: location,
                        avTransportURL: avURL, renderingControlURL: rc)
    }
}

private final class DescriptionParser: NSObject, XMLParserDelegate {
    struct Service { var type = ""; var control = "" }
    var friendlyName = ""
    var modelName = ""
    var urlBase: String?
    var services: [Service] = []

    private var text = ""
    private var current: Service?

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        if local(name) == "service" { current = Service() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch local(name) {
        case "friendlyName": if friendlyName.isEmpty { friendlyName = v }
        case "modelName": if modelName.isEmpty { modelName = v }
        case "URLBase": urlBase = v
        case "serviceType": current?.type = v
        case "controlURL": current?.control = v
        case "service":
            if let c = current { services.append(c) }
            current = nil
        default: break
        }
        text = ""
    }

    private func local(_ n: String) -> String {
        n.split(separator: ":").last.map(String.init) ?? n
    }
}
