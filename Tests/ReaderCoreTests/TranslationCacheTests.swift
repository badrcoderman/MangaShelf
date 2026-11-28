import XCTest
@testable import ReaderCore

final class TranslationCacheTests: XCTestCase {
    func testVisionNormalizedCoordinateFlipToTopLeft() {
        let rect = NormalizedRectBox.fromVisionNormalized(x: 0.2, y: 0.1, width: 0.4, height: 0.3)
        XCTAssertEqual(rect.x, 0.2, accuracy: 0.0001)
        XCTAssertEqual(rect.y, 0.6, accuracy: 0.0001)
        XCTAssertEqual(rect.width, 0.4, accuracy: 0.0001)
        XCTAssertEqual(rect.height, 0.3, accuracy: 0.0001)
    }

    func testTranslationCacheRoundTripByPageDigestAndTargetLanguage() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TranslationCacheStore(directory: dir)
        let pageBytes = Data("synthetic-page-bytes".utf8)
        let region = RecognizedTextRegion(
            bounds: NormalizedRectBox(x: 0.1, y: 0.1, width: 0.3, height: 0.2),
            sourceText: "こんにちは",
            confidence: 0.98,
            detectedLanguage: "ja"
        )
        let translated = TranslatedRegion(
            region: region,
            translatedText: "مرحبًا",
            targetLanguage: .arabic,
            providerName: "Test"
        )
        let payload = PageTranslationResult(pageDigest: "d1", targetLanguage: .arabic, regions: [translated])
        try await store.save(payload, pageData: pageBytes)

        let loadedAR = await store.load(pageData: pageBytes, targetLanguage: .arabic)
        XCTAssertEqual(loadedAR?.regions.first?.translatedText, "مرحبًا")

        let loadedEN = await store.load(pageData: pageBytes, targetLanguage: .english)
        XCTAssertNil(loadedEN)

        try await store.clear()
        let clearedAR = await store.load(pageData: pageBytes, targetLanguage: .arabic)
        XCTAssertNil(clearedAR)
    }

    func testAll2DTapLayoutsProduceDeterministicSteps() {
        var settings = ReaderSettings()
        settings.mode = .paged
        settings.tapNavigation = true
        settings.direction = .leftToRight
        settings.tapLayout = .rightAndLeft
        XCTAssertEqual(settings.pageStep(x: 0.1, y: 0.5), -1)
        XCTAssertEqual(settings.pageStep(x: 0.5, y: 0.5), 0)
        XCTAssertEqual(settings.pageStep(x: 0.9, y: 0.5), 1)

        settings.tapLayout = .lShaped
        XCTAssertEqual(settings.pageStep(x: 0.5, y: 0.1), -1)
        XCTAssertEqual(settings.pageStep(x: 0.5, y: 0.9), 1)

        settings.invertTap = true
        XCTAssertEqual(settings.pageStep(x: 0.5, y: 0.9), -1)

        settings.tapLayout = .disabled
        XCTAssertEqual(settings.pageStep(x: 0.9, y: 0.5), 0)
    }
}
