import Foundation
import CryptoKit
import CSafeArchive

/// Reads Mihon / Tachiyomi `.tachibk` and `.proto.gz` gzip-compressed Protobuf backups
/// using CSafeArchive bounded gzip inflation and streaming wire field iteration.
public enum MihonBackup {
    public static let maximumCompressedBytes = 32 * 1024 * 1024
    public static let maximumUncompressedBytes = 64 * 1024 * 1024

    public struct DecodedMihonBackup: Equatable, Sendable {
        public let categories: [LibraryCategory]
        public let series: [SavedSeries]
        public let sources: [Int64: String]
        public let trackingLinkCount: Int
    }

    public static func inspect(_ archive: URL) throws -> UnifiedBackupInspection {
        try readArchive(archive)
    }

    static func readArchive(_ archive: URL) throws -> UnifiedBackupInspection {
        try Task.checkCancellation()
        let rawData = try BackupIO.read(archive, maximum: maximumCompressedBytes)
        let archiveSHA256 = UnifiedBackup.hash(rawData)
        let payload = try decodeGzipIfNeeded(rawData)
        let decoded = try parse(protobuf: payload)

        var online = OnlineState()
        online.series = decoded.series
        var library = LibraryState()
        library.categories = decoded.categories
        try library.validate()
        try online.validate()

        let manifest = UnifiedBackupManifest(
            version: 1,
            schemaVersion: 2,
            createdAt: Date(),
            options: UnifiedBackupOptions(includeLocalMedia: false, includeDownloadedPages: false),
            entries: [
                UnifiedBackupEntry(
                    path: "online.json",
                    size: Int64(max(1, payload.count)),
                    sha256: UnifiedBackup.hash(payload)
                )
            ]
        )

        return UnifiedBackupInspection(
            archiveURL: archive,
            archiveSHA256: archiveSHA256,
            manifest: manifest,
            library: library,
            online: online,
            preferences: UnifiedBackupPreferences(),
            pageLists: [:],
            format: .mihonTachibk
        )
    }

