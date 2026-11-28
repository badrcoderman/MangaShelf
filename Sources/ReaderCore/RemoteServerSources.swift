import Foundation
#if canImport(Security)
import Security
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum RemoteServerKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case komga
    case kavita
    case suwayomi

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .komga: return "Komga"
        case .kavita: return "Kavita"
        case .suwayomi: return "Suwayomi"
        }
    }
    public var sourceIDPrefix: String { "server.\(rawValue)." }
}

public struct SavedRemoteServer: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var kind: RemoteServerKind
    public var name: String
    public var baseURL: String
    public var username: String
    public var createdAt: Date

    public init(id: UUID = UUID(), kind: RemoteServerKind, name: String,
                baseURL: String, username: String = "", createdAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.name = name
        self.baseURL = Self.normalizeBaseURL(baseURL)
        self.username = username
        self.createdAt = createdAt
    }

    public var sourceID: String { "\(kind.sourceIDPrefix)\(id.uuidString)" }

    public static func normalizeBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed
    }

    public func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let components = URLComponents(string: baseURL),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty else {
            throw ReaderFailure(ReaderText.string("Enter a valid HTTP or HTTPS server URL and name."))
        }
    }
}

public struct RemoteServerCredentials: Codable, Equatable, Sendable {
    public var apiKeyOrPassword: String
    public init(apiKeyOrPassword: String = "") {
        self.apiKeyOrPassword = apiKeyOrPassword
    }
}

public struct RemoteServerManga: Identifiable, Hashable, Sendable {
    public let id: String
    public let serverID: UUID
    public let title: String
    public let synopsis: String
    public let coverURL: String?
    public let author: String?
    public let genres: [String]
}

public struct RemoteServerChapter: Identifiable, Hashable, Sendable {
    public let id: String
    public let seriesID: String
    public let title: String
    public let number: String?
    public let pageCount: Int?
}

public struct RemoteServerPage: Identifiable, Hashable, Sendable {
    public let id: Int
    public let url: String
}

/// Manages self-hosted Komga, Kavita, and Suwayomi server profiles & Keychain credentials
/// (falling back to ephemeral in-memory storage when Keychain entitlements are unavailable in tests).
public actor RemoteServerStore {
    private let configURL: URL
    private let manager = FileManager.default
    private var servers: [SavedRemoteServer] = []
    private var ephemeralSecrets: [UUID: RemoteServerCredentials] = [:]

    public init(root: URL) throws {
        self.configURL = root.appendingPathComponent("remote-servers.json")
        if manager.fileExists(atPath: configURL.path) {
            let data = try LibraryStore.readBounded(configURL, maximum: 2 * 1024 * 1024)
            servers = (try? JSONDecoder().decode([SavedRemoteServer].self, from: data)) ?? []
        }
    }

    public func list() -> [SavedRemoteServer] { servers }

    public func save(_ server: SavedRemoteServer, credentials: RemoteServerCredentials?) throws {
        var clean = server
        clean.baseURL = SavedRemoteServer.normalizeBaseURL(server.baseURL)
        try clean.validate()

        if let idx = servers.firstIndex(where: { $0.id == clean.id }) {
            servers[idx] = clean
        } else {
            servers.append(clean)
        }
        try persist()

        if let credentials {
            saveSecret(credentials, for: clean.id)
        }
    }

    public func remove(id: UUID) throws {
        servers.removeAll { $0.id == id }
        try persist()
        deleteSecret(for: id)
    }

    public func credentials(for id: UUID) -> RemoteServerCredentials {
        if let fallback = ephemeralSecrets[id] { return fallback }
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.mangashelf.remote-servers",
            kSecAttrAccount as String: id.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let decoded = try? JSONDecoder().decode(RemoteServerCredentials.self, from: data) else {
            return RemoteServerCredentials()
        }
        return decoded
        #else
        return RemoteServerCredentials()
        #endif
    }

    private func saveSecret(_ secret: RemoteServerCredentials, for id: UUID) {
        #if canImport(Security)
        guard let data = try? JSONEncoder().encode(secret) else { return }
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.mangashelf.remote-servers",
            kSecAttrAccount as String: id.uuidString
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = baseQuery
            for (k, v) in attributes { addQuery[k] = v }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus == errSecMissingEntitlement || addStatus == errSecInteractionNotAllowed {
                ephemeralSecrets[id] = secret
            }
        } else if status == errSecMissingEntitlement || status == errSecInteractionNotAllowed {
            ephemeralSecrets[id] = secret
        }
        #else
        ephemeralSecrets[id] = secret
        #endif
    }

    private func deleteSecret(for id: UUID) {
        ephemeralSecrets.removeValue(forKey: id)
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.mangashelf.remote-servers",
            kSecAttrAccount as String: id.uuidString
        ]
        SecItemDelete(query as CFDictionary)
        #endif
    }

    private func persist() throws {
        try manager.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoded = try JSONEncoder().encode(servers)
        try encoded.write(to: configURL, options: .atomic)
    }
}

