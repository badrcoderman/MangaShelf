import Foundation
import CryptoKit

public actor OnlineStore {
    public let root: URL
    private let metadata: URL
    private var state: OnlineState
    private let diskSpaceProvider: (@Sendable () throws -> Int64)?
    public init(root: URL, diskSpaceProvider: (@Sendable () throws -> Int64)? = nil) throws {
        if root.lastPathComponent == "Online" { try UnifiedBackup.recoverIfNeeded(root: root.deletingLastPathComponent()) }
        self.diskSpaceProvider = diskSpaceProvider
        self.root = root; metadata = root.appendingPathComponent("online.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: metadata.path) {
            var restored = try JSONDecoder().decode(OnlineState.self, from: LibraryStore.readBounded(metadata, maximum: 64 * 1024 * 1024))
            try restored.validate()
            for index in restored.downloads.indices where restored.downloads[index].phase == .downloading {
                restored.downloads[index].phase = .queued
            }
            try Self.recoverDownloadRemovals(root: root, downloads: restored.downloads)
            state = restored
        } else {
            try Self.recoverDownloadRemovals(root: root, downloads: [])
            state = OnlineState()
        }
    }
    public func snapshot() -> OnlineState { state }
    public func reloadAfterRestore() throws {
        var restored = try JSONDecoder().decode(OnlineState.self, from: LibraryStore.readBounded(metadata, maximum: 64 * 1024 * 1024))
        try restored.validate()
        for index in restored.downloads.indices where restored.downloads[index].phase == .downloading {
            restored.downloads[index].phase = .paused
        }
        state = restored
    }
    private func commit(_ candidate: OnlineState) throws {
        try candidate.validate()
        let bytes = try JSONEncoder().encode(candidate)
        guard bytes.count <= 64 * 1024 * 1024 else { throw ReaderFailure(ReaderText.string("Library data exceeds the size limit.")) }
        try bytes.write(to: metadata, options: .atomic); state = candidate
    }
    private func seriesIndex(_ id: String, in candidate: OnlineState) throws -> Int {
        guard let i = candidate.series.firstIndex(where: { $0.id == id }) else { throw ReaderFailure(ReaderText.string("The title is not in the library.")) }
        return i
    }
    public func save(_ series: MangaSeries, favorite: Bool? = nil) throws {
        var candidate = state
        if let index = candidate.series.firstIndex(where: { $0.id == series.id }) {
            guard candidate.series[index].series.sourceID == series.sourceID else {
                throw ReaderFailure(ReaderText.string("The title identifier belongs to a different source."))
            }
            var updated = series
            if updated.sourceLanguage == nil {
                updated.sourceLanguage = candidate.series[index].series.sourceLanguage
            }
            candidate.series[index].series = updated
            if let favorite { candidate.series[index].inLibrary = favorite }
        } else {
            var item = SavedSeries(series: series); item.inLibrary = favorite ?? false
            candidate.series.insert(item, at: 0)
        }
        try commit(candidate)
    }
    public func setCategory(seriesID: String, categoryID: UUID, included: Bool) throws {
        var candidate = state; let index = try seriesIndex(seriesID, in: candidate)
        if included { candidate.series[index].categories.insert(categoryID) }
        else { candidate.series[index].categories.remove(categoryID) }
        try commit(candidate)
    }
    public func batchSetCategories(seriesIDs: [String], categoryIDs: Set<UUID>) throws {
        let set = Set(seriesIDs)
        var candidate = state
        for i in candidate.series.indices where set.contains(candidate.series[i].id) {
            candidate.series[i].categories = categoryIDs
        }
        try commit(candidate)
    }
    public func removeCategory(id: UUID) throws {
        var candidate = state
        for index in candidate.series.indices { candidate.series[index].categories.remove(id) }
        try commit(candidate)
    }
    public func batchSetFavorite(seriesIDs: [String], inLibrary: Bool) throws {
        let set = Set(seriesIDs)
        var candidate = state
        for i in candidate.series.indices where set.contains(candidate.series[i].id) {
            candidate.series[i].inLibrary = inLibrary
        }
        try commit(candidate)
    }
    public func batchSetCompleted(seriesIDs: [String], completed: Bool) throws {
        let set = Set(seriesIDs)
        var candidate = state
        for i in candidate.series.indices where set.contains(candidate.series[i].id) {
            for ch in candidate.series[i].chapters {
                var p = candidate.series[i].progress[ch.id] ?? ChapterProgress()
                p.read = completed
                if !completed { p.page = 0; p.webtoonOffset = 0 }
                candidate.series[i].progress[ch.id] = p
            }
            if completed { candidate.series[i].newChapterIDs.removeAll() }
        }
        try commit(candidate)
    }
    public func setChapters(seriesID: String, chapters: [MangaChapter], language: String, now: Date = Date()) throws {
        guard chapters.allSatisfy({ $0.seriesID == seriesID }) else { throw ReaderFailure(ReaderText.string("Chapters belong to a different title.")) }
        var candidate = state; let index = try seriesIndex(seriesID, in: candidate)
        let previous = candidate.series[index]
        let oldIDs = Set(previous.chapters.map(\.id))
        if previous.checkedAt != nil, previous.inLibrary {
            let newIDs = chapters.filter { !oldIDs.contains($0.id) && ($0.publishedAt ?? .distantPast) > previous.checkedAt! }.map(\.id)
            candidate.series[index].newChapterIDs.formUnion(newIDs)
        }
        // Preserve chapters from other languages, their cached pages and progress.
        var merged = language.isEmpty ? [] : previous.chapters.filter { $0.language != language }
        let incoming = Set(chapters.map(\.id)); merged.removeAll { incoming.contains($0.id) }
        merged.append(contentsOf: chapters)
        candidate.series[index].chapters = merged.sorted { a, b in
            let av = Double(a.volume ?? "0") ?? 0, bv = Double(b.volume ?? "0") ?? 0
            if av != bv { return av > bv }
            let ac = Double(a.number ?? "0") ?? 0, bc = Double(b.number ?? "0") ?? 0
            if ac != bc { return ac > bc }
            if a.publishedAt != b.publishedAt { return (a.publishedAt ?? .distantPast) > (b.publishedAt ?? .distantPast) }
            return a.id < b.id
        }
        candidate.series[index].checkedAt = now
        try commit(candidate)
    }
    public func progress(seriesID: String, chapterID: String, page: Int, count: Int, offset: Double = 0, recordHistory: Bool = true) throws {
        guard (1...4096).contains(count), (0..<count).contains(page), offset.isFinite, (0...1).contains(offset) else { throw ReaderFailure(ReaderText.string("Invalid page number.")) }
        var candidate = state; let i = try seriesIndex(seriesID, in: candidate)
        guard candidate.series[i].chapters.contains(where: { $0.id == chapterID }) else { throw ReaderFailure(ReaderText.string("The chapter does not exist.")) }
        var p = candidate.series[i].progress[chapterID] ?? ChapterProgress()
        p.page = page; p.webtoonOffset = offset; p.pageCount = count
        if recordHistory { p.lastReadAt = Date() }
        p.read = p.read || page == count - 1
        p.bookmarks = p.bookmarks.filter { $0 < count }
        candidate.series[i].progress[chapterID] = p
        candidate.series[i].newChapterIDs.remove(chapterID)
        try commit(candidate)
    }
    public func markRead(seriesID: String, chapterIDs: [String], read: Bool) throws {
        var candidate = state; let i = try seriesIndex(seriesID, in: candidate)
        let ids = Set(candidate.series[i].chapters.map(\.id))
        for id in chapterIDs where ids.contains(id) {
            var progress = candidate.series[i].progress[id] ?? ChapterProgress()
            progress.read = read
            if !read { progress.page = 0; progress.webtoonOffset = 0 }
            candidate.series[i].progress[id] = progress
            if read { candidate.series[i].newChapterIDs.remove(id) }
        }
        try commit(candidate)
    }
    public func clearReadingHistory(seriesID: String? = nil, chapterID: String? = nil) throws {
        var candidate = state
        for index in candidate.series.indices where seriesID == nil || candidate.series[index].id == seriesID {
            for key in Array(candidate.series[index].progress.keys) where chapterID == nil || key == chapterID {
                candidate.series[index].progress[key]?.lastReadAt = nil
            }
        }
        try commit(candidate)
    }
    public func bookmark(seriesID: String, chapterID: String, page: Int) throws {
        var candidate = state; let i = try seriesIndex(seriesID, in: candidate)
        guard var p = candidate.series[i].progress[chapterID], (0..<p.pageCount).contains(page) else { throw ReaderFailure(ReaderText.string("Open the page before adding a bookmark.")) }
        if p.bookmarks.contains(page) { p.bookmarks.remove(page) } else { p.bookmarks.insert(page) }
        candidate.series[i].progress[chapterID] = p; try commit(candidate)
    }
    public func migrateSeries(
        preview: SourceMigrationPreview,
        options: SourceMigrationOptions,
        now: Date = Date()
    ) throws {
        var candidate = state
        let sourceIndex = try seriesIndex(preview.sourceSeries.id, in: candidate)
        let sourceItem = candidate.series[sourceIndex]

        var targetItem: SavedSeries
        if let existingIdx = candidate.series.firstIndex(where: { $0.id == preview.targetSeries.id }) {
            guard candidate.series[existingIdx].series.sourceID == preview.targetSeries.sourceID else {
                throw ReaderFailure(ReaderText.string("The title identifier belongs to a different source."))
            }
            targetItem = candidate.series[existingIdx]
            targetItem.series = preview.targetSeries
            targetItem.inLibrary = true
        } else {
            targetItem = SavedSeries(series: preview.targetSeries)
            targetItem.inLibrary = true
            targetItem.addedAt = sourceItem.addedAt
        }

        targetItem.chapters = preview.targetChapters.sorted { a, b in
            let av = Double(a.volume ?? "0") ?? 0, bv = Double(b.volume ?? "0") ?? 0
            if av != bv { return av > bv }
            let ac = Double(a.number ?? "0") ?? 0, bc = Double(b.number ?? "0") ?? 0
            if ac != bc { return ac > bc }
            if a.publishedAt != b.publishedAt { return (a.publishedAt ?? .distantPast) > (b.publishedAt ?? .distantPast) }
            return a.id < b.id
        }
        targetItem.checkedAt = now

        if options.copyCategories {
            targetItem.categories.formUnion(sourceItem.categories)
        }
        if options.copyReadProgress || options.copyBookmarks {
            for match in preview.matchedChapters {
                guard let oldProgress = sourceItem.progress[match.source.id] else { continue }
                var next = targetItem.progress[match.target.id] ?? ChapterProgress()
                if options.copyReadProgress {
                    next.read = next.read || oldProgress.read
                    next.page = max(next.page, oldProgress.page)
                    next.pageCount = max(next.pageCount, oldProgress.pageCount)
                    next.webtoonOffset = max(next.webtoonOffset, oldProgress.webtoonOffset)
                    if let oldDate = oldProgress.lastReadAt {
                        next.lastReadAt = max(next.lastReadAt ?? .distantPast, oldDate)
                    }
                }
                if options.copyBookmarks {
                    next.bookmarks.formUnion(oldProgress.bookmarks)
                }
                targetItem.progress[match.target.id] = next
            }
            targetItem.totalReadingTime = max(targetItem.totalReadingTime, sourceItem.totalReadingTime)
        }

        if let existingIdx = candidate.series.firstIndex(where: { $0.id == preview.targetSeries.id }) {
            candidate.series[existingIdx] = targetItem
        } else {
            candidate.series.insert(targetItem, at: 0)
        }

        if !options.keepOriginalInLibrary, let updatedSourceIdx = candidate.series.firstIndex(where: { $0.id == preview.sourceSeries.id }) {
            candidate.series[updatedSourceIdx].inLibrary = false
        }
        try commit(candidate)
    }
    private func directory(_ id: String) throws -> URL {
        let pagesRoot = root.appendingPathComponent("Pages", isDirectory: true)
        if let uuid = UUID(uuidString: id) {
            return pagesRoot.appendingPathComponent(uuid.uuidString, isDirectory: true)
        }
        guard !id.isEmpty, id.count <= 256 else { throw ReaderFailure(ReaderText.string("Invalid storage identifier.")) }
        let hash = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        let destination = pagesRoot.appendingPathComponent("sha256-" + hash, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: destination.path) else { return destination }

        // Older versions discarded punctuation, allowing a/b and ab to share a folder.
        // Migrate only when the metadata proves ownership; leave ambiguous data intact.
        let legacyName = id.components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
        guard !legacyName.isEmpty, legacyName.count <= 128, legacyName.utf8.count <= 255 else { return destination }
        let legacy = pagesRoot.appendingPathComponent(legacyName, isDirectory: true)
        let metadata = legacy.appendingPathComponent("pages.json")
        guard FileManager.default.fileExists(atPath: metadata.path),
              let bytes = try? LibraryStore.readBounded(metadata, maximum: 4 * 1024 * 1024),
              let value = try? JSONDecoder().decode(ChapterPages.self, from: bytes),
              value.chapterID == id,
              (try? ChapterPages(chapterID: id, urls: value.urls, sourceMetadataJSON: value.sourceMetadataJSON)) != nil else { return destination }
        try FileManager.default.moveItem(at: legacy, to: destination)
        return destination
    }
    public func cachedPages(chapterID: String) throws -> ChapterPages? {
        let url = try directory(chapterID).appendingPathComponent("pages.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let value = try JSONDecoder().decode(ChapterPages.self, from: LibraryStore.readBounded(url, maximum: 4 * 1024 * 1024))
        guard value.chapterID == chapterID else { throw ReaderFailure(ReaderText.string("Page data does not belong to this chapter.")) }
        return try ChapterPages(chapterID: value.chapterID, urls: value.urls, sourceMetadataJSON: value.sourceMetadataJSON)
    }
    public func savePages(_ pages: ChapterPages) throws {
        _ = try ChapterPages(chapterID: pages.chapterID, urls: pages.urls, sourceMetadataJSON: pages.sourceMetadataJSON)
        let bytes = try JSONEncoder().encode(pages)
        guard bytes.count <= 4 * 1024 * 1024 else { throw ReaderFailure(ReaderText.string("Invalid chapter page list.")) }
        let dir = try directory(pages.chapterID)
        // A refreshed temporary CDN hostname is fine; changed page filenames/counts invalidate the old cache.
        if let old = try cachedPages(chapterID: pages.chapterID), old.urls.map({ URL(string: $0)?.lastPathComponent }) != pages.urls.map({ URL(string: $0)?.lastPathComponent }) {
            try FileManager.default.removeItem(at: dir)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try bytes.write(to: dir.appendingPathComponent("pages.json"), options: .atomic)
    }
    private func pageURL(chapterID: String, index: Int) throws -> URL {
        guard (0..<4096).contains(index) else { throw ReaderFailure(ReaderText.string("Invalid page number.")) }
        return try directory(chapterID).appendingPathComponent(String(index) + ".image")
    }
    public func cachedImage(chapterID: String, index: Int) throws -> Data? {
        let url = try pageURL(chapterID: chapterID, index: index)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              (1...32 * 1024 * 1024).contains(values.fileSize ?? 0) else {
            throw ReaderFailure(ReaderText.string("Invalid page file."))
        }
        return try LibraryStore.readBounded(url, maximum: 32 * 1024 * 1024)
    }
    public func saveImage(_ data: Data, chapterID: String, index: Int) throws {
        guard !data.isEmpty, data.count <= 32 * 1024 * 1024, let pages = try cachedPages(chapterID: chapterID),
              pages.urls.indices.contains(index) else { throw ReaderFailure(ReaderText.string("Invalid page file.")) }
        try requireDownloadSpace(for: data.count)
        try data.write(to: pageURL(chapterID: chapterID, index: index), options: .atomic)
    }
    public func enqueue(_ chapters: [MangaChapter], now: Date = Date()) throws {
        var candidate = state
        for chapter in chapters {
            if let i = candidate.downloads.firstIndex(where: { $0.id == chapter.id }) {
                guard candidate.downloads[i].chapter.seriesID == chapter.seriesID else {
                    throw ReaderFailure(ReaderText.string("A chapter belongs to a different title."))
                }
                if candidate.downloads[i].phase == .complete || candidate.downloads[i].phase == .downloading { continue }
                candidate.downloads[i].phase = (candidate.downloads[i].nextRetryAt ?? .distantPast) > now ? .retrying : .queued
                candidate.downloads[i].chapter = chapter
                candidate.downloads[i].failure = nil; candidate.downloads[i].retryCount = 0
            } else { candidate.downloads.append(ChapterDownload(chapter: chapter)) }
        }
        try commit(candidate)
    }
    public func updateDownload(id: String, phase: DownloadPhase, finished: Int, total: Int, failure: String? = nil,
                               retryCount: Int = 0, nextRetryAt: Date? = nil, downloadedBytes: Int64? = nil) throws {
        guard (0...100).contains(retryCount), downloadedBytes.map({ $0 >= 0 }) ?? true,
              nextRetryAt.map({ $0.timeIntervalSinceReferenceDate.isFinite }) ?? true else {
            throw ReaderFailure(ReaderText.string("Invalid download data."))
        }
        var candidate = state
        guard let index = candidate.downloads.firstIndex(where: { $0.id == id }) else { return }
        candidate.downloads[index].phase = phase; candidate.downloads[index].finishedPages = finished
        candidate.downloads[index].totalPages = total; candidate.downloads[index].failure = failure
        candidate.downloads[index].retryCount = retryCount
        candidate.downloads[index].completedAt = phase == .complete ? (candidate.downloads[index].completedAt ?? Date()) : nil
        // Manual pause/cancel must not bypass a server's Retry-After when resumed.
        if phase != .paused && phase != .cancelled { candidate.downloads[index].nextRetryAt = nextRetryAt }
        if let downloadedBytes { candidate.downloads[index].downloadedBytes = downloadedBytes }
        try commit(candidate)
    }
    /// Reconcile atomic files after a crash, including a page committed before its counter was saved.
    public func reconcileDownloads() throws {
        var candidate = state
        for index in candidate.downloads.indices {
            let id = candidate.downloads[index].id
            let cache: PageCacheState
            do { cache = try cachedPageState(chapterID: id) }
            catch {
                candidate.downloads[index].phase = .failed
                candidate.downloads[index].finishedPages = 0; candidate.downloads[index].totalPages = 0
                candidate.downloads[index].downloadedBytes = 0; candidate.downloads[index].completedAt = nil
                candidate.downloads[index].nextRetryAt = nil
                candidate.downloads[index].failure = ReaderText.string("The cached chapter data could not be read. Delete its download and try again.")
                continue
            }
            candidate.downloads[index].finishedPages = cache.indices.count
            candidate.downloads[index].totalPages = cache.totalPages
            candidate.downloads[index].downloadedBytes = cache.bytes
            if cache.totalPages > 0 && cache.indices.count == cache.totalPages {
                candidate.downloads[index].phase = .complete
                candidate.downloads[index].failure = nil; candidate.downloads[index].nextRetryAt = nil
                candidate.downloads[index].completedAt = candidate.downloads[index].completedAt ?? cache.lastModifiedAt
            } else if candidate.downloads[index].phase == .complete || candidate.downloads[index].phase == .downloading {
                candidate.downloads[index].phase = .queued
                candidate.downloads[index].completedAt = nil
            }
        }
        try commit(candidate)
    }
    public struct PageCacheState: Sendable {
        public let indices: Set<Int>
        public let totalPages: Int
        public let bytes: Int64
        public let lastModifiedAt: Date?
    }
    public func cachedPageState(chapterID: String) throws -> PageCacheState {
        guard let pages = try cachedPages(chapterID: chapterID) else { return PageCacheState(indices: [], totalPages: 0, bytes: 0, lastModifiedAt: nil) }
        var indices = Set<Int>(), bytes: Int64 = 0
        var lastModifiedAt: Date?
        for index in pages.urls.indices {
            let url = try pageURL(chapterID: chapterID, index: index)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
            if values.isRegularFile == true, values.isSymbolicLink != true,
               (1...32 * 1024 * 1024).contains(values.fileSize ?? 0) {
                indices.insert(index); bytes += Int64(values.fileSize ?? 0)
                if let modified = values.contentModificationDate { lastModifiedAt = max(lastModifiedAt ?? .distantPast, modified) }
            } else {
                // Invalid/partial files cannot count toward an offline chapter.
                try FileManager.default.removeItem(at: url)
            }
        }
        return PageCacheState(indices: indices, totalPages: pages.urls.count, bytes: bytes, lastModifiedAt: lastModifiedAt)
    }
    public func availableDiskBytes() throws -> Int64 {
        if let diskSpaceProvider { return try diskSpaceProvider() }
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: root.path)
        return (attributes[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
    }
    public func requireDownloadSpace(for bytes: Int) throws {
        guard bytes >= 0, try availableDiskBytes() >= Int64(bytes) + 64 * 1024 * 1024 else {
            throw ReaderFailure(ReaderText.string("Not enough free storage to save this chapter. Free some space and retry."))
        }
    }
    public func deleteDownload(id: String) throws { try deleteDownloads(ids: [id]) }
    public func deleteDownloads(ids: [String]) throws {
        // Callers cancel and join only the selected workers before removing their files.
        let ids = Set(ids)
        var candidate = state; candidate.downloads.removeAll { ids.contains($0.id) }
        let trash = root.appendingPathComponent("DownloadRemoval-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        var moved: [(URL, URL)] = []
        do {
            let plan = Dictionary(uniqueKeysWithValues: ids.map { ($0, UUID().uuidString) })
            let manifest = try JSONEncoder().encode(plan)
            guard manifest.count <= 8 * 1024 * 1024 else { throw ReaderFailure(ReaderText.string("Invalid download data.")) }
            try manifest.write(to: trash.appendingPathComponent("removal.json"), options: .atomic)
            for id in ids.sorted() {
                let directory = try directory(id)
                if FileManager.default.fileExists(atPath: directory.path), let name = plan[id] {
                    let parked = trash.appendingPathComponent(name, isDirectory: true)
                    try FileManager.default.moveItem(at: directory, to: parked); moved.append((directory, parked))
                }
            }
            try commit(candidate)
        } catch {
            for (original, parked) in moved.reversed() { try? FileManager.default.moveItem(at: parked, to: original) }
            try? FileManager.default.removeItem(at: trash)
            throw error
        }
        try FileManager.default.removeItem(at: trash)
    }
    /// A crash before the metadata commit restores parked files; after commit it finishes deletion.
    private static func recoverDownloadRemovals(root: URL, downloads: [ChapterDownload]) throws {
        let ids = Set(downloads.map(\.id))
        let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        for folder in folders where folder.lastPathComponent.hasPrefix("DownloadRemoval-") {
            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
            let manifest = folder.appendingPathComponent("removal.json")
            if FileManager.default.fileExists(atPath: manifest.path) {
                let plan = try JSONDecoder().decode([String: String].self, from: LibraryStore.readBounded(manifest, maximum: 8 * 1024 * 1024))
                for (id, name) in plan where ids.contains(id) {
                    guard UUID(uuidString: name) != nil, !id.isEmpty, id.count <= 256 else {
                        throw ReaderFailure(ReaderText.string("Invalid download data."))
                    }
                    let parked = folder.appendingPathComponent(name, isDirectory: true)
                    let name = UUID(uuidString: id)?.uuidString ?? ("sha256-" + SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined())
                    let original = root.appendingPathComponent("Pages", isDirectory: true).appendingPathComponent(name, isDirectory: true)
                    if FileManager.default.fileExists(atPath: parked.path), !FileManager.default.fileExists(atPath: original.path) {
                        try FileManager.default.moveItem(at: parked, to: original)
                    }
                }
            }
            try FileManager.default.removeItem(at: folder)
        }
    }
    public func addReadingTime(seriesID: String, duration: TimeInterval) throws {
        guard duration.isFinite, duration > 0, duration <= 3600 else { return }
        var candidate = state
        guard let index = candidate.series.firstIndex(where: { $0.id == seriesID }) else { return }
        candidate.series[index].totalReadingTime += duration
        try commit(candidate)
    }
    public func exportMetadata() throws -> Data { try JSONEncoder().encode(state) }
    public func mergeBackup(_ bytes: Data) throws {
        guard bytes.count <= 64 * 1024 * 1024 else { throw ReaderFailure(ReaderText.string("The backup exceeds the size limit.")) }
        let incoming = try JSONDecoder().decode(OnlineState.self, from: bytes); try incoming.validate()
        var candidate = state
        for item in incoming.series {
            if let i = candidate.series.firstIndex(where: { $0.id == item.id }) {
                guard candidate.series[i].series.sourceID == item.series.sourceID else {
                    throw ReaderFailure(ReaderText.string("The title identifier belongs to a different source."))
                }
                candidate.series[i].inLibrary = candidate.series[i].inLibrary || item.inLibrary
                if candidate.series[i].series.sourceLanguage == nil {
                    candidate.series[i].series.sourceLanguage = item.series.sourceLanguage
                }
                candidate.series[i].totalReadingTime = max(candidate.series[i].totalReadingTime, item.totalReadingTime)
                candidate.series[i].categories.formUnion(item.categories)
                for (id, progress) in item.progress {
                    let current = candidate.series[i].progress[id]
                    if current == nil || (progress.lastReadAt ?? .distantPast) > (current?.lastReadAt ?? .distantPast) {
                        candidate.series[i].progress[id] = progress
                    }
                }
                let known = Set(candidate.series[i].chapters.map(\.id))
                candidate.series[i].chapters.append(contentsOf: item.chapters.filter { !known.contains($0.id) })
            } else { candidate.series.append(item) }
        }
        // A metadata backup cannot claim that image files were restored.
        try commit(candidate)
    }
    public func downloadedBytes() throws -> Int64 {
        let dir = root.appendingPathComponent("Pages", isDirectory: true)
        guard let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values.isRegularFile == true { total += Int64(values.fileSize ?? 0) }
        }
        return total
    }
}