    public static func decodeGzipIfNeeded(_ input: Data) throws -> Data {
        guard input.count <= maximumCompressedBytes else {
            throw UnifiedBackupError.exceededLimits
        }
        guard input.starts(with: [0x1f, 0x8b]) else { return input }
        var output = Data(count: maximumUncompressedBytes)
        var written = 0
        let status = input.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { target in
                ms_gzip_decode(
                    source.bindMemory(to: UInt8.self).baseAddress,
                    source.count,
                    target.bindMemory(to: UInt8.self).baseAddress,
                    maximumUncompressedBytes,
                    &written
                )
            }
        }
        guard status == MS_OK, written > 0, written <= maximumUncompressedBytes else {
            throw status == MS_LIMIT ? UnifiedBackupError.exceededLimits : UnifiedBackupError.invalidArchive
        }
        return output.prefix(written)
    }

    public static func parse(protobuf data: Data) throws -> DecodedMihonBackup {
        let fields = try decodeFields(data)
        var categories: [LibraryCategory] = []
        var sources: [Int64: String] = [:]
        var mangaPayloads: [Data] = []

        for field in fields {
            try Task.checkCancellation()
            switch field.number {
            case 1 where field.wire == 2:
                mangaPayloads.append(field.data)
            case 2 where field.wire == 2:
                if let name = try parseCategoryName(field.data), !name.isEmpty {
                    let id = deterministicUUID(seed: "mihon-category:" + name.lowercased())
                    if !categories.contains(where: { $0.id == id }) {
                        categories.append(LibraryCategory(id: id, name: String(name.prefix(128))))
                    }
                }
            case 100, 101:
                if field.wire == 2, let src = try parseSource(field.data) {
                    sources[src.id] = src.name
                }
            default:
                break
            }
        }

        var savedSeries: [SavedSeries] = []
        var seenSeriesIDs = Set<String>()
        var trackingCount = 0

        for rawManga in mangaPayloads {
            try Task.checkCancellation()
            let parsed = try parseManga(rawManga, categories: categories, sources: sources)
            trackingCount += parsed.trackingCount
            guard seenSeriesIDs.insert(parsed.saved.id).inserted else { continue }
            savedSeries.append(parsed.saved)
            if savedSeries.count >= 20_000 { break }
        }

        return DecodedMihonBackup(
            categories: categories,
            series: savedSeries,
            sources: sources,
            trackingLinkCount: trackingCount
        )
    }

    private struct RawField {
        let number: UInt32
        let wire: UInt32
        let integer: UInt64
        let data: Data
    }

    private static func decodeFields(_ data: Data) throws -> [RawField] {
        guard !data.isEmpty else { return [] }
        return try data.withUnsafeBytes { buffer in
            var cursor = 0
            var field = ms_pb_field()
            var result: [RawField] = []
            while cursor < buffer.count {
                let status = ms_pb_next(buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count, &cursor, &field)
                guard status == MS_OK else {
                    throw UnifiedBackupError.invalidArchive
                }
                guard result.count < 250_000 else {
                    throw UnifiedBackupError.exceededLimits
                }
                let payload = field.bytes.map { Data(bytes: $0, count: field.length) } ?? Data()
                result.append(RawField(number: field.number, wire: field.wire_type, integer: field.integer, data: payload))
            }
            return result
        }
    }

    private static func parseCategoryName(_ data: Data) throws -> String? {
        for field in try decodeFields(data) where field.number == 1 && field.wire == 2 {
            return String(data: field.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static func parseSource(_ data: Data) throws -> (id: Int64, name: String)? {
        var name = ""
        var sourceID: Int64?
        for field in try decodeFields(data) {
            if field.number == 1 && field.wire == 2 {
                name = String(data: field.data, encoding: .utf8) ?? ""
            } else if field.number == 2 && field.wire == 0 {
                sourceID = Int64(bitPattern: field.integer)
            }
        }
        guard let sourceID else { return nil }
        return (id: sourceID, name: name)
    }

    private struct RawChapter {
        var url: String = ""
        var name: String = ""
        var scanlator: String = ""
        var read: Bool = false
        var bookmark: Bool = false
        var lastPageRead: Int = 0
        var dateUpload: Date?
        var chapterNumber: Double?
        var sourceOrder: Int64 = 0
    }

    private static func parseManga(
        _ data: Data,
        categories: [LibraryCategory],
        sources: [Int64: String]
    ) throws -> (saved: SavedSeries, trackingCount: Int) {
        var sourceNum: Int64 = 0
        var url = ""
        var title = ""
        var author = ""
        var artist = ""
        var synopsis = ""
        var genres: [String] = []
        var statusInt: UInt64 = 0
        var thumbnailURL: String?
        var dateAdded: Date = Date()
        var favorite = true
        var categoryIndices: [Int] = []
        var rawChapters: [RawChapter] = []
        var trackingCount = 0

        for field in try decodeFields(data) {
            switch field.number {
            case 1 where field.wire == 0: sourceNum = Int64(bitPattern: field.integer)
            case 2 where field.wire == 2: url = String(data: field.data, encoding: .utf8) ?? ""
            case 3 where field.wire == 2: title = String(data: field.data, encoding: .utf8) ?? ""
            case 4 where field.wire == 2: artist = String(data: field.data, encoding: .utf8) ?? ""
            case 5 where field.wire == 2: author = String(data: field.data, encoding: .utf8) ?? ""
            case 6 where field.wire == 2: synopsis = String(data: field.data, encoding: .utf8) ?? ""
            case 7 where field.wire == 2:
                if let tag = String(data: field.data, encoding: .utf8), !tag.isEmpty {
                    genres.append(tag)
                }
            case 8 where field.wire == 0: statusInt = field.integer
            case 9 where field.wire == 2:
                let candidate = String(data: field.data, encoding: .utf8) ?? ""
                if HTTPSPolicy.accepts(candidate) { thumbnailURL = candidate }
            case 13 where field.wire == 0:
                if let d = normalizeMillis(field.integer) { dateAdded = d }
            case 16 where field.wire == 2:
                rawChapters.append(try parseChapter(field.data))
            case 17:
                if field.wire == 0 {
                    categoryIndices.append(Int(clamping: field.integer))
                } else if field.wire == 2 {
                    categoryIndices.append(contentsOf: decodePackedVarints(field.data))
                }
            case 18 where field.wire == 2:
                trackingCount += 1
            case 100 where field.wire == 0:
                favorite = field.integer != 0
            default:
                break
            }
        }

        let sourceID = String(sourceNum)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let seriesID = deterministicSeriesID(sourceID: sourceID, url: url, title: cleanTitle)
        var authors: [String] = []
        for rawAuthor in [author, artist] {
            let trimmed = rawAuthor.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !authors.contains(trimmed) { authors.append(trimmed) }
        }

        let series = MangaSeries(
            id: seriesID,
            title: String((cleanTitle.isEmpty ? "Mihon Manga" : cleanTitle).prefix(512)),
            synopsis: synopsis,
            coverURL: thumbnailURL,
            authors: authors,
            tags: Array(genres.prefix(64)),
            status: mapStatus(statusInt),
            sourceID: sourceID,
            sourceURL: url.isEmpty ? nil : url,
            sourceLanguage: nil,
            sourceMetadataJSON: nil
        )

        var saved = SavedSeries(series: series)
        saved.inLibrary = favorite
        saved.addedAt = dateAdded
        for idx in categoryIndices where categories.indices.contains(idx) {
            saved.categories.insert(categories[idx].id)
        }

        let sortedChapters = rawChapters.sorted { lhs, rhs in
            if lhs.sourceOrder != rhs.sourceOrder { return lhs.sourceOrder > rhs.sourceOrder }
            let ln = lhs.chapterNumber ?? -1
            let rn = rhs.chapterNumber ?? -1
            if ln != rn { return ln > rn }
            return lhs.url > rhs.url
        }

        var seenChapterIDs = Set<String>()
        var chapters: [MangaChapter] = []
        var progress: [String: ChapterProgress] = [:]

        for raw in sortedChapters {
            let chID = deterministicChapterID(seriesID: seriesID, url: raw.url, name: raw.name)
            guard seenChapterIDs.insert(chID).inserted else { continue }
            let numberText: String? = raw.chapterNumber.flatMap { value in
                guard value >= 0 else { return nil }
                return value.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(value)) : String(value)
            }
            let chapter = MangaChapter(
                id: chID,
                seriesID: seriesID,
                title: String(raw.name.prefix(512)),
                number: numberText,
                volume: nil,
                language: "",
                group: String(raw.scanlator.prefix(256)),
                publishedAt: raw.dateUpload,
                externalURL: nil,
                sourceURL: raw.url.isEmpty ? nil : raw.url,
                sourceMetadataJSON: nil
            )
            chapters.append(chapter)

            if raw.read || raw.lastPageRead > 0 || raw.bookmark {
                let clampedPage = min(4095, max(0, raw.lastPageRead))
                let resolvedPageCount = (clampedPage > 0 || raw.bookmark) ? (clampedPage + 1) : 0
                var chProgress = ChapterProgress()
                chProgress.read = raw.read
                chProgress.pageCount = resolvedPageCount
                chProgress.page = clampedPage
                if raw.bookmark && resolvedPageCount > 0 {
                    chProgress.bookmarks.insert(clampedPage)
                }
                if raw.read { chProgress.lastReadAt = dateAdded }
                progress[chID] = chProgress
            }
        }

        saved.chapters = chapters
        saved.progress = progress
        _ = sources // Reserved for extended repository reporting.
        return (saved, trackingCount)
    }

    private static func parseChapter(_ data: Data) throws -> RawChapter {
        var chapter = RawChapter()
        for field in try decodeFields(data) {
            switch field.number {
            case 1 where field.wire == 2:
                chapter.url = String(data: field.data, encoding: .utf8) ?? ""
            case 2 where field.wire == 2:
                chapter.name = String(data: field.data, encoding: .utf8) ?? ""
            case 3 where field.wire == 2:
                chapter.scanlator = String(data: field.data, encoding: .utf8) ?? ""
            case 4 where field.wire == 0:
                chapter.read = field.integer != 0
            case 5 where field.wire == 0:
                chapter.bookmark = field.integer != 0
            case 6 where field.wire == 0:
                chapter.lastPageRead = Int(clamping: field.integer)
            case 8 where field.wire == 0:
                chapter.dateUpload = normalizeMillis(field.integer)
            case 9 where field.wire == 5:
                let bitPattern = UInt32(truncatingIfNeeded: field.integer)
                let floatVal = Float(bitPattern: bitPattern)
                if floatVal.isFinite { chapter.chapterNumber = Double(floatVal) }
            case 10 where field.wire == 0:
                chapter.sourceOrder = Int64(bitPattern: field.integer)
            default:
                break
            }
        }
        return chapter
    }

    private static func decodePackedVarints(_ data: Data) -> [Int] {
        var values: [Int] = []
        var current: UInt64 = 0
        var shift: UInt64 = 0
        for byte in data {
            current |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                values.append(Int(clamping: current))
                current = 0
                shift = 0
            } else {
                shift += 7
                if shift >= 64 { break }
            }
        }
        return values
    }

    private static func normalizeMillis(_ raw: UInt64) -> Date? {
        guard raw > 0 else { return nil }
        let seconds = raw > 10_000_000_000 ? Double(raw) / 1000.0 : Double(raw)
        return Date(timeIntervalSince1970: seconds)
    }

    private static func mapStatus(_ value: UInt64) -> String {
        switch value {
        case 1: return "ongoing"
        case 2, 4: return "completed"
        case 5: return "cancelled"
        case 6: return "hiatus"
        default: return ""
        }
    }

    private static func deterministicUUID(seed: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(seed.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = uuid_t(
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        )
        return UUID(uuid: uuid)
    }

    private static func deterministicSeriesID(sourceID: String, url: String, title: String) -> String {
        let seed = "mihon-series:\(sourceID)|\(url)|\(title)"
        return deterministicUUID(seed: seed).uuidString.lowercased()
    }

    private static func deterministicChapterID(seriesID: String, url: String, name: String) -> String {
        let seed = "mihon-chapter:\(seriesID)|\(url)|\(name)"
        return deterministicUUID(seed: seed).uuidString.lowercased()
    }
}
