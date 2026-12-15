import Foundation
import XCTest
@testable import ReaderCore
import CSafeArchive

final class PerformanceBenchmarkTests: XCTestCase {
    private func fixture(_ name: String, _ ext: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func testNativeArchiveGzipProtobufAndBridgeBenchmark() throws {
        let comicData = try fixture("TestComic", "cbz")
        let gzIndexData = try fixture("index.pb", "gz")

        // 1. Repeated ComicArchive parse + extract
        let t0 = CFAbsoluteTimeGetCurrent()
        var totalBytes = 0
        for _ in 0..<250 {
            let pages = try ComicArchive.pages(in: comicData)
            for page in pages {
                totalBytes += try ComicArchive.extract(page, from: comicData).count
            }
        }
        let cbzMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        XCTAssertGreaterThan(totalBytes, 0)

        // 2. Repeated BoundedGzip decode + RepositoryDecoder decode
        let t1 = CFAbsoluteTimeGetCurrent()
        var decodedCount = 0
        for _ in 0..<2000 {
            let index = try RepositoryDecoder.decode(gzIndexData)
            decodedCount += index.extensions.count
        }
        let repoMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000.0
        XCTAssertEqual(decodedCount, 2000)

        // 3. Tight bridge availability / dispatch checks (when VM is absent)
        let t2 = CFAbsoluteTimeGetCurrent()
        var availSum = 0
        for _ in 0..<200_000 {
            availSum += Int(ms_bridge_is_vm_available())
        }
        let bridgeMs = (CFAbsoluteTimeGetCurrent() - t2) * 1000.0
        XCTAssertGreaterThanOrEqual(availSum, 0)

        let payload: [String: Any] = [
            "cbz_250x_ms": (cbzMs * 100).rounded() / 100,
            "gzip_repo_2000x_ms": (repoMs * 100).rounded() / 100,
            "bridge_avail_200k_ms": (bridgeMs * 100).rounded() / 100
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        if let jsonString = String(data: jsonData, encoding: .utf8) {
            print("BENCHMARK_SWIFT_JSON: \(jsonString)")
        }
    }
}
