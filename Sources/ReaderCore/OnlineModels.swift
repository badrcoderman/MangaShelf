import Foundation

public struct MangaSeries: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var synopsis: String
    public var coverURL: String?
    public var authors: [String]
    public var tags: [String]
    public var status: String
    public var sourceID: String
    /// Opaque URL returned by the extension, distinct from our storage identifier.
    /// Optional so libraries saved before this field was added still decode.
    public var sourceURL: String?
    /// Language of the individual extension source, independent of UI and browse preferences.
    /// Older libraries may not contain this metadata.
    public var sourceLanguage: String?
    /// Versioned, opaque source state (including SManga.memo). Never use this as a URL or storage identifier.
    public var sourceMetadataJSON: String?
    public init(id: String, title: String, synopsis: String = "", coverURL: String? = nil,
                authors: [String] = [], tags: [String] = [], status: String = "", sourceID: String = "mangadex",
                sourceURL: String? = nil, sourceLanguage: String? = nil, sourceMetadataJSON: String? = nil) {
        self.id = id; self.title = title; self.synopsis = synopsis; self.coverURL = coverURL
        self.authors = authors; self.tags = tags; self.status = status; self.sourceID = sourceID
        self.sourceURL = sourceURL
        self.sourceLanguage = sourceLanguage
        self.sourceMetadataJSON = sourceMetadataJSON
    }

    public func chapterLanguage(preference: String) -> String {
        sourceID == "mangadex" ? preference : (sourceLanguage ?? "")
    }

    public func requireSourceURL() throws -> String {
        guard let sourceURL, !sourceURL.isEmpty else {
            throw ReaderFailure(ReaderText.string("Invalid source title."))
        }
        return sourceURL
    }
}

public struct MangaChapter: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let seriesID: String
    public var title: String
    public var number: String?
    public var volume: String?
    public var language: String
    public var group: String
    public var publishedAt: Date?
    public var externalURL: String?
    /// Extension lookup URL; externalURL instead denotes a publisher-only chapter.
    public var sourceURL: String?
    public var sourceMetadataJSON: String?
    public var displayTitle: String {
        let label = number.map { ReaderText.format("Chapter %@", String(describing: $0)) } ?? ReaderText.string("Chapter")
        return title.isEmpty ? label : label + " — " + title
    }
    public init(id: String, seriesID: String, title: String = "", number: String? = nil,
                volume: String? = nil, language: String = "ar", group: String = "", publishedAt: Date? = nil,
                externalURL: String? = nil, sourceURL: String? = nil, sourceMetadataJSON: String? = nil) {
        self.id = id; self.seriesID = seriesID; self.title = title; self.number = number; self.volume = volume
        self.language = language; self.group = group; self.publishedAt = publishedAt; self.externalURL = externalURL
        self.sourceURL = sourceURL
        self.sourceMetadataJSON = sourceMetadataJSON
    }

    public func requireSourceURL() throws -> String {
        guard let sourceURL, !sourceURL.isEmpty else {
            throw ReaderFailure(ReaderText.string("Invalid source page URL."))
        }
        return sourceURL
    }
}

public struct ChapterPages: Codable, Sendable {
    public let chapterID: String
    public let urls: [String]
    public let sourceMetadataJSON: [String?]?
    public init(chapterID: String, urls: [String], sourceMetadataJSON: [String?]? = nil) throws {
        guard (UUID(uuidString: chapterID) != nil || (!chapterID.isEmpty && chapterID.count <= 256)),
              !urls.isEmpty, urls.count <= 4096,
              sourceMetadataJSON.map({ $0.count == urls.count && $0.allSatisfy({ ($0?.utf8.count ?? 0) <= 256 * 1024 }) }) ?? true,
              urls.allSatisfy(HTTPSPolicy.accepts) else { throw ReaderFailure(ReaderText.string("Invalid chapter page list.")) }
        self.chapterID = chapterID; self.urls = urls
        self.sourceMetadataJSON = sourceMetadataJSON
    }
}

