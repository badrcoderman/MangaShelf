import XCTest
@testable import ReaderCore

private struct MockRemoteTransport: RemoteServerTransport {
    let handler: @Sendable (URLRequest) async throws -> (Data, Int)
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        try await handler(request)
    }
}

private struct MockTrackTransport: TrackingHTTPTransport {
    let handler: @Sendable (TrackingHTTPRequest) async throws -> TrackingHTTPResponse
    func send(_ request: TrackingHTTPRequest) async throws -> TrackingHTTPResponse {
        try await handler(request)
    }
}

final class SourceMigrationAndServersTests: XCTestCase {
    func testSourceMigrationPreservesReadProgressAndBookmarks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try OnlineStore(root: root)
        let catID = UUID()
        let srcSeries = MangaSeries(id: "src-1", title: "Sample", sourceID: "111", sourceURL: "/s/1")
        let srcCh1 = MangaChapter(id: "src-c1", seriesID: "src-1", title: "Ch. 1", number: "1")
        let srcCh2 = MangaChapter(id: "src-c2", seriesID: "src-1", title: "Episode 2", number: nil)
        let srcCh3 = MangaChapter(id: "src-c3", seriesID: "src-1", title: "Extra 99", number: "99")

        try await store.save(srcSeries, favorite: true)
        try await store.setCategory(seriesID: "src-1", categoryID: catID, included: true)
        try await store.setChapters(seriesID: "src-1", chapters: [srcCh3, srcCh2, srcCh1], language: "en")
        try await store.progress(seriesID: "src-1", chapterID: "src-c1", page: 14, count: 15)
        try await store.bookmark(seriesID: "src-1", chapterID: "src-c1", page: 5)

        let targetSeries = MangaSeries(id: "dst-1", title: "Sample", sourceID: "222", sourceURL: "/t/1")
        let dstCh1 = MangaChapter(id: "dst-c1", seriesID: "dst-1", title: "Chapter 1", number: "1")
        let dstCh2 = MangaChapter(id: "dst-c2", seriesID: "dst-1", title: "Chapter 2", number: "2")

        let initialSnap = await store.snapshot()
        let savedSource = try XCTUnwrap(initialSnap.series.first { $0.id == "src-1" })
        let preview = SourceMigrationEngine.computePreview(
            sourceSeries: savedSource,
            targetSeries: targetSeries,
            targetChapters: [dstCh2, dstCh1]
        )

        XCTAssertEqual(preview.matchedChapters.count, 2)
        XCTAssertEqual(preview.preservedReadCount, 1)
        XCTAssertEqual(preview.unmatchedSourceChapters.map(\.id), ["src-c3"])

        try await store.migrateSeries(
            preview: preview,
            options: SourceMigrationOptions(keepOriginalInLibrary: false)
        )

        let snap = await store.snapshot()
        let migrated = try XCTUnwrap(snap.series.first { $0.id == "dst-1" })
        let old = try XCTUnwrap(snap.series.first { $0.id == "src-1" })
        XCTAssertTrue(migrated.inLibrary)
        XCTAssertFalse(old.inLibrary)
        XCTAssertEqual(migrated.categories, [catID])
        XCTAssertEqual(migrated.progress["dst-c1"]?.read, true)
        XCTAssertEqual(migrated.progress["dst-c1"]?.bookmarks, [5])
    }

    func testKomgaKavitaAndSuwayomiAdapters() async throws {
        let client = RemoteServerClient(transport: MockRemoteTransport { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("/api/v1/series") {
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-API-Key"), "secret-komga")
                return (Data(#"{"content":[{"id":"k1","name":"Komga Title","metadata":{"title":"Komga Meta","summary":"Sum","genres":["Action"]}}]}"#.utf8), 200)
            }
            if url.contains("/api/Plugin/authenticate") {
                return (Data(#"{"token":"kavita-jwt"}"#.utf8), 200)
            }
            if url.contains("/api/Series/v2") {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer kavita-jwt")
                return (Data(#"[{"id":99,"name":"Kavita Book","summary":"Kav"}]"#.utf8), 200)
            }
            if url.contains("/api/v1/category/0") {
                return (Data(#"[{"id":7,"title":"Suwayomi Title","description":"Desc","thumbnailUrl":"/thumb.jpg"}]"#.utf8), 200)
            }
            return (Data(), 404)
        })

        let komga = SavedRemoteServer(kind: .komga, name: "Home Komga", baseURL: "http://192.168.1.5:25600")
        let komgaList = try await client.listSeries(server: komga, credentials: .init(apiKeyOrPassword: "secret-komga"), query: "")
        XCTAssertEqual(komgaList.first?.title, "Komga Meta")

        let kavita = SavedRemoteServer(kind: .kavita, name: "Home Kavita", baseURL: "http://192.168.1.5:5000")
        let kavitaList = try await client.listSeries(server: kavita, credentials: .init(apiKeyOrPassword: "kapi"), query: "")
        XCTAssertEqual(kavitaList.first?.title, "Kavita Book")

        let suwayomi = SavedRemoteServer(kind: .suwayomi, name: "Suwayomi", baseURL: "https://suwa.example.com")
        let suwaList = try await client.listSeries(server: suwayomi, credentials: .init(), query: "")
        XCTAssertEqual(suwaList.first?.title, "Suwayomi Title")
        XCTAssertEqual(suwaList.first?.coverURL, "https://suwa.example.com/thumb.jpg")
    }

    func testAdditionalTrackerAdapters() async throws {
        let cred = try TrackingCredential(accessToken: "pat-token")

        let bangumi = TrackingAPI(service: .bangumi, transport: MockTrackTransport { req in
            XCTAssertEqual(req.url.host, "api.bgm.tv")
            return TrackingHTTPResponse(data: Data(#"{"id":55,"username":"bgmuser","nickname":"BGM"}"#.utf8), status: 200)
        })
        let bgmViewer = try await bangumi.viewer(credential: cred)
        XCTAssertEqual(bgmViewer.name, "BGM")

        let mu = TrackingAPI(service: .mangaupdates, transport: MockTrackTransport { req in
            XCTAssertEqual(req.url.host, "api.mangaupdates.com")
            return TrackingHTTPResponse(data: Data(#"{"user_id":12,"username":"muuser"}"#.utf8), status: 200)
        })
        let muViewer = try await mu.viewer(credential: cred)
        XCTAssertEqual(muViewer.name, "muuser")

        let baka = TrackingAPI(service: .mangabaka, transport: MockTrackTransport { req in
            XCTAssertEqual(req.url.host, "api.mangabaka.dev")
            return TrackingHTTPResponse(data: Data(#"{"id":"u1","username":"mbuser"}"#.utf8), status: 200)
        })
        let bakaViewer = try await baka.viewer(credential: cred)
        XCTAssertEqual(bakaViewer.name, "mbuser")
    }
}