public protocol RemoteServerTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public struct URLSessionRemoteServerTransport: RemoteServerTransport {
    public init() {}
    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 90
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, data.count <= 32 * 1024 * 1024 else {
            throw ReaderFailure(ReaderText.string("The remote server returned an invalid response."))
        }
        return (data, http.statusCode)
    }
}

/// Unified REST client for Komga, Kavita, and Suwayomi servers.
public actor RemoteServerClient {
    private let transport: RemoteServerTransport
    private var kavitaTokens: [UUID: String] = [:]

    public init(transport: RemoteServerTransport = URLSessionRemoteServerTransport()) {
        self.transport = transport
    }

    public func testConnection(server: SavedRemoteServer, credentials: RemoteServerCredentials) async throws {
        try server.validate()
        _ = try await listSeries(server: server, credentials: credentials, query: "", page: 0)
    }

    public func authHeaders(server: SavedRemoteServer, credentials: RemoteServerCredentials) async throws -> [String: String] {
        switch server.kind {
        case .komga:
            var headers: [String: String] = ["Accept": "application/json"]
            if !server.username.isEmpty {
                let raw = "\(server.username):\(credentials.apiKeyOrPassword)"
                headers["Authorization"] = "Basic " + Data(raw.utf8).base64EncodedString()
            } else if !credentials.apiKeyOrPassword.isEmpty {
                headers["X-API-Key"] = credentials.apiKeyOrPassword
            }
            return headers
        case .kavita:
            let token = try await authenticateKavita(server: server, credentials: credentials)
            return ["Accept": "application/json", "Authorization": "Bearer \(token)"]
        case .suwayomi:
            var headers: [String: String] = ["Accept": "application/json"]
            if !server.username.isEmpty || !credentials.apiKeyOrPassword.isEmpty {
                let raw = "\(server.username):\(credentials.apiKeyOrPassword)"
                headers["Authorization"] = "Basic " + Data(raw.utf8).base64EncodedString()
            }
            return headers
        }
    }

    public func listSeries(
        server: SavedRemoteServer,
        credentials: RemoteServerCredentials,
        query: String,
        page: Int = 0
    ) async throws -> [RemoteServerManga] {
        let headers = try await authHeaders(server: server, credentials: credentials)
        let encodedQuery = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        switch server.kind {
        case .komga:
            let path = encodedQuery.isEmpty
                ? "/api/v1/series?page=\(max(0, page))&size=30"
                : "/api/v1/series?search=\(encodedQuery)&page=\(max(0, page))&size=30"
            let data = try await get(url: server.baseURL + path, headers: headers)
            let decoded = try JSONDecoder().decode(KomgaSeriesPage.self, from: data)
            return decoded.content.map { item in
                RemoteServerManga(
                    id: item.id,
                    serverID: server.id,
                    title: item.metadata?.title ?? item.name,
                    synopsis: item.metadata?.summary ?? "",
                    coverURL: "\(server.baseURL)/api/v1/series/\(item.id)/thumbnail",
                    author: nil,
                    genres: item.metadata?.genres ?? []
                )
            }
        case .kavita:
            let urlStr = "\(server.baseURL)/api/Series/v2?PageNumber=\(max(1, page + 1))&PageSize=30"
            var req = try makeRequest(url: urlStr, method: "POST", headers: headers)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(KavitaFilterPayload(nameQuery: query))
            let (data, status) = try await transport.send(req)
            guard (200...299).contains(status) else {
                throw ReaderFailure(ReaderText.string("Could not sign in to the remote server."))
            }
            let items = try JSONDecoder().decode([KavitaSeriesItem].self, from: data)
            return items.map { item in
                RemoteServerManga(
                    id: String(item.id),
                    serverID: server.id,
                    title: item.name,
                    synopsis: item.summary ?? "",
                    coverURL: "\(server.baseURL)/api/Image/series-cover?seriesId=\(item.id)",
                    author: nil,
                    genres: []
                )
            }
        case .suwayomi:
            let path = encodedQuery.isEmpty
                ? "/api/v1/category/0"
                : "/api/v1/manga/list?query=\(encodedQuery)"
            let data = try await get(url: server.baseURL + path, headers: headers)
            let items = try JSONDecoder().decode([SuwayomiMangaItem].self, from: data)
            return items
                .filter { query.isEmpty || $0.title.localizedStandardContains(query) }
                .map { item in
                    RemoteServerManga(
                        id: String(item.id),
                        serverID: server.id,
                        title: item.title,
                        synopsis: item.description ?? "",
                        coverURL: item.thumbnailUrl.map { server.baseURL + $0 },
                        author: item.author,
                        genres: item.genre ?? []
                    )
                }
        }
    }

    public func listChapters(
        server: SavedRemoteServer,
        credentials: RemoteServerCredentials,
        seriesID: String
    ) async throws -> [RemoteServerChapter] {
        let headers = try await authHeaders(server: server, credentials: credentials)
        switch server.kind {
        case .komga:
            let data = try await get(
                url: "\(server.baseURL)/api/v1/series/\(seriesID)/books?size=500&unpaged=true",
                headers: headers
            )
            let decoded = try JSONDecoder().decode(KomgaBookPage.self, from: data)
            return decoded.content.map { book in
                RemoteServerChapter(
                    id: book.id,
                    seriesID: seriesID,
                    title: book.metadata?.title ?? book.name,
                    number: book.metadata?.number ?? String(book.number ?? 0),
                    pageCount: book.media?.pagesCount
                )
            }
        case .kavita:
            let data = try await get(
                url: "\(server.baseURL)/api/Series/volumes?seriesId=\(seriesID)",
                headers: headers
            )
            let volumes = try JSONDecoder().decode([KavitaVolume].self, from: data)
            return volumes.flatMap(\.chapters).map { ch in
                RemoteServerChapter(
                    id: String(ch.id),
                    seriesID: seriesID,
                    title: ch.titleName ?? ch.range ?? ReaderText.string("Chapter"),
                    number: ch.number,
                    pageCount: ch.pages
                )
            }
        case .suwayomi:
            let data = try await get(
                url: "\(server.baseURL)/api/v1/manga/\(seriesID)/chapters",
                headers: headers
            )
            let items = try JSONDecoder().decode([SuwayomiChapterItem].self, from: data)
            return items.map { ch in
                RemoteServerChapter(
                    id: String(ch.index),
                    seriesID: seriesID,
                    title: ch.name,
                    number: ch.chapterNumber.map { $0.truncatingRemainder(dividingBy: 1) == 0 ? String(Int($0)) : String($0) },
                    pageCount: ch.pageCount
                )
            }
        }
    }

    public func listPages(
        server: SavedRemoteServer,
        credentials: RemoteServerCredentials,
        chapter: RemoteServerChapter
    ) async throws -> [RemoteServerPage] {
        let headers = try await authHeaders(server: server, credentials: credentials)
        switch server.kind {
        case .komga:
            let data = try await get(
                url: "\(server.baseURL)/api/v1/books/\(chapter.id)/pages",
                headers: headers
            )
            let pages = try JSONDecoder().decode([KomgaPageItem].self, from: data)
            return pages.map { p in
                RemoteServerPage(id: p.number, url: "\(server.baseURL)/api/v1/books/\(chapter.id)/pages/\(p.number)")
            }
        case .kavita:
            let total = max(1, chapter.pageCount ?? 1)
            return (0..<total).map { index in
                RemoteServerPage(
                    id: index + 1,
                    url: "\(server.baseURL)/api/Reader/image?chapterId=\(chapter.id)&page=\(index)"
                )
            }
        case .suwayomi:
            let count = max(1, chapter.pageCount ?? 1)
            return (0..<count).map { index in
                RemoteServerPage(
                    id: index + 1,
                    url: "\(server.baseURL)/api/v1/manga/\(chapter.seriesID)/chapter/\(chapter.id)/page/\(index)"
                )
            }
        }
    }

    public func fetchImage(
        server: SavedRemoteServer,
        credentials: RemoteServerCredentials,
        pageURL: String
    ) async throws -> Data {
        let headers = try await authHeaders(server: server, credentials: credentials)
        return try await get(url: pageURL, headers: headers)
    }

    private func authenticateKavita(server: SavedRemoteServer, credentials: RemoteServerCredentials) async throws -> String {
        if let cached = kavitaTokens[server.id] { return cached }
        var req = try makeRequest(url: "\(server.baseURL)/api/Plugin/authenticate?apiKey=\(credentials.apiKeyOrPassword)&pluginName=MangaShelf", method: "POST", headers: ["Accept": "application/json"])
        if !server.username.isEmpty && credentials.apiKeyOrPassword.isEmpty {
            req.url = URL(string: "\(server.baseURL)/api/Account/login")
        }
        let (data, status) = try await transport.send(req)
        guard (200...299).contains(status),
              let auth = try? JSONDecoder().decode(KavitaAuthResponse.self, from: data),
              !auth.token.isEmpty else {
            throw ReaderFailure(ReaderText.string("Could not authenticate with Kavita."))
        }
        kavitaTokens[server.id] = auth.token
        return auth.token
    }

    private func get(url: String, headers: [String: String]) async throws -> Data {
        let req = try makeRequest(url: url, method: "GET", headers: headers)
        let (data, status) = try await transport.send(req)
        guard (200...299).contains(status) else {
            if status == 401 || status == 403 {
                throw ReaderFailure(ReaderText.string("Remote server authentication failed."))
            }
            throw ReaderFailure(ReaderText.string("The remote server returned an invalid response."))
        }
        return data
    }

    private func makeRequest(url: String, method: String, headers: [String: String]) throws -> URLRequest {
        guard let parsed = URL(string: url),
              ["http", "https"].contains(parsed.scheme?.lowercased() ?? ""),
              parsed.host != nil else {
            throw ReaderFailure(ReaderText.string("Enter a valid HTTP or HTTPS server URL and name."))
        }
        var request = URLRequest(url: parsed)
        request.httpMethod = method
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }

    private struct KomgaSeriesPage: Decodable { let content: [KomgaSeriesItem] }
    private struct KomgaSeriesItem: Decodable {
        let id: String
        let name: String
        let metadata: KomgaSeriesMeta?
    }
    private struct KomgaSeriesMeta: Decodable {
        let title: String?
        let summary: String?
        let genres: [String]?
    }
    private struct KomgaBookPage: Decodable { let content: [KomgaBookItem] }
    private struct KomgaBookItem: Decodable {
        let id: String
        let name: String
        let number: Int?
        let metadata: KomgaBookMeta?
        let media: KomgaMedia?
    }
    private struct KomgaBookMeta: Decodable { let title: String?; let number: String? }
    private struct KomgaMedia: Decodable { let pagesCount: Int? }
    private struct KomgaPageItem: Decodable { let number: Int }

    private struct KavitaFilterPayload: Encodable {
        let nameQuery: String
    }
    private struct KavitaAuthResponse: Decodable { let token: String }
    private struct KavitaSeriesItem: Decodable { let id: Int; let name: String; let summary: String? }
    private struct KavitaVolume: Decodable { let chapters: [KavitaChapter] }
    private struct KavitaChapter: Decodable { let id: Int; let range: String?; let number: String?; let titleName: String?; let pages: Int? }

    private struct SuwayomiMangaItem: Decodable {
        let id: Int
        let title: String
        let description: String?
        let thumbnailUrl: String?
        let author: String?
        let genre: [String]?
    }
    private struct SuwayomiChapterItem: Decodable {
        let index: Int
        let name: String
        let chapterNumber: Double?
        let pageCount: Int?
    }
}
