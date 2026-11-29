import XCTest
@testable import ReaderCore

final class MihonBackupTests: XCTestCase {
    private func varint(_ value: UInt64) -> Data {
        var v = value
        var out = Data()
        while true {
            if (v & ~0x7F) == 0 {
                out.append(UInt8(v))
                return out
            }
            out.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
    }

    private func tag(_ field: UInt32, wire: UInt8) -> Data {
        varint((UInt64(field) << 3) | UInt64(wire))
    }

    private func concat(_ parts: [Data]) -> Data {
        var out = Data()
        for part in parts { out.append(part) }
        return out
    }

    private func stringField(_ field: UInt32, _ text: String) -> Data {
        let bytes = Data(text.utf8)
        return concat([tag(field, wire: 2), varint(UInt64(bytes.count)), bytes])
    }

    private func messageField(_ field: UInt32, _ body: Data) -> Data {
        concat([tag(field, wire: 2), varint(UInt64(body.count)), body])
    }

    private func varintField(_ field: UInt32, _ value: UInt64) -> Data {
        concat([tag(field, wire: 0), varint(value)])
    }

    private func floatField(_ field: UInt32, _ value: Float) -> Data {
        var le = value.bitPattern.littleEndian
        let bytes = Swift.withUnsafeBytes(of: &le) { Data($0) }
        return concat([tag(field, wire: 5), bytes])
    }

    func testMihonProtobufParsesCategoriesSeriesChaptersAndProgress() throws {
        let category = concat([stringField(1, "Favorites"), varintField(2, 1)])
        let chapter1 = concat([
            stringField(1, "/ch/1"),
            stringField(2, "Chapter 1"),
            stringField(3, "TeamA"),
            varintField(4, 1),
            varintField(5, 1),
            varintField(6, 12),
            floatField(9, 1.0),
            varintField(10, 1)
        ])
        let chapter2 = concat([
            stringField(1, "/ch/2"),
            stringField(2, "Chapter 2"),
            varintField(4, 0),
            floatField(9, 2.5),
            varintField(10, 2)
        ])

        let manga = concat([
            varintField(1, 123456),
            stringField(2, "/manga/demo"),
            stringField(3, "Demo Mihon Title"),
            stringField(5, "Author Name"),
            stringField(6, "Synopsis text"),
            stringField(7, "Action"),
            varintField(8, 1),
            stringField(9, "https://example.invalid/cover.jpg"),
            varintField(13, 1_700_000_000_000),
            messageField(16, chapter1),
            messageField(16, chapter2),
            varintField(17, 0),
            varintField(100, 1)
        ])

        let source = concat([stringField(1, "Demo Source"), varintField(2, 123456)])
        let backup = concat([messageField(1, manga), messageField(2, category), messageField(101, source)])

        let decoded = try MihonBackup.parse(protobuf: backup)
        XCTAssertEqual(decoded.categories.map(\.name), ["Favorites"])
        XCTAssertEqual(decoded.sources[123456], "Demo Source")
        XCTAssertEqual(decoded.series.count, 1)

        let item = try XCTUnwrap(decoded.series.first)
        XCTAssertEqual(item.series.title, "Demo Mihon Title")
        XCTAssertEqual(item.series.status, "ongoing")
        XCTAssertTrue(item.inLibrary)
        XCTAssertEqual(item.categories, Set([decoded.categories[0].id]))
        XCTAssertEqual(item.chapters.count, 2)
        // Stored newest-first
        XCTAssertEqual(item.chapters[0].title, "Chapter 2")
        XCTAssertEqual(item.chapters[1].title, "Chapter 1")
        let ch1Progress = item.progress[item.chapters[1].id]
        XCTAssertEqual(ch1Progress?.read, true)
        XCTAssertEqual(ch1Progress?.page, 12)
        XCTAssertTrue(ch1Progress?.bookmarks.contains(12) == true)

        // Write as .tachibk to test UnifiedBackup dispatch
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("sample.tachibk")
        try backup.write(to: fileURL)

        let inspection = try UnifiedBackup.inspect(fileURL)
        XCTAssertEqual(inspection.format, .mihonTachibk)
        XCTAssertEqual(inspection.online.series.count, 1)
        XCTAssertEqual(inspection.manifest.version, 1)
        XCTAssertEqual(inspection.manifest.schemaVersion, 2)
    }

    func testUnifiedBackupSchemaV2PreservesV1BackwardCompatibility() throws {
        let oldJSON = Data("""
        {"version":1,"createdAt":0,"options":{"includeLocalMedia":false,"includeDownloadedPages":false},"entries":[]}
        """.utf8)
        let v1 = try JSONDecoder().decode(UnifiedBackupManifest.self, from: oldJSON)
        XCTAssertEqual(v1.version, 1)
        XCTAssertEqual(v1.schemaVersion, 1)
    }
}
