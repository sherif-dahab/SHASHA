import Foundation

struct UPnPError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Sends UPnP AVTransport / RenderingControl commands to a TV.
struct TVController {
    let device: TVDevice

    private static let av = "urn:schemas-upnp-org:service:AVTransport:1"
    private static let rc = "urn:schemas-upnp-org:service:RenderingControl:1"

    func load(media: URL, title: String, mime: String, size: Int64, subtitle: URL?) async throws {
        try? await stop()
        let meta = Self.didl(media: media, title: title, mime: mime, size: size, subtitle: subtitle)
        _ = try await call(Self.av, device.avTransportURL, "SetAVTransportURI", [
            ("InstanceID", "0"),
            ("CurrentURI", media.absoluteString),
            ("CurrentURIMetaData", meta),
        ])
        try await Task.sleep(nanoseconds: 600_000_000)
        try await play()
    }

    func play() async throws {
        _ = try await call(Self.av, device.avTransportURL, "Play", [("InstanceID", "0"), ("Speed", "1")])
    }

    func pause() async throws {
        _ = try await call(Self.av, device.avTransportURL, "Pause", [("InstanceID", "0")])
    }

    func stop() async throws {
        _ = try await call(Self.av, device.avTransportURL, "Stop", [("InstanceID", "0")])
    }

    func seek(to seconds: Double) async throws {
        _ = try await call(Self.av, device.avTransportURL, "Seek", [
            ("InstanceID", "0"), ("Unit", "REL_TIME"), ("Target", NetUtils.upnpTime(seconds)),
        ])
    }

    /// (position, duration) in seconds.
    func position() async throws -> (Double, Double) {
        let xml = try await call(Self.av, device.avTransportURL, "GetPositionInfo", [("InstanceID", "0")])
        return (NetUtils.parseUPnPTime(NetUtils.tag("RelTime", in: xml)),
                NetUtils.parseUPnPTime(NetUtils.tag("TrackDuration", in: xml)))
    }

    /// PLAYING, PAUSED_PLAYBACK, STOPPED, TRANSITIONING, NO_MEDIA_PRESENT
    func transportState() async throws -> String {
        let xml = try await call(Self.av, device.avTransportURL, "GetTransportInfo", [("InstanceID", "0")])
        return NetUtils.tag("CurrentTransportState", in: xml) ?? ""
    }

    func volume() async throws -> Int {
        guard let url = device.renderingControlURL else { throw UPnPError(message: "التلفزيون مش بيدعم التحكم في الصوت") }
        let xml = try await call(Self.rc, url, "GetVolume", [("InstanceID", "0"), ("Channel", "Master")])
        return Int(NetUtils.tag("CurrentVolume", in: xml) ?? "") ?? 0
    }

    func setVolume(_ v: Int) async throws {
        guard let url = device.renderingControlURL else { throw UPnPError(message: "التلفزيون مش بيدعم التحكم في الصوت") }
        _ = try await call(Self.rc, url, "SetVolume", [
            ("InstanceID", "0"), ("Channel", "Master"), ("DesiredVolume", String(max(0, min(100, v)))),
        ])
    }

    // MARK: - SOAP

    private func call(_ service: String, _ url: URL, _ action: String, _ args: [(String, String)]) async throws -> String {
        var body = "<?xml version=\"1.0\" encoding=\"utf-8\"?>"
        body += "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">"
        body += "<s:Body><u:\(action) xmlns:u=\"\(service)\">"
        for (k, v) in args { body += "<\(k)>\(NetUtils.xmlEscape(v))</\(k)>" }
        body += "</u:\(action)></s:Body></s:Envelope>"

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        req.setValue("\"\(service)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        req.httpBody = Data(body.utf8)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let text = String(decoding: data, as: UTF8.self)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let detail = NetUtils.tag("errorDescription", in: text) ?? NetUtils.tag("errorCode", in: text) ?? "HTTP \(status)"
            throw UPnPError(message: "التلفزيون رفض الأمر (\(action)): \(detail)")
        }
        return text
    }

    private static func didl(media: URL, title: String, mime: String, size: Int64, subtitle: URL?) -> String {
        let flags = "DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000"
        let cls = mime.hasPrefix("audio") ? "object.item.audioItem.musicTrack" : "object.item.videoItem"
        var s = "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" "
        s += "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" "
        s += "xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\" "
        s += "xmlns:sec=\"http://www.sec.co.kr/\">"
        s += "<item id=\"0\" parentID=\"-1\" restricted=\"1\">"
        s += "<dc:title>\(NetUtils.xmlEscape(title))</dc:title>"
        s += "<upnp:class>\(cls)</upnp:class>"
        s += "<res protocolInfo=\"http-get:*:\(mime):\(flags)\" size=\"\(size)\">\(NetUtils.xmlEscape(media.absoluteString))</res>"
        if let sub = subtitle {
            s += "<sec:CaptionInfoEx sec:type=\"srt\">\(NetUtils.xmlEscape(sub.absoluteString))</sec:CaptionInfoEx>"
            s += "<sec:CaptionInfo sec:type=\"srt\">\(NetUtils.xmlEscape(sub.absoluteString))</sec:CaptionInfo>"
        }
        s += "</item></DIDL-Lite>"
        return s
    }
}
