import XCTest
@testable import ReaderCore

final class EPUBAndLocalFolderTests: XCTestCase {
    private static let minimalPNG = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82
    ])

    func testEPUBSpineOrderingOverridesAlphabeticalNames() throws {
        let containerXML = """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        let opfXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <manifest>
            <item id="p_z" href="images/z_first.png" media-type="image/png"/>
            <item id="p_a" href="xhtml/a_second.xhtml" media-type="application/xhtml+xml"/>
            <item id="img_a" href="images/a_second.png" media-type="image/png"/>
          </manifest>
          <spine>
            <itemref idref="p_z"/>
            <itemref idref="p_a"/>
          </spine>
        </package>
        """
        let xhtml = "<html><body><img src=\"../images/a_second.png\"/></body></html>"

        let archiveData = try LocalFolderContainer.buildStoredZip(entries: [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(containerXML.utf8)),
            ("OEBPS/content.opf", Data(opfXML.utf8)),
            ("OEBPS/xhtml/a_second.xhtml", Data(xhtml.utf8)),
            ("OEBPS/images/a_second.png", Self.minimalPNG),
            ("OEBPS/images/z_first.png", Self.minimalPNG)
        ])

        XCTAssertTrue(EPUBContainer.isEPUB(archiveData))
        let pages = try ComicArchive.pages(in: archiveData)
        XCTAssertEqual(pages.map(\.name), ["OEBPS/images/z_first.png", "OEBPS/images/a_second.png"])
        let extracted = try ComicArchive.extract(pages[0], from: archiveData)
        XCTAssertEqual(extracted, Self.minimalPNG)
    }

    func testLocalFolderPackagedAndImportedIntoLibrary() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("Volume One", isDirectory: true)
        let libRoot = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Self.minimalPNG.write(to: folder.appendingPathComponent("2.png"))
        try Self.minimalPNG.write(to: folder.appendingPathComponent("10.png"))
        try Self.minimalPNG.write(to: folder.appendingPathComponent("1.png"))

        let store = try LibraryStore(root: libRoot)
        let book = try await store.importComic(from: folder)
        XCTAssertEqual(book.title, "Volume One")
        XCTAssertEqual(book.pageCount, 3)

        let storedBytes = try Data(contentsOf: await store.bookURL(book))
        let importedPages = try ComicArchive.pages(in: storedBytes)
        XCTAssertEqual(importedPages.count, 3)
        XCTAssertTrue(importedPages[0].name.hasPrefix("0001_1.png"))
        XCTAssertTrue(importedPages[1].name.hasPrefix("0002_2.png"))
        XCTAssertTrue(importedPages[2].name.hasPrefix("0003_10.png"))
    }
}
