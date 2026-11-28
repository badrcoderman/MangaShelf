import Foundation
import CryptoKit

public enum TranslationTargetLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case arabic = "ar"
    case english = "en"
    case japanese = "ja"
    case korean = "ko"
    case chinese = "zh"

    public var id: String { rawValue }
    public var languageCode: String { rawValue }
}

public struct NormalizedRectBox: Codable, Equatable, Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = max(0, min(1, x.isFinite ? x : 0))
        self.y = max(0, min(1, y.isFinite ? y : 0))
        self.width = max(0, min(1, width.isFinite ? width : 0))
        self.height = max(0, min(1, height.isFinite ? height : 0))
    }

    /// Converts Vision normalized coordinates (origin bottom-left) to SwiftUI top-left space.
    public static func fromVisionNormalized(x: Double, y: Double, width: Double, height: Double) -> Self {
        let clampedW = max(0, min(1, width))
        let clampedH = max(0, min(1, height))
        let topY = max(0, min(1, 1.0 - y - clampedH))
        return NormalizedRectBox(x: x, y: topY, width: clampedW, height: clampedH)
    }
}

public struct RecognizedTextRegion: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let bounds: NormalizedRectBox
    public let sourceText: String
    public let confidence: Double
    public let detectedLanguage: String?

    public init(id: UUID = UUID(), bounds: NormalizedRectBox, sourceText: String,
                confidence: Double, detectedLanguage: String? = nil) {
        self.id = id
        self.bounds = bounds
        self.sourceText = sourceText
        self.confidence = confidence
        self.detectedLanguage = detectedLanguage
    }
}

public struct TranslatedRegion: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let region: RecognizedTextRegion
    public let translatedText: String
    public let targetLanguage: TranslationTargetLanguage
    public let providerName: String

    public init(id: UUID = UUID(), region: RecognizedTextRegion, translatedText: String,
                targetLanguage: TranslationTargetLanguage, providerName: String) {
        self.id = id
        self.region = region
        self.translatedText = translatedText
        self.targetLanguage = targetLanguage
        self.providerName = providerName
    }
}

public struct PageTranslationResult: Codable, Equatable, Sendable {
    public let pageDigest: String
    public let targetLanguage: TranslationTargetLanguage
    public let createdAt: Date
    public let regions: [TranslatedRegion]

    public init(pageDigest: String, targetLanguage: TranslationTargetLanguage,
                createdAt: Date = Date(), regions: [TranslatedRegion]) {
        self.pageDigest = pageDigest
        self.targetLanguage = targetLanguage
        self.createdAt = createdAt
        self.regions = regions
    }
}

/// Persistent SHA-256 keyed cache for OCR & page translations so revisiting pages is instant.
public actor TranslationCacheStore {
    private let directory: URL
    private let manager = FileManager.default
    private let maximumEntries = 500

    public init(directory: URL) {
        self.directory = directory
    }

    public static func cacheKey(pageData: Data, targetLanguage: TranslationTargetLanguage) -> String {
        let digest = SHA256.hash(data: pageData).map { String(format: "%02x", $0) }.joined()
        return "\(digest)-\(targetLanguage.rawValue)"
    }

    public func load(pageData: Data, targetLanguage: TranslationTargetLanguage) -> PageTranslationResult? {
        let key = Self.cacheKey(pageData: pageData, targetLanguage: targetLanguage)
        let url = fileURL(forKey: key)
        guard let bytes = try? Data(contentsOf: url), bytes.count <= 2 * 1024 * 1024 else { return nil }
        return try? JSONDecoder().decode(PageTranslationResult.self, from: bytes)
    }

    public func save(_ result: PageTranslationResult, pageData: Data) throws {
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let key = Self.cacheKey(pageData: pageData, targetLanguage: result.targetLanguage)
        let encoded = try JSONEncoder().encode(result)
        guard encoded.count <= 2 * 1024 * 1024 else { return }
        try encoded.write(to: fileURL(forKey: key), options: .atomic)
        pruneIfNeeded()
    }

    public func clear() throws {
        if manager.fileExists(atPath: directory.path) {
            try manager.removeItem(at: directory)
        }
    }

    private func fileURL(forKey key: String) -> URL {
        let safe = key.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return directory.appendingPathComponent(safe + ".json")
    }

    private func pruneIfNeeded() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let urls = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return }
        let files = urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        guard files.count > maximumEntries else { return }
        let sorted = files.sorted {
            let lhs = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rhs = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lhs < rhs
        }
        for file in sorted.prefix(files.count - maximumEntries) {
            try? manager.removeItem(at: file)
        }
    }
}
