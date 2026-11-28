import Foundation

public struct ChapterMigrationMatch: Identifiable, Equatable, Sendable {
    public var id: String { target.id }
    public let source: MangaChapter
    public let target: MangaChapter
    public let normalizedNumber: Double?

    public init(source: MangaChapter, target: MangaChapter, normalizedNumber: Double?) {
        self.source = source
        self.target = target
        self.normalizedNumber = normalizedNumber
    }
}

public struct SourceMigrationPreview: Equatable, Sendable {
    public let sourceSeries: SavedSeries
    public let targetSeries: MangaSeries
    public let matchedChapters: [ChapterMigrationMatch]
    public let unmatchedSourceChapters: [MangaChapter]
    public let targetChapters: [MangaChapter]

    public var preservedReadCount: Int {
        matchedChapters.filter { sourceSeries.progress[$0.source.id]?.read == true }.count
    }
}

public struct SourceMigrationOptions: Equatable, Sendable {
    public var keepOriginalInLibrary: Bool
    public var copyReadProgress: Bool
    public var copyBookmarks: Bool
    public var copyCategories: Bool
    public var rebindTrackers: Bool

    public init(
        keepOriginalInLibrary: Bool = false,
        copyReadProgress: Bool = true,
        copyBookmarks: Bool = true,
        copyCategories: Bool = true,
        rebindTrackers: Bool = true
    ) {
        self.keepOriginalInLibrary = keepOriginalInLibrary
        self.copyReadProgress = copyReadProgress
        self.copyBookmarks = copyBookmarks
        self.copyCategories = copyCategories
        self.rebindTrackers = rebindTrackers
    }
}

/// Computes deterministic chapter-number mappings and atomic migration transfers between sources.
public enum SourceMigrationEngine {
    public static func chapterNumber(of chapter: MangaChapter) -> Double? {
        if let raw = chapter.number, let numeric = extractFirstNumber(from: raw) {
            return numeric
        }
        return extractFirstNumber(from: chapter.title)
    }

    public static func computePreview(
        sourceSeries: SavedSeries,
        targetSeries: MangaSeries,
        targetChapters: [MangaChapter]
    ) -> SourceMigrationPreview {
        var targetsByNumber: [Double: MangaChapter] = [:]
        for ch in targetChapters {
            if let num = chapterNumber(of: ch), targetsByNumber[num] == nil {
                targetsByNumber[num] = ch
            }
        }

        var matched: [ChapterMigrationMatch] = []
        var unmatched: [MangaChapter] = []
        var usedTargetIDs = Set<String>()

        for src in sourceSeries.chapters {
            let num = chapterNumber(of: src)
            if let num, let target = targetsByNumber[num], usedTargetIDs.insert(target.id).inserted {
                matched.append(ChapterMigrationMatch(source: src, target: target, normalizedNumber: num))
            } else if let byTitle = targetChapters.first(where: {
                !src.title.isEmpty &&
                $0.title.localizedCaseInsensitiveCompare(src.title) == .orderedSame &&
                usedTargetIDs.insert($0.id).inserted
            }) {
                matched.append(ChapterMigrationMatch(source: src, target: byTitle, normalizedNumber: num))
            } else {
                unmatched.append(src)
            }
        }

        return SourceMigrationPreview(
            sourceSeries: sourceSeries,
            targetSeries: targetSeries,
            matchedChapters: matched,
            unmatchedSourceChapters: unmatched,
            targetChapters: targetChapters
        )
    }

    private static func extractFirstNumber(from text: String) -> Double? {
        let pattern = #"(\d+(?:\.\d+)?)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Double(text[r])
    }
}
