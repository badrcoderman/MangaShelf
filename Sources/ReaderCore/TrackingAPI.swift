import Foundation

public struct TrackingHTTPRequest: Sendable {
    public let url: URL
    public let method: String
    public let headers: [String: String]
    public let body: Data?
    public init(url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil) {
        self.url = url; self.method = method; self.headers = headers; self.body = body
    }
}
public struct TrackingHTTPResponse: Sendable {
    public let data: Data
    public let status: Int
    public let retryAfter: String?
    public init(data: Data, status: Int = 200, retryAfter: String? = nil) { self.data = data; self.status = status; self.retryAfter = retryAfter }
}
public protocol TrackingHTTPTransport: Sendable {
    func send(_ request: TrackingHTTPRequest) async throws -> TrackingHTTPResponse
}
private final class TrackingRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // No bearer token or token exchange body is forwarded to a redirect target.
        completionHandler(nil)
    }
}
public struct URLSessionTrackingTransport: TrackingHTTPTransport {
    public init() {}
    public func send(_ request: TrackingHTTPRequest) async throws -> TrackingHTTPResponse {
        guard request.url.scheme == "https",
              ["graphql.anilist.co", "api.myanimelist.net", "myanimelist.net",
               "api.bgm.tv", "bgm.tv", "api.mangaupdates.com",
               "api.mangabaka.dev", "mangabaka.dev"].contains(request.url.host ?? ""),
              request.url.user == nil, request.url.password == nil, request.url.port == nil,
              (request.body?.count ?? 0) <= 64 * 1024 else { throw TrackingFailure.invalidConfiguration }
        try Task.checkCancellation()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false; configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil; configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30; configuration.timeoutIntervalForResource = 60
        let delegate = TrackingRedirectDelegate()
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var outgoing = URLRequest(url: request.url); outgoing.httpMethod = request.method; outgoing.httpBody = request.body
        for (key, value) in request.headers { outgoing.setValue(value, forHTTPHeaderField: key) }
        outgoing.setValue("application/json", forHTTPHeaderField: "Accept")
        let stream: URLSession.AsyncBytes
        let response: URLResponse
        do { (stream, response) = try await session.bytes(for: outgoing) }
        catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            throw TrackingFailure.network
        }
        guard let http = response as? HTTPURLResponse else { throw TrackingFailure.invalidResponse }
        let maximum = 2 * 1024 * 1024
        guard response.expectedContentLength <= Int64(maximum) else { throw TrackingFailure.responseTooLarge }
        var data = Data()
        do {
            for try await byte in stream {
                guard data.count < maximum else { throw TrackingFailure.responseTooLarge }
                data.append(byte)
                if data.count % 65536 == 0 { try Task.checkCancellation() }
            }
        } catch let failure as TrackingFailure { throw failure }
        catch { try Task.checkCancellation(); throw TrackingFailure.network }
        try Task.checkCancellation()
        return TrackingHTTPResponse(data: data, status: http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
    }
}

public protocol TrackingServiceAPI: Sendable {
    var service: TrackingService { get }
    func viewer(credential: TrackingCredential) async throws -> TrackingViewer
    func search(_ query: String, credential: TrackingCredential) async throws -> [TrackingMedia]
    func media(id: String, credential: TrackingCredential) async throws -> TrackingMedia
    func saveProgress(media: TrackingMedia, progress: Int, credential: TrackingCredential) async throws -> TrackingRemoteEntry
    func refresh(credential: TrackingCredential, clientID: String) async throws -> TrackingCredential
}

