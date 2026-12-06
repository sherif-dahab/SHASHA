import Foundation
import AVFoundation
import UIKit

struct MediaItem: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let size: Int64
    let added: Date
    var subtitle: URL?

    var title: String { url.deletingPathExtension().lastPathComponent }
    var ext: String { url.pathExtension.uppercased() }
    var mime: String { NetUtils.mimeType(forExtension: url.pathExtension) }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
}

enum Library {
    static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mkv", "avi", "mov", "ts", "m2ts", "mts", "webm", "wmv", "flv", "mpg", "mpeg", "3gp", "mp3", "m4a",
    ]

    static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static func load() -> [MediaItem] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .creationDateKey, .isRegularFileKey]
        guard let all = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles]) else { return [] }
        let srts = Dictionary(
            all.filter { $0.pathExtension.lowercased() == "srt" }
                .map { ($0.deletingPathExtension().lastPathComponent.lowercased(), $0) },
            uniquingKeysWith: { a, _ in a })

        return all.compactMap { url -> MediaItem? in
            guard videoExtensions.contains(url.pathExtension.lowercased()),
                  let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { return nil }
            let base = url.deletingPathExtension().lastPathComponent.lowercased()
            return MediaItem(url: url, size: Int64(v.fileSize ?? 0), added: v.creationDate ?? .distantPast,
                             subtitle: srts[base])
        }
        .sorted { $0.added > $1.added }
    }

    /// Copies an external file (Files app, share sheet) into the library.
    static func importFile(_ src: URL) throws -> URL {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }

        // Already inside our folder (opened in place from "On My iPhone > Shasha").
        if src.standardizedFileURL.deletingLastPathComponent().path == folder.standardizedFileURL.path { return src }

        var dest = folder.appendingPathComponent(src.lastPathComponent)
        let fm = FileManager.default
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            let name = src.deletingPathExtension().lastPathComponent
            dest = folder.appendingPathComponent("\(name) (\(n))").appendingPathExtension(src.pathExtension)
            n += 1
        }
        let coordinator = NSFileCoordinator()
        var coordErr: NSError?
        var copyErr: Error?
        coordinator.coordinate(readingItemAt: src, options: .withoutChanges, error: &coordErr) { readURL in
            do { try fm.copyItem(at: readURL, to: dest) } catch { copyErr = error }
        }
        if let e = coordErr ?? copyErr { throw e }
        // Inbox copies from "Open in…" are ours to clean up.
        if src.path.contains("/Inbox/") { try? fm.removeItem(at: src) }
        return dest
    }

    static func delete(_ item: MediaItem) {
        try? FileManager.default.removeItem(at: item.url)
        if let s = item.subtitle { try? FileManager.default.removeItem(at: s) }
    }
}

/// Thumbnails for formats AVFoundation can read (MP4/MOV/M4V). MKV etc. show a placeholder.
actor ThumbnailCache {
    static let shared = ThumbnailCache()
    private var cache: [URL: UIImage] = [:]
    private var failed: Set<URL> = []

    func image(for url: URL) async -> UIImage? {
        if let img = cache[url] { return img }
        if failed.contains(url) { return nil }
        guard ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased()) else { failed.insert(url); return nil }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 320, height: 180)
        let img: UIImage? = await withCheckedContinuation { cont in
            gen.generateCGImagesAsynchronously(forTimes: [NSValue(time: CMTime(seconds: 60, preferredTimescale: 600))]) { _, cg, _, _, _ in
                cont.resume(returning: cg.map { UIImage(cgImage: $0) })
            }
        }
        if let img = img { cache[url] = img } else { failed.insert(url) }
        return img
    }
}
