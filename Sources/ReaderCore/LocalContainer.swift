import Foundation
import CSafeArchive

/// Parses EPUB manga/comic containers (OPF manifest + spine order via CSafeArchive)
/// and packages local image folders into deterministic CBZ containers.
public enum EPUBContainer {
    private static let supportedImageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "gif", "heic", "avif"
    ]

    private static var zipLimits: ms_zip_limits {
        ms_zip_limits(
            entry_limit: 4096,
            entry_bytes_limit: UInt32(ComicArchive.maximumPageBytes),
            total_bytes_limit: 1024 * 1024 * 1024,
            ratio_limit: 500
        )
    }

    public static func isEPUB(_ data: Data) -> Bool {
        guard data.count <= ComicArchive.maximumArchiveBytes else { return false }
        var detected = false
        data.withUnsafeBytes { buffer in
            var archive = ms_zip()
            guard ms_zip_open(buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count, zipLimits, &archive) == MS_OK else {
                return
            }
            var entry = ms_zip_entry()
            while ms_zip_next(&archive, &entry) == MS_OK {
                guard let ptr = entry.name,
                      let name = String(bytes: UnsafeBufferPointer(start: ptr, count: Int(entry.name_length)), encoding: .utf8)
                else { continue }
                if name == "META-INF/container.xml" || name == "mimetype" || name.lowercased().hasSuffix(".opf") {
                    detected = true
                    break
                }
            }
        }
        return detected
    }

    public static func pages(in data: Data) throws -> [ArchivePage] {
        guard data.count <= ComicArchive.maximumArchiveBytes else {
            throw ReaderFailure(ReaderText.string("The file exceeds 256 MB."))
        }
        var indexByPath: [String: Int] = [:]
        var sizeByPath: [String: Int] = [:]
        var orderedPaths: [String] = []
        var extractedByLowerPath: [String: Data] = [:]
        var opfPaths: [String] = []
        var containerData: Data?

        try data.withUnsafeBytes { buffer in
            var archive = ms_zip()
            guard ms_zip_open(buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count, zipLimits, &archive) == MS_OK else {
                throw ReaderFailure(ReaderText.string("Invalid file structure or incomplete data."))
            }
            var entry = ms_zip_entry()
            var index = 0
            while true {
                let status = ms_zip_next(&archive, &entry)
                if status == MS_DONE { break }
                guard status == MS_OK else {
                    throw ReaderFailure(ReaderText.string("Could not read the archive."))
                }
                guard let ptr = entry.name,
                      let name = String(bytes: UnsafeBufferPointer(start: ptr, count: Int(entry.name_length)), encoding: .utf8)
                else {
                    throw ReaderFailure(ReaderText.string("Invalid filename; UTF-8 is required."))
                }
                let normalized = normalizeZIPPath(name)
                indexByPath[normalized] = index
                sizeByPath[normalized] = Int(entry.uncompressed_size)
                orderedPaths.append(normalized)

                let lower = normalized.lowercased()
                let isMetadataOrMarkup = normalized == "META-INF/container.xml" ||
                    lower.hasSuffix(".opf") || lower.hasSuffix(".xhtml") ||
                    lower.hasSuffix(".html") || lower.hasSuffix(".htm")
                if isMetadataOrMarkup && entry.uncompressed_size > 0 && entry.uncompressed_size <= 8 * 1024 * 1024 {
                    var bytes = Data(count: Int(entry.uncompressed_size))
                    let capacity = bytes.count
                    let res = bytes.withUnsafeMutableBytes { out in
                        ms_zip_extract(&archive, &entry, out.bindMemory(to: UInt8.self).baseAddress, capacity)
                    }
                    if res == MS_OK {
                        if normalized == "META-INF/container.xml" {
                            containerData = bytes
                        }
                        if lower.hasSuffix(".opf") {
                            opfPaths.append(normalized)
                        }
                        extractedByLowerPath[lower] = bytes
                    }
                }
                index += 1
            }
        }

        let chosenOPF: String? = containerData.flatMap(parseContainerOPFPath) ?? opfPaths.first
        var spineImagePaths: [String] = []
        var seen = Set<String>()

        if let opfPath = chosenOPF, let opfData = extractedByLowerPath[opfPath.lowercased()] {
            let opfDir = (opfPath as NSString).deletingLastPathComponent
            let parsedOPF = parseOPF(opfData)
            for itemRef in parsedOPF.spineIDRefs {
                guard let manifestItem = parsedOPF.manifest[itemRef] else { continue }
                let resolved = resolveRelative(href: manifestItem.href, baseDir: opfDir)
                let ext = (resolved as NSString).pathExtension.lowercased()
                if supportedImageExtensions.contains(ext), indexByPath[resolved] != nil, seen.insert(resolved).inserted {
                    spineImagePaths.append(resolved)
                } else if (ext == "xhtml" || ext == "html" || ext == "htm"),
                          let htmlData = extractedByLowerPath[resolved.lowercased()] {
                    let htmlDir = (resolved as NSString).deletingLastPathComponent
                    for src in extractImageSources(from: htmlData) {
                        let imagePath = resolveRelative(href: src, baseDir: htmlDir)
                        let imgExt = (imagePath as NSString).pathExtension.lowercased()
                        if supportedImageExtensions.contains(imgExt),
                           indexByPath[imagePath] != nil,
                           seen.insert(imagePath).inserted {
                            spineImagePaths.append(imagePath)
                        }
                    }
                }
            }
            for item in parsedOPF.manifestOrdered {
                let resolved = resolveRelative(href: item.href, baseDir: opfDir)
                let ext = (resolved as NSString).pathExtension.lowercased()
                if supportedImageExtensions.contains(ext),
                   indexByPath[resolved] != nil,
                   !item.properties.contains("nav"),
                   !item.properties.contains("cover-image") || spineImagePaths.isEmpty,
                   seen.insert(resolved).inserted {
                    if !spineImagePaths.contains(resolved) && parsedOPF.spineIDRefs.isEmpty {
                        spineImagePaths.append(resolved)
                    }
                }
            }
        }

        if spineImagePaths.isEmpty {
            let fallback = orderedPaths.filter { path in
                let ext = (path as NSString).pathExtension.lowercased()
                return supportedImageExtensions.contains(ext) &&
                    !path.hasPrefix("__MACOSX/") &&
                    !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) &&
                    (sizeByPath[path] ?? 0) > 0
            }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            spineImagePaths = fallback
        }

        guard !spineImagePaths.isEmpty else {
            throw ReaderFailure(ReaderText.string("No supported page images were found in the file."))
        }

        return spineImagePaths.compactMap { path in
            guard let id = indexByPath[path], let size = sizeByPath[path], size > 0 else { return nil }
            return ArchivePage(id: id, name: path, size: size)
        }
    }

    private static func parseContainerOPFPath(_ data: Data) -> String? {
        let delegate = ContainerXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.rootFilePath.map(normalizeZIPPath)
    }

    private struct ManifestEntry {
        let id: String
        let href: String
        let mediaType: String
        let properties: String
    }

    private struct ParsedOPF {
        let manifest: [String: ManifestEntry]
        let manifestOrdered: [ManifestEntry]
        let spineIDRefs: [String]
    }

    private static func parseOPF(_ data: Data) -> ParsedOPF {
        let delegate = OPFXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return ParsedOPF(
            manifest: delegate.manifest,
            manifestOrdered: delegate.manifestOrdered,
            spineIDRefs: delegate.spineIDRefs
        )
    }

    private static func extractImageSources(from htmlData: Data) -> [String] {
        guard let text = String(data: htmlData, encoding: .utf8) ?? String(data: htmlData, encoding: .isoLatin1) else {
            return []
        }
        let pattern = #"(?:src|xlink:href|href)\s*=\s*["']([^"'#]+)["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            guard match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: text) else { return nil }
            let candidate = String(text[r])
            let ext = (candidate as NSString).pathExtension.lowercased()
            return supportedImageExtensions.contains(ext) ? candidate : nil
        }
    }

    private static func normalizeZIPPath(_ path: String) -> String {
        let components = path.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: true)
        var resolved: [String] = []
        for component in components {
            if component == "." { continue }
            if component == ".." {
                if !resolved.isEmpty { resolved.removeLast() }
            } else {
                resolved.append(String(component))
            }
        }
        return resolved.joined(separator: "/")
    }

    private static func resolveRelative(href: String, baseDir: String) -> String {
        let decoded = href.removingPercentEncoding ?? href
        if baseDir.isEmpty { return normalizeZIPPath(decoded) }
        return normalizeZIPPath(baseDir + "/" + decoded)
    }

    private final class ContainerXMLDelegate: NSObject, XMLParserDelegate {
        var rootFilePath: String?
        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            if local == "rootfile", rootFilePath == nil, let fullPath = attributeDict["full-path"] {
                rootFilePath = fullPath
            }
        }
    }

    private final class OPFXMLDelegate: NSObject, XMLParserDelegate {
        var manifest: [String: ManifestEntry] = [:]
        var manifestOrdered: [ManifestEntry] = []
        var spineIDRefs: [String] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            if local == "item", let id = attributeDict["id"], let href = attributeDict["href"] {
                let entry = ManifestEntry(
                    id: id,
                    href: href,
                    mediaType: attributeDict["media-type"] ?? "",
                    properties: attributeDict["properties"] ?? ""
                )
                manifest[id] = entry
                manifestOrdered.append(entry)
            } else if local == "itemref", let idref = attributeDict["idref"] {
                spineIDRefs.append(idref)
            }
        }
    }
}