public struct TrackingAPI: TrackingServiceAPI {
    public let service: TrackingService
    private let transport: any TrackingHTTPTransport
    public init(service: TrackingService, transport: any TrackingHTTPTransport = URLSessionTrackingTransport()) {
        self.service = service; self.transport = transport
    }
    private func send(_ request: TrackingHTTPRequest) async throws -> Data {
        let response = try await transport.send(request)
        try Task.checkCancellation()
        guard response.data.count <= 2 * 1024 * 1024 else { throw TrackingFailure.responseTooLarge }
        guard response.status != 401 else { throw TrackingFailure.authentication }
        guard (200...299).contains(response.status) else {
            throw TrackingFailure.http(response.status, retryAfter: DownloadPolicy.retryAfter(response.retryAfter))
        }
        return response.data
    }
    private func graphql<T: Decodable>(_ type: T.Type, query: String, variables: [String: Any] = [:], credential: TrackingCredential) async throws -> T {
        let data = try await send(TrackingHTTPRequest(url: URL(string: "https://graphql.anilist.co")!, method: "POST",
            headers: ["Authorization": "Bearer " + credential.accessToken, "Content-Type": "application/json"],
            body: JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])))
        let envelope: GraphQLResponse<T>
        do { envelope = try JSONDecoder().decode(GraphQLResponse<T>.self, from: data) }
        catch { throw TrackingFailure.invalidResponse }
        if let error = envelope.errors?.first {
            if error.status == 401 { throw TrackingFailure.authentication }
            throw TrackingFailure.http(error.status ?? 400, retryAfter: nil)
        }
        guard let result = envelope.data else { throw TrackingFailure.invalidResponse }
        return result
    }
    private func mal<T: Decodable>(_ type: T.Type, path: String, query: [URLQueryItem] = [], method: String = "GET",
                                   form: [String: String]? = nil, credential: TrackingCredential) async throws -> T {
        var url = URLComponents(string: "https://api.myanimelist.net/v2" + path)!
        url.queryItems = query.isEmpty ? nil : query
        var headers = ["Authorization": "Bearer " + credential.accessToken]
        if form != nil { headers["Content-Type"] = "application/x-www-form-urlencoded" }
        let data = try await send(TrackingHTTPRequest(url: url.url!, method: method, headers: headers, body: form.map(Self.formData)))
        do { return try JSONDecoder().decode(type, from: data) } catch { throw TrackingFailure.invalidResponse }
    }
    public func viewer(credential: TrackingCredential) async throws -> TrackingViewer {
        switch service {
        case .anilist:
            let result = try await graphql(ViewerData.self, query: "query { Viewer { id name } }", credential: credential)
            guard let viewer = result.Viewer, viewer.id > 0 else { throw TrackingFailure.invalidResponse }
            return try TrackingViewer(id: String(viewer.id), name: viewer.name)
        case .myanimelist:
            let viewer = try await mal(WireViewer.self, path: "/users/@me", credential: credential)
            guard viewer.id > 0 else { throw TrackingFailure.invalidResponse }
            return try TrackingViewer(id: String(viewer.id), name: viewer.name)
        case .bangumi:
            let data = try await jsonRequest(url: "https://api.bgm.tv/v0/me", method: "GET", credential: credential)
            let decoded = try decode(BangumiViewer.self, from: data)
            let displayName = decoded.nickname?.isEmpty == false ? decoded.nickname! : decoded.username
            return try TrackingViewer(id: String(decoded.id), name: displayName)
        case .mangaupdates:
            let data = try await jsonRequest(url: "https://api.mangaupdates.com/v1/account/profile", method: "GET", credential: credential)
            let decoded = try decode(MUProfile.self, from: data)
            return try TrackingViewer(id: String(decoded.user_id), name: decoded.username)
        case .mangabaka:
            let data = try await jsonRequest(url: "https://api.mangabaka.dev/v1/me", method: "GET", credential: credential)
            let decoded = try decode(MangaBakaUser.self, from: data)
            return try TrackingViewer(id: decoded.id, name: decoded.username)
        }
    }
    public func search(_ query: String, credential: TrackingCredential) async throws -> [TrackingMedia] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 256 else { throw TrackingFailure.invalidConfiguration }
        switch service {
        case .anilist:
            let result = try await graphql(SearchData.self,
                query: "query ($search:String!) { Page(page:1,perPage:20) { media(search:$search,type:MANGA) { id title { romaji english native } format chapters mediaListEntry { progress status } } } }",
                variables: ["search": text], credential: credential)
            guard result.Page.media.count <= 20 else { throw TrackingFailure.invalidResponse }
            return try result.Page.media.map { try $0.model() }
        case .myanimelist:
            let result = try await mal(MALSearch.self, path: "/manga", query: [.init(name: "q", value: text), .init(name: "limit", value: "20"), .init(name: "fields", value: "num_chapters,media_type,my_list_status")], credential: credential)
            guard result.data.count <= 20 else { throw TrackingFailure.invalidResponse }
            return try result.data.map { try $0.node.model() }
        case .bangumi:
            let payload = try JSONEncoder().encode(BangumiSearchRequest(keyword: text, filter: .init(type: [1])))
            let data = try await jsonRequest(url: "https://api.bgm.tv/v0/search/subjects", method: "POST", body: payload, credential: credential)
            let result = try decode(BangumiSearchResponse.self, from: data)
            return try result.data.prefix(20).map { try $0.model() }
        case .mangaupdates:
            let payload = try JSONEncoder().encode(["search": text])
            let data = try await jsonRequest(url: "https://api.mangaupdates.com/v1/series/search", method: "POST", body: payload, credential: credential)
            let result = try decode(MUSearchResponse.self, from: data)
            return try result.results.prefix(20).map { try $0.record.model() }
        case .mangabaka:
            let q = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
            let data = try await jsonRequest(url: "https://api.mangabaka.dev/v1/series/search?q=\(q)", method: "GET", credential: credential)
            let result = try decode(MangaBakaSearchResponse.self, from: data)
            return try result.data.prefix(20).map { try $0.model() }
        }
    }
    public func media(id: String, credential: TrackingCredential) async throws -> TrackingMedia {
        guard let identifier = Int(id), (1...Int(Int32.max)).contains(identifier) else { throw TrackingFailure.invalidConfiguration }
        switch service {
        case .anilist:
            let result = try await graphql(MediaData.self,
                query: "query ($id:Int!) { Media(id:$id,type:MANGA) { id title { romaji english native } format chapters mediaListEntry { progress status } } }",
                variables: ["id": identifier], credential: credential)
            guard result.Media.id == identifier else { throw TrackingFailure.invalidResponse }
            return try result.Media.model()
        case .myanimelist:
            let result = try await mal(MALMedia.self, path: "/manga/" + String(identifier), query: [.init(name: "fields", value: "num_chapters,media_type,my_list_status")], credential: credential)
            guard result.id == identifier else { throw TrackingFailure.invalidResponse }
            return try result.model()
        case .bangumi:
            let data = try await jsonRequest(url: "https://api.bgm.tv/v0/subjects/\(identifier)", method: "GET", credential: credential)
            let subject = try decode(BangumiSubject.self, from: data)
            let colData = try? await jsonRequest(url: "https://api.bgm.tv/v0/users/-/collections/\(identifier)", method: "GET", credential: credential)
            let col = colData.flatMap { try? JSONDecoder().decode(BangumiCollection.self, from: $0) }
            return try subject.model(entry: col?.model())
        case .mangaupdates:
            let data = try await jsonRequest(url: "https://api.mangaupdates.com/v1/series/\(identifier)", method: "GET", credential: credential)
            let series = try decode(MUSeries.self, from: data)
            let entryData = try? await jsonRequest(url: "https://api.mangaupdates.com/v1/lists/series/\(identifier)", method: "GET", credential: credential)
            let listEntry = entryData.flatMap { try? JSONDecoder().decode(MUListItem.self, from: $0) }
            return try series.model(entry: listEntry?.model())
        case .mangabaka:
            let data = try await jsonRequest(url: "https://api.mangabaka.dev/v1/series/\(identifier)", method: "GET", credential: credential)
            let item = try decode(MangaBakaSeries.self, from: data)
            let libData = try? await jsonRequest(url: "https://api.mangabaka.dev/v1/library/series/\(identifier)", method: "GET", credential: credential)
            let lib = libData.flatMap { try? JSONDecoder().decode(MangaBakaLibraryEntry.self, from: $0) }
            return try item.model(entry: lib?.model())
        }
    }
    public func saveProgress(media: TrackingMedia, progress: Int, credential: TrackingCredential) async throws -> TrackingRemoteEntry {
        guard let id = Int(media.id), (0...1_000_000).contains(progress), progress >= media.entry.progress else { throw TrackingFailure.invalidConfiguration }
        let result: TrackingRemoteEntry
        switch service {
        case .anilist:
            let status = media.entry.exists ? "" : ",status:CURRENT"
            let response = try await graphql(SaveData.self,
                query: "mutation ($id:Int!,$progress:Int!) { SaveMediaListEntry(mediaId:$id,progress:$progress" + status + ") { progress status } }",
                variables: ["id": id, "progress": progress], credential: credential)
            result = try response.SaveMediaListEntry.model()
        case .myanimelist:
            var form = ["num_chapters_read": String(progress)]
            if !media.entry.exists { form["status"] = "reading" }
            let response = try await mal(MALListEntry.self, path: "/manga/" + String(id) + "/my_list_status", method: "PATCH", form: form, credential: credential)
            result = try response.model()
        case .bangumi:
            if !media.entry.exists {
                let colBody = try JSONEncoder().encode(["type": 3])
                _ = try? await jsonRequest(url: "https://api.bgm.tv/v0/users/-/collections/\(id)", method: "POST", body: colBody, credential: credential)
            }
            let patchBody = try JSONEncoder().encode(["ep_status": progress])
            _ = try await jsonRequest(url: "https://api.bgm.tv/v0/users/-/collections/\(id)", method: "PATCH", body: patchBody, credential: credential)
            result = try TrackingRemoteEntry(progress: progress, status: "CURRENT", exists: true)
        case .mangaupdates:
            let payload = try JSONEncoder().encode([MUUpdateRequest(series: .init(id: id), list_id: 0, status: .init(chapter: progress))])
            let path = media.entry.exists ? "https://api.mangaupdates.com/v1/lists/series/update" : "https://api.mangaupdates.com/v1/lists/series"
            _ = try await jsonRequest(url: path, method: "POST", body: payload, credential: credential)
            result = try TrackingRemoteEntry(progress: progress, status: "CURRENT", exists: true)
        case .mangabaka:
            let payload = try JSONEncoder().encode(MangaBakaProgressUpdate(progress: progress, status: "reading"))
            _ = try await jsonRequest(url: "https://api.mangabaka.dev/v1/library/series/\(id)", method: "PUT", body: payload, credential: credential)
            result = try TrackingRemoteEntry(progress: progress, status: "CURRENT", exists: true)
        }
        guard result.progress >= progress else { throw TrackingFailure.invalidResponse }
        return result
    }
    private func jsonRequest(url: String, method: String, body: Data? = nil, credential: TrackingCredential) async throws -> Data {
        guard let target = URL(string: url) else { throw TrackingFailure.invalidConfiguration }
        var headers = [
            "Authorization": "Bearer " + credential.accessToken,
            "Accept": "application/json"
        ]
        if body != nil { headers["Content-Type"] = "application/json" }
        return try await send(TrackingHTTPRequest(url: target, method: method, headers: headers, body: body))
    }
    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw TrackingFailure.invalidResponse }
    }
    public func exchange(code: String, transaction: TrackingOAuthTransaction, now: Date = Date()) async throws -> TrackingCredential {
        guard service == .myanimelist, transaction.service == service else { throw TrackingFailure.invalidConfiguration }
        return try await token(["grant_type": "authorization_code", "client_id": transaction.clientID,
                                "code": code, "redirect_uri": service.redirectURI, "code_verifier": transaction.verifier], now: now)
    }
    public func refresh(credential: TrackingCredential, clientID: String) async throws -> TrackingCredential {
        guard service == .myanimelist, let refresh = credential.refreshToken else { throw TrackingFailure.authentication }
        do {
            return try await token(["grant_type": "refresh_token", "client_id": clientID, "refresh_token": refresh], now: Date())
        } catch let TrackingFailure.http(status, _) where status == 400 || status == 401 {
            throw TrackingFailure.authentication
        }
    }
    private func token(_ form: [String: String], now: Date) async throws -> TrackingCredential {
        let data = try await send(TrackingHTTPRequest(url: URL(string: "https://myanimelist.net/v1/oauth2/token")!, method: "POST",
            headers: ["Content-Type": "application/x-www-form-urlencoded"], body: Self.formData(form)))
        let result: TokenResponse
        do { result = try JSONDecoder().decode(TokenResponse.self, from: data) } catch { throw TrackingFailure.invalidResponse }
        guard result.token_type.lowercased() == "bearer", result.expires_in.isFinite, result.expires_in > 0,
              result.expires_in <= 366 * 86400 else { throw TrackingFailure.invalidResponse }
        return try TrackingCredential(accessToken: result.access_token, refreshToken: result.refresh_token,
                                      expiresAt: now.addingTimeInterval(result.expires_in))
    }
    public static func formData(_ values: [String: String]) -> Data {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data(values.keys.sorted().map { key in
            key.addingPercentEncoding(withAllowedCharacters: allowed)! + "=" + values[key]!.addingPercentEncoding(withAllowedCharacters: allowed)!
        }.joined(separator: "&").utf8)
    }
}

