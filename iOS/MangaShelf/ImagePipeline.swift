import Foundation
import UIKit
import ImageIO
import CryptoKit
import ReaderCore

/// Unified memory + disk downsampling pipeline replacing raw AsyncImage and ad-hoc cover caches.
/// Handles ImageIO downsampling, in-flight deduplication, memory-warning eviction, and ±2 prefetching.
actor ImagePipeline {
    static let shared = ImagePipeline()

    private let memoryCache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage, Error>] = [:]
    private let diskDirectory: URL
    private let maxDiskBytes: Int64 = 180 * 1024 * 1024
    private var revision = UUID()
    private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?

    init() {
        memoryCache.totalCostLimit = 96 * 1024 * 1024
        memoryCache.countLimit = 180
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        diskDirectory = base.appendingPathComponent("MangaShelf/ImagePipeline", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.evictMemory() }
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    func evictMemory() {
        revision = UUID()
        memoryCache.removeAllObjects()
    }

    func clearAll() {
        revision = UUID()
        memoryCache.removeAllObjects()
        for (_, task) in inFlight { task.cancel() }
        inFlight.removeAll()
        try? FileManager.default.removeItem(at: diskDirectory)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
    }

    func image(url: String, maxPixelDimension: Int = 720, headers: [String: String] = [:]) async throws -> UIImage {
        let cacheKey = "\(url)#\(maxPixelDimension)"
        if let hit = memoryCache.object(forKey: cacheKey as NSString) {
            return hit
        }
        if let existing = inFlight[cacheKey] {
            return try await existing.value
        }

        let startedRevision = revision
        let diskURL = cacheFileURL(for: cacheKey)
        let task = Task<UIImage, Error> {
            if let diskData = try? Data(contentsOf: diskURL), !diskData.isEmpty {
                let image = try Self.downsample(data: diskData, maxPixelDimension: maxPixelDimension)
                return image
            }
            let data = try await fetchRemoteBytes(url: url, headers: headers)
            try Task.checkCancellation()
            let image = try Self.downsample(data: data, maxPixelDimension: maxPixelDimension)
            try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
            try? data.write(to: diskURL, options: .atomic)
            return image
        }

        inFlight[cacheKey] = task
        defer { inFlight[cacheKey] = nil }

        let decoded = try await task.value
        if revision == startedRevision {
            let cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
            memoryCache.setObject(decoded, forKey: cacheKey as NSString, cost: max(1, cost))
        }
        Task.detached(priority: .background) { [weak self] in
            await self?.trimDiskIfNeeded()
        }
        return decoded
    }

    func decodedImage(key: String, maxPixelDimension: Int, loader: @Sendable @escaping () async throws -> Data) async throws -> UIImage {
        let cacheKey = "\(key)#\(maxPixelDimension)"
        if let hit = memoryCache.object(forKey: cacheKey as NSString) {
            return hit
        }
        if let existing = inFlight[cacheKey] {
            return try await existing.value
        }
        let startedRevision = revision
        let task = Task<UIImage, Error> {
            let bytes = try await loader()
            try Task.checkCancellation()
            return try Self.downsample(data: bytes, maxPixelDimension: maxPixelDimension)
        }
        inFlight[cacheKey] = task
        defer { inFlight[cacheKey] = nil }

        let decoded = try await task.value
        if revision == startedRevision {
            let cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
            memoryCache.setObject(decoded, forKey: cacheKey as NSString, cost: max(1, cost))
        }
        return decoded
    }

    func prefetch(urls: [String], around index: Int, radius: Int = 2, maxPixelDimension: Int = 1280) {
        guard !urls.isEmpty else { return }
        let start = max(0, index - radius)
        let end = min(urls.count - 1, index + radius)
        guard start <= end else { return }
        for idx in start...end where idx != index {
            let url = urls[idx]
            Task.detached(priority: .utility) {
                _ = try? await ImagePipeline.shared.image(url: url, maxPixelDimension: maxPixelDimension)
            }
        }
    }

    nonisolated static func downsample(data: Data, maxPixelDimension: Int) throws -> UIImage {
        let limit = max(32, min(4096, maxPixelDimension))
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else {
            throw ReaderFailure(L10n.string("This image format is unavailable or the image is damaged."))
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) {
            return UIImage(cgImage: cgImage)
        }
        guard let fallback = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary) else {
            throw ReaderFailure(L10n.string("This image format is unavailable or the image is damaged."))
        }
        return UIImage(cgImage: fallback)
    }

    private func cacheFileURL(for cacheKey: String) -> URL {
        let hash = SHA256.hash(data: Data(cacheKey.utf8)).map { String(format: "%02x", $0) }.joined()
        return diskDirectory.appendingPathComponent(hash + ".img")
    }

    private func fetchRemoteBytes(url: String, headers: [String: String]) async throws -> Data {
        if headers.isEmpty {
            return try await SecureHTTP().get(url)
        }
        guard let parsed = URL(string: url), ["https", "http"].contains(parsed.scheme?.lowercased() ?? "") else {
            throw ReaderFailure(L10n.string("A HTTPS URL without credentials or a custom port is required."))
        }
        var req = URLRequest(url: parsed)
        for (key, value) in headers { req.setValue(value, forHTTPHeaderField: key) }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), data.count <= 32 * 1024 * 1024 else {
            throw ReaderFailure(L10n.string("Could not download the image."))
        }
        return data
    }

    private func trimDiskIfNeeded() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentAccessDateKey, .isRegularFileKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: diskDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return }

        var records: [(url: URL, size: Int64, accessed: Date)] = []
        var totalSize: Int64 = 0
        for item in items {
            guard let values = try? item.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            totalSize += size
            records.append((item, size, values.contentAccessDate ?? .distantPast))
        }
        guard totalSize > maxDiskBytes else { return }
        let sorted = records.sorted { $0.accessed < $1.accessed }
        for entry in sorted where totalSize > maxDiskBytes {
            try? FileManager.default.removeItem(at: entry.url)
            totalSize -= entry.size
        }
    }
}
