import AppKit
import ImageIO
import SwiftUI

/// Tạo ảnh thu nhỏ ngoài luồng chính và lưu tạm trong bộ nhớ (SC-103).
actor ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()

    init() { cache.countLimit = 600 }

    func image(for url: URL, maxPixel: Int, modified: Date?) -> NSImage? {
        let key = "\(url.path)|\(maxPixel)|\(modified?.timeIntervalSince1970 ?? 0)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(image, forKey: key)
        return image
    }
}

/// Ảnh thu nhỏ tải nền, giữ đúng tỉ lệ (`scaledToFit`).
struct AsyncThumbnail: View {
    let url: URL?
    var maxPixel: Int = 480
    var fill = false
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: fill ? .fill : .fit)
            } else if failed || url == nil {
                Image(systemName: "photo")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .clipped()
        .task(id: taskKey) { await load() }
    }

    private var taskKey: String {
        guard let url else { return "" }
        let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return "\(url.path)|\(mod?.timeIntervalSince1970 ?? 0)"
    }

    private func load() async {
        guard let url else { image = nil; return }
        let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let result = await ThumbnailCache.shared.image(for: url, maxPixel: maxPixel, modified: mod)
        if Task.isCancelled { return }
        image = result
        failed = result == nil
    }
}

/// Ảnh kích thước gốc, đọc ngoài luồng chính.
struct FullImage: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                ProgressView()
            }
        }
        .task(id: url) {
            let u = url
            let loaded = await Task.detached(priority: .userInitiated) { NSImage(contentsOf: u) }.value
            image = loaded
        }
    }
}