private struct GraphQLResponse<T: Decodable>: Decodable { let data: T?; let errors: [GraphQLError]? }
private struct GraphQLError: Decodable { let status: Int? }
private struct WireViewer: Decodable { let id: Int; let name: String }
private struct ViewerData: Decodable { let Viewer: WireViewer? }
private struct SearchData: Decodable { struct PageData: Decodable { let media: [AniMedia] }; let Page: PageData }
private struct MediaData: Decodable { let Media: AniMedia }
private struct SaveData: Decodable { let SaveMediaListEntry: AniEntry }
private struct AniEntry: Decodable {
    let progress: Int; let status: String?
    func model() throws -> TrackingRemoteEntry { try TrackingRemoteEntry(progress: progress, status: status, exists: true) }
}
private struct AniMedia: Decodable {
    struct Title: Decodable { let romaji: String?; let english: String?; let native: String? }
    let id: Int; let title: Title; let format: String?; let chapters: Int?; let mediaListEntry: AniEntry?
    func model() throws -> TrackingMedia {
        let titles = [title.english, title.romaji, title.native].compactMap { $0 }.filter { !$0.isEmpty }
        return try TrackingMedia(id: String(id), title: titles.first ?? "", format: format, totalChapters: chapters,
                                 website: "https://anilist.co/manga/" + String(id), entry: mediaListEntry?.model() ?? TrackingRemoteEntry())
    }
}
private struct MALSearch: Decodable { struct Node: Decodable { let node: MALMedia }; let data: [Node] }
private struct MALMedia: Decodable {
    let id: Int; let title: String; let media_type: String?; let num_chapters: Int?; let my_list_status: MALListEntry?
    func model() throws -> TrackingMedia {
        try TrackingMedia(id: String(id), title: title, format: media_type, totalChapters: num_chapters,
                          website: "https://myanimelist.net/manga/" + String(id), entry: my_list_status?.model() ?? TrackingRemoteEntry())
    }
}
private struct MALListEntry: Decodable {
    let num_chapters_read: Int; let status: String?
    func model() throws -> TrackingRemoteEntry { try TrackingRemoteEntry(progress: num_chapters_read, status: status, exists: true) }
}
private struct TokenResponse: Decodable { let access_token: String; let refresh_token: String?; let expires_in: Double; let token_type: String }

