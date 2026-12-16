import XCTest
import CryptoKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import ReaderCore

final class ExtensionLifecycleAndCookieTests: XCTestCase {
    private func manifestXML(package: String = "com.example.extension", versionCode: UInt64, versionName: String) -> String {
        let ns = "http://schemas.android.com/apk/res/android"
        return """
        <manifest xmlns:a="\(ns)" package="\(package)" a:versionCode="\(versionCode)" a:versionName="\(versionName)">
        <uses-feature a:name="tachiyomi.extension"/>
        <application><meta-data a:name="tachiyomi.extension.class" a:value=".SourceFactory"/></application>
        </manifest>
        """
    }

    private func buildExtensionJAR(package: String = "com.example.extension", versionCode: UInt64, versionName: String) throws -> Data {
        let xmlData = Data(manifestXML(package: package, versionCode: versionCode, versionName: versionName).utf8)
        let manifestMF = Data("Manifest-Version: 1.0\n\n".utf8)
        let classEntryPath = package.replacingOccurrences(of: ".", with: "/") + "/SourceFactory.class"
        let classBytes = Data([0xCA, 0xFE, 0xBA, 0xBE, 0x00, 0x00, 0x00, 0x34, 0x00, 0x01])
        return try LocalFolderContainer.buildStoredZip(entries: [
            ("AndroidManifest.xml", xmlData),
            ("META-INF/MANIFEST.MF", manifestMF),
            (classEntryPath, classBytes)
        ])
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func testLifecycleStatesFailureTrackingAndRollback() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try StagedExtensionStore(root: root)
        let v1Data = try buildExtensionJAR(versionCode: 100, versionName: "1.0.0")
        let v1Digest = sha256Hex(v1Data)

        let staged1 = try await store.stage(packageName: "com.example.extension", versionCode: 100, data: v1Data, expectedDigest: v1Digest)
        XCTAssertEqual(staged1.lifecycleState(), .staged)

        let verification1 = try ExtensionVerification(
            certificateSHA256: String(repeating: "a", count: 64),
            versionName: "1.0.0",
            sources: [SourceRecord(id: "73", name: "Demo Source", language: "en", homeURL: "https://example.invalid")]
        )
        try await store.setTrust(packageName: "com.example.extension", trusted: true, verification: verification1, expectedDigest: v1Digest)
        let snap1 = await store.snapshot()
        let trusted1 = try XCTUnwrap(snap1.first)
        XCTAssertEqual(trusted1.lifecycleState(), .disabled)

        try await store.setActive(packageName: "com.example.extension", active: true)
        let snap2 = await store.snapshot()
        let active1 = try XCTUnwrap(snap2.first)
        XCTAssertEqual(active1.lifecycleState(), .enabled)
        XCTAssertEqual(active1.lifecycleState(loadedPackages: ["com.example.extension"]), .loaded)

        // Upgrade to v2 and record failure -> roll back to v1
        let v2Data = try buildExtensionJAR(versionCode: 200, versionName: "2.0.0")
        let v2Digest = sha256Hex(v2Data)
        let staged2 = try await store.stage(packageName: "com.example.extension", versionCode: 200, data: v2Data, expectedDigest: v2Digest)
        XCTAssertEqual(staged2.previousVersion?.versionCode, 100)
        XCTAssertEqual(staged2.previousVersion?.digest, v1Digest)

        try await store.setLastError(packageName: "com.example.extension", message: "ClassNotFound")
        let snap3 = await store.snapshot()
        let failed2 = try XCTUnwrap(snap3.first)
        XCTAssertEqual(failed2.lifecycleState(), .failed)
        XCTAssertEqual(failed2.lastError, "ClassNotFound")

        let rolledBack = try await store.rollback(packageName: "com.example.extension")
        XCTAssertEqual(rolledBack.versionCode, 100)
        XCTAssertEqual(rolledBack.digest, v1Digest)
        XCTAssertTrue(rolledBack.isTrusted)
        XCTAssertFalse(rolledBack.isActive)
        XCTAssertNil(rolledBack.previousVersion)
        XCTAssertNil(rolledBack.lastError)
    }

    func testCookieStoreIsolatesHosts() throws {
        let jar = ExtensionCookieStore()
        let urlA = try XCTUnwrap(URL(string: "https://alpha.example.invalid/catalog"))
        let urlB = try XCTUnwrap(URL(string: "https://beta.example.invalid/catalog"))

        let resA = try XCTUnwrap(HTTPURLResponse(
            url: urlA,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Set-Cookie": "cf_clearance=secretA; Path=/; Secure"]
        ))
        jar.captureCookies(from: resA, for: urlA)

        var reqA = URLRequest(url: urlA)
        jar.applyCookies(to: &reqA)
        XCTAssertEqual(reqA.value(forHTTPHeaderField: "Cookie"), "cf_clearance=secretA")

        var reqB = URLRequest(url: urlB)
        jar.applyCookies(to: &reqB)
        XCTAssertNil(reqB.value(forHTTPHeaderField: "Cookie"))

        jar.clearCookies(forHost: "alpha.example.invalid")
        var reqAAfterClear = URLRequest(url: urlA)
        jar.applyCookies(to: &reqAAfterClear)
        XCTAssertNil(reqAAfterClear.value(forHTTPHeaderField: "Cookie"))
    }

    func testCookieStoreVerifiedUserAgentBindingAndPerHostClear() throws {
        let jar = ExtensionCookieStore()
        let rootURL = try XCTUnwrap(URL(string: "https://example.invalid/manga"))
        let cdnURL = try XCTUnwrap(URL(string: "https://img.example.invalid/page1.webp"))
        let otherURL = try XCTUnwrap(URL(string: "https://other.invalid/manga"))

        jar.setUserAgent("Mozilla/5.0 VerifiedWebView/1.0", forHost: "example.invalid")
        let response = try XCTUnwrap(HTTPURLResponse(
            url: rootURL,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Set-Cookie": "cf_clearance=verified123; Domain=.example.invalid; Path=/; Secure"]
        ))
        jar.captureCookies(from: response, for: rootURL)

        var reqCDN = URLRequest(url: cdnURL)
        jar.applyCookies(to: &reqCDN)
        XCTAssertEqual(reqCDN.value(forHTTPHeaderField: "User-Agent"), "Mozilla/5.0 VerifiedWebView/1.0")
        XCTAssertEqual(reqCDN.value(forHTTPHeaderField: "Cookie"), "cf_clearance=verified123")

        var reqOther = URLRequest(url: otherURL)
        jar.applyCookies(to: &reqOther)
        XCTAssertNil(reqOther.value(forHTTPHeaderField: "User-Agent"))
        XCTAssertNil(reqOther.value(forHTTPHeaderField: "Cookie"))

        jar.clearCookies(forHost: "example.invalid")
        var reqAfterClear = URLRequest(url: cdnURL)
        jar.applyCookies(to: &reqAfterClear)
        XCTAssertNil(reqAfterClear.value(forHTTPHeaderField: "User-Agent"))
        XCTAssertNil(reqAfterClear.value(forHTTPHeaderField: "Cookie"))
    }
}