public struct ChapterProgress: Codable, Equatable, Sendable {
    public var page = 0
    public var webtoonOffset: Double = 0
    public var pageCount = 0
    public var read = false
    public var bookmarks = Set<Int>()
    public var lastReadAt: Date?
    public init() {}
    private enum CodingKeys: String, CodingKey { case page, webtoonOffset, pageCount, read, bookmarks, lastReadAt }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        page = try values.decodeIfPresent(Int.self, forKey: .page) ?? 0
        webtoonOffset = try values.decodeIfPresent(Double.self, forKey: .webtoonOffset) ?? 0
        pageCount = try values.decodeIfPresent(Int.self, forKey: .pageCount) ?? 0
        read = try values.decodeIfPresent(Bool.self, forKey: .read) ?? false
        bookmarks = try values.decodeIfPresent(Set<Int>.self, forKey: .bookmarks) ?? []
        lastReadAt = try values.decodeIfPresent(Date.self, forKey: .lastReadAt)
    }
}

public struct SavedSeries: Codable, Identifiable, Equatable, Sendable {
    public var id: String { series.id }
    public var series: MangaSeries
    public var inLibrary = false
    public var categories = Set<UUID>()
    public var chapters: [MangaChapter] = []
    public var progress: [String: ChapterProgress] = [:]
    public var addedAt = Date()
    public var totalReadingTime: TimeInterval = 0
    public var checkedAt: Date?
    public var newChapterIDs = Set<String>()
    public var lastReadAt: Date? { progress.values.compactMap(\.lastReadAt).max() }
    public var unreadCount: Int { chapters.filter { progress[$0.id]?.read != true }.count }
    public var nextChapter: MangaChapter? { chapters.reversed().first { progress[$0.id]?.read != true } }
    public init(series: MangaSeries) { self.series = series }
    private enum CodingKeys: String, CodingKey { case series, inLibrary, categories, chapters, progress, addedAt, checkedAt, newChapterIDs, totalReadingTime }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        series = try c.decode(MangaSeries.self, forKey: .series)
        inLibrary = try c.decodeIfPresent(Bool.self, forKey: .inLibrary) ?? false
        categories = try c.decodeIfPresent(Set<UUID>.self, forKey: .categories) ?? []
        chapters = try c.decodeIfPresent([MangaChapter].self, forKey: .chapters) ?? []
        progress = try c.decodeIfPresent([String: ChapterProgress].self, forKey: .progress) ?? [:]
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? .distantPast
        checkedAt = try c.decodeIfPresent(Date.self, forKey: .checkedAt)
        newChapterIDs = try c.decodeIfPresent(Set<String>.self, forKey: .newChapterIDs) ?? []
        totalReadingTime = try c.decodeIfPresent(TimeInterval.self, forKey: .totalReadingTime) ?? 0
    }
}

public enum DownloadPhase: String, Codable, Sendable {
    case queued, downloading, retrying, paused, cancelled, failed, complete
}
public struct ChapterDownload: Codable, Identifiable, Sendable {
    public var id: String { chapter.id }
    public var chapter: MangaChapter
    public var phase: DownloadPhase = .queued
    public var finishedPages = 0
    public var totalPages = 0
    public var failure: String?
    public var addedAt = Date()
    /// Failed attempts since the last successfully saved page.
    public var retryCount = 0
    public var nextRetryAt: Date?
    /// Actual bytes of complete image files; a queue count is never used as a size estimate.
    public var downloadedBytes: Int64 = 0
    public var completedAt: Date?
    public init(chapter: MangaChapter) { self.chapter = chapter }