private struct BangumiViewer: Decodable { let id: Int; let username: String; let nickname: String? }
private struct BangumiSearchRequest: Encodable {
    struct Filter: Encodable { let type: [Int] }
    let keyword: String
    let filter: Filter
}
private struct BangumiSearchResponse: Decodable { let data: [BangumiSubject] }
private struct BangumiSubject: Decodable {
    let id: Int; let name: String; let name_cn: String?; let eps: Int?; let volumes: Int?
    func model(entry: TrackingRemoteEntry? = nil) throws -> TrackingMedia {
        let title = name_cn?.isEmpty == false ? name_cn! : name
        return try TrackingMedia(
            id: String(id),
            title: title,
            format: "MANGA",
            totalChapters: eps ?? volumes,
            website: "https://bgm.tv/subject/\(id)",
            entry: entry ?? TrackingRemoteEntry()
        )
    }
}
private struct BangumiCollection: Decodable {
    let ep_status: Int?
    func model() throws -> TrackingRemoteEntry {
        try TrackingRemoteEntry(progress: max(0, ep_status ?? 0), status: "CURRENT", exists: true)
    }
}

private struct MUProfile: Decodable { let user_id: Int; let username: String }
private struct MUSearchResponse: Decodable {
    struct Result: Decodable { let record: MUSeries }
    let results: [Result]
}
private struct MUSeries: Decodable {
    let series_id: Int; let title: String; let url: String?
    func model(entry: TrackingRemoteEntry? = nil) throws -> TrackingMedia {
        try TrackingMedia(
            id: String(series_id),
            title: title,
            format: "MANGA",
            totalChapters: nil,
            website: url ?? "https://www.mangaupdates.com/series.html?id=\(series_id)",
            entry: entry ?? TrackingRemoteEntry()
        )
    }
}
private struct MUListItem: Decodable {
    struct Status: Decodable { let chapter: Int? }
    let status: Status?
    func model() throws -> TrackingRemoteEntry {
        try TrackingRemoteEntry(progress: max(0, status?.chapter ?? 0), status: "CURRENT", exists: true)
    }
}
private struct MUUpdateRequest: Encodable {
    struct SeriesRef: Encodable { let id: Int }
    struct Status: Encodable { let chapter: Int }
    let series: SeriesRef
    let list_id: Int
    let status: Status
}

private struct MangaBakaUser: Decodable { let id: String; let username: String }
private struct MangaBakaSearchResponse: Decodable { let data: [MangaBakaSeries] }
private struct MangaBakaSeries: Decodable {
    let id: Int; let title: String; let total_chapters: Int?
    func model(entry: TrackingRemoteEntry? = nil) throws -> TrackingMedia {
        try TrackingMedia(
            id: String(id),
            title: title,
            format: "MANGA",
            totalChapters: total_chapters,
            website: "https://mangabaka.dev/series/\(id)",
            entry: entry ?? TrackingRemoteEntry()
        )
    }
}
private struct MangaBakaLibraryEntry: Decodable {
    let progress: Int?; let status: String?
    func model() throws -> TrackingRemoteEntry {
        try TrackingRemoteEntry(progress: max(0, progress ?? 0), status: status, exists: true)
    }
}
private struct MangaBakaProgressUpdate: Encodable { let progress: Int; let status: String }