/// Scans a local folder of manga images and writes a deterministic stored-entry CBZ container.
public enum LocalFolderContainer {
    private static let supportedImageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "gif", "heic", "avif"
    ]

    public static func imageURLs(in directoryURL: URL) throws -> [URL] {
        let manager = FileManager.default
        let resolvedRoot = directoryURL.resolvingSymlinksInPath().standardizedFileURL
        guard let enumerator = manager.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw ReaderFailure(ReaderText.string("Could not read the selected folder."))
        }

        var collected: [URL] = []
        var totalBytes = 0
        for case let fileURL as URL in enumerator {
            let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if values.isSymbolicLink == true { continue }
            guard values.isRegularFile == true else { continue }
            let ext = fileURL.pathExtension.lowercased()
            guard supportedImageExtensions.contains(ext) else { continue }
            let size = values.fileSize ?? 0
            guard size > 0, size <= ComicArchive.maximumPageBytes else { continue }
            guard totalBytes + size <= ComicArchive.maximumArchiveBytes else {
                throw ReaderFailure(ReaderText.string("The folder exceeds 256 MB."))
            }
            totalBytes += size
            collected.append(fileURL)
            guard collected.count <= 4096 else {
                throw ReaderFailure(ReaderText.string("The archive exceeds the allowed size or file count."))
            }
        }

        guard !collected.isEmpty else {
            throw ReaderFailure(ReaderText.string("No supported page images were found in the folder."))
        }
        return collected.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    public static func packageCBZ(from directoryURL: URL) throws -> (title: String, data: Data, pageCount: Int) {
        let root = directoryURL.resolvingSymlinksInPath().standardizedFileURL
        let urls = try imageURLs(in: root)
        var entries: [(name: String, data: Data)] = []
        entries.reserveCapacity(urls.count)
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        for (index, url) in urls.enumerated() {
            let rawRel = url.path.hasPrefix(prefix) ? String(url.path.dropFirst(prefix.count)) : url.lastPathComponent
            let name = String(format: "%04d_%@", index + 1, rawRel.replacingOccurrences(of: "/", with: "_"))
            let data = try LibraryStore.readBounded(url, maximum: ComicArchive.maximumPageBytes)
            entries.append((name: name, data: data))
        }
        let archiveData = try buildStoredZip(entries: entries)
        let title = directoryURL.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return (title: title.isEmpty ? ReaderText.string("Local folder") : title, data: archiveData, pageCount: entries.count)
    }

    static func buildStoredZip(entries: [(name: String, data: Data)]) throws -> Data {
        var archive = Data()
        var centralDirectory = Data()

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            guard nameData.count <= Int(UInt16.max), entry.data.count <= Int(UInt32.max) else {
                throw ReaderFailure(ReaderText.string("The archive exceeds the allowed size or file count."))
            }
            let crc = crc32(entry.data)
            let localOffset = UInt32(archive.count)

            archive.appendUInt32LE(0x04034b50)
            archive.appendUInt16LE(20)
            archive.appendUInt16LE(0x0800) // UTF-8 filename flag
            archive.appendUInt16LE(0)      // STORE
            archive.appendUInt16LE(0)
            archive.appendUInt16LE(0)
            archive.appendUInt32LE(crc)
            archive.appendUInt32LE(UInt32(entry.data.count))
            archive.appendUInt32LE(UInt32(entry.data.count))
            archive.appendUInt16LE(UInt16(nameData.count))
            archive.appendUInt16LE(0)
            archive.append(nameData)
            archive.append(entry.data)

            centralDirectory.appendUInt32LE(0x02014b50)
            centralDirectory.appendUInt16LE(20)
            centralDirectory.appendUInt16LE(20)
            centralDirectory.appendUInt16LE(0x0800)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt32LE(crc)
            centralDirectory.appendUInt32LE(UInt32(entry.data.count))
            centralDirectory.appendUInt32LE(UInt32(entry.data.count))
            centralDirectory.appendUInt16LE(UInt16(nameData.count))
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt32LE(0)
            centralDirectory.appendUInt32LE(localOffset)
            centralDirectory.append(nameData)
        }

        let centralOffset = UInt32(archive.count)
        let centralSize = UInt32(centralDirectory.count)
        archive.append(centralDirectory)

        archive.appendUInt32LE(0x06054b50)
        archive.appendUInt16LE(0)
        archive.appendUInt16LE(0)
        archive.appendUInt16LE(UInt16(entries.count))
        archive.appendUInt16LE(UInt16(entries.count))
        archive.appendUInt32LE(centralSize)
        archive.appendUInt32LE(centralOffset)
        archive.appendUInt16LE(0)
        return archive
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = UInt32(bitPattern: -Int32(crc & 1))
                crc = (crc >> 1) ^ (0xEDB8_8320 & mask)
            }
        }
        return ~crc
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