    private enum CodingKeys: String, CodingKey {
        case chapter, phase, finishedPages, totalPages, failure, addedAt, retryCount, nextRetryAt, downloadedBytes, completedAt
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        chapter = try values.decode(MangaChapter.self, forKey: .chapter)
        phase = try values.decodeIfPresent(DownloadPhase.self, forKey: .phase) ?? .queued
        finishedPages = try values.decodeIfPresent(Int.self, forKey: .finishedPages) ?? 0
        totalPages = try values.decodeIfPresent(Int.self, forKey: .totalPages) ?? 0
        failure = try values.decodeIfPresent(String.self, forKey: .failure)
        addedAt = try values.decodeIfPresent(Date.self, forKey: .addedAt) ?? .distantPast
        retryCount = try values.decodeIfPresent(Int.self, forKey: .retryCount) ?? 0
        nextRetryAt = try values.decodeIfPresent(Date.self, forKey: .nextRetryAt)
        downloadedBytes = try values.decodeIfPresent(Int64.self, forKey: .downloadedBytes) ?? 0
        completedAt = try values.decodeIfPresent(Date.self, forKey: .completedAt)
        guard (0...100).contains(retryCount), downloadedBytes >= 0,
              nextRetryAt.map({ $0.timeIntervalSinceReferenceDate.isFinite }) ?? true,
              completedAt.map({ $0.timeIntervalSinceReferenceDate.isFinite }) ?? true else {
            throw DecodingError.dataCorruptedError(forKey: .retryCount, in: values, debugDescription: "Invalid download retry state")
        }
    }
}
public struct OnlineState: Codable, Sendable {
    public var version = 1
    public var series: [SavedSeries] = []
    public var downloads: [ChapterDownload] = []
    public init() {}
    public func validate() throws {
        guard version == 1, series.count <= 20_000, downloads.count <= 20_000,
              Set(series.map(\.id)).count == series.count, Set(downloads.map(\.id)).count == downloads.count else {
            throw ReaderFailure(ReaderText.string("Invalid source library data."))
        }
        for item in series {
            guard (UUID(uuidString: item.id) != nil || (!item.id.isEmpty && item.id.count <= 256)),
                  (item.series.sourceID == "mangadex" || (!item.series.sourceID.isEmpty && item.series.sourceID.count <= 256)),
                  item.totalReadingTime.isFinite, item.totalReadingTime >= 0,
                  !item.series.title.isEmpty, item.series.title.count <= 2048,
                  item.series.sourceLanguage.map({ $0.count <= 32 }) ?? true,
                  item.series.sourceMetadataJSON.map({ $0.utf8.count <= 256 * 1024 }) ?? true,
                  item.series.coverURL.map(HTTPSPolicy.accepts) ?? true,
                  item.chapters.count <= 30_000, Set(item.chapters.map(\.id)).count == item.chapters.count,
                  item.progress.count <= 30_000 else { throw ReaderFailure(ReaderText.string("Invalid title data.")) }
            for chapter in item.chapters { try Self.validateChapter(chapter); guard chapter.seriesID == item.id else { throw ReaderFailure(ReaderText.string("A chapter belongs to a different title.")) } }
            for (key, value) in item.progress {
                guard (UUID(uuidString: key) != nil || (!key.isEmpty && key.count <= 256)),
                      (0...4096).contains(value.pageCount), value.page >= 0,
                      value.webtoonOffset.isFinite, (0...1).contains(value.webtoonOffset),
                      value.page < max(1, value.pageCount), value.bookmarks.allSatisfy({ $0 >= 0 && $0 < value.pageCount }) else {
                    throw ReaderFailure(ReaderText.string("Invalid reading progress."))
                }
            }
        }
        for download in downloads {
            try Self.validateChapter(download.chapter)
            guard series.contains(where: { $0.id == download.chapter.seriesID }),
                  (0...4096).contains(download.totalPages), (0...download.totalPages).contains(download.finishedPages),
                  (0...100).contains(download.retryCount), download.downloadedBytes >= 0,
                  download.nextRetryAt.map({ $0.timeIntervalSinceReferenceDate.isFinite }) ?? true,
                  download.completedAt.map({ $0.timeIntervalSinceReferenceDate.isFinite }) ?? true,
                  download.phase != .complete || (download.totalPages > 0 && download.finishedPages == download.totalPages) else {
                throw ReaderFailure(ReaderText.string("Invalid download data."))
            }
        }
    }
    private static func validateChapter(_ chapter: MangaChapter) throws {
        guard (UUID(uuidString: chapter.id) != nil || (!chapter.id.isEmpty && chapter.id.count <= 256)),
              (UUID(uuidString: chapter.seriesID) != nil || (!chapter.seriesID.isEmpty && chapter.seriesID.count <= 256)),
              chapter.title.count <= 2048,
              chapter.sourceMetadataJSON.map({ $0.utf8.count <= 256 * 1024 }) ?? true else { throw ReaderFailure(ReaderText.string("Invalid chapter identifier.")) }
    }
}

public struct MangaSearchPage: Sendable {
    public var items: [MangaSeries]
    public var hasMore: Bool
    public init(items: [MangaSeries], hasMore: Bool) { self.items = items; self.hasMore = hasMore }
}

public protocol MangaSource: Sendable {
    var id: String { get }
    func search(query: String, page: Int, language: String, latest: Bool) async throws -> MangaSearchPage
    func details(id: String) async throws -> MangaSeries
    func chapters(seriesID: String, language: String) async throws -> [MangaChapter]
    func pages(chapterID: String, dataSaver: Bool) async throws -> ChapterPages
}
