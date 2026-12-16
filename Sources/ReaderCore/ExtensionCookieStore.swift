import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Partitioned per-host cookie storage for native source requests and WebView handoffs.
/// Keeps each host's cookies isolated instead of sharing URLSession's global cookie jar.
public final class ExtensionCookieStore: @unchecked Sendable {
    public static let shared = ExtensionCookieStore()

    private let lock = NSLock()
    private var partitions: [String: [HTTPCookie]] = [:]
    private var userAgents: [String: String] = [:]
    private let maximumCookiesPerPartition = 250

    public init() {}

    public func setUserAgent(_ userAgent: String?, forHost host: String) {
        let key = Self.partitionKey(forDomain: host)
        guard !key.isEmpty else { return }
        let trimmed = userAgent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        lock.lock()
        defer { lock.unlock() }
        if trimmed.isEmpty {
            userAgents.removeValue(forKey: key)
            return
        }
        guard trimmed.count <= 512,
              trimmed.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value <= 126 }) else {
            return
        }
        userAgents[key] = trimmed
    }

    public func userAgent(for url: URL) -> String? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let exact = userAgents[host] { return exact }
        var bestKey = ""
        var bestUA: String?
        for (key, ua) in userAgents where host.hasSuffix("." + key) {
            if key.count > bestKey.count {
                bestKey = key
                bestUA = ua
            }
        }
        return bestUA
    }

    public func applyCookies(to request: inout URLRequest) {
        guard let url = request.url else { return }
        if let ua = userAgent(for: url) {
            request.setValue(ua, forHTTPHeaderField: "User-Agent")
        }
        let matched = cookies(for: url)
        guard !matched.isEmpty else { return }
        let fields = HTTPCookie.requestHeaderFields(with: matched)
        guard let header = fields["Cookie"], !header.isEmpty else { return }
        if let existing = request.value(forHTTPHeaderField: "Cookie"), !existing.isEmpty {
            request.setValue(existing + "; " + header, forHTTPHeaderField: "Cookie")
        } else {
            request.setValue(header, forHTTPHeaderField: "Cookie")
        }
    }

    public func captureCookies(from response: HTTPURLResponse, for url: URL) {
        var stringHeaders: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            stringHeaders[String(describing: key)] = String(describing: value)
        }
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: stringHeaders, for: url)
        guard !parsed.isEmpty else { return }
        importCookies(parsed)
    }

    public func importCookies(_ incoming: [HTTPCookie]) {
        guard !incoming.isEmpty else { return }
        let now = Date()
        lock.lock()
        defer { lock.unlock() }
        for cookie in incoming {
            let key = Self.partitionKey(forDomain: cookie.domain)
            guard !key.isEmpty else { continue }
            var list = partitions[key] ?? []
            list.removeAll { existing in
                (existing.name == cookie.name &&
                 existing.domain.lowercased() == cookie.domain.lowercased() &&
                 existing.path == cookie.path) ||
                (existing.expiresDate.map { $0 <= now } ?? false)
            }
            if cookie.expiresDate.map({ $0 > now }) ?? true {
                list.append(cookie)
            }
            if list.count > maximumCookiesPerPartition {
                list = Array(list.suffix(maximumCookiesPerPartition))
            }
            if list.isEmpty { partitions.removeValue(forKey: key) }
            else { partitions[key] = list }
        }
    }

    public func cookies(for url: URL) -> [HTTPCookie] {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return [] }
        let path = url.path.isEmpty ? "/" : url.path
        let isHTTPS = url.scheme?.lowercased() == "https"
        let now = Date()

        lock.lock()
        defer { lock.unlock() }
        var matched: [HTTPCookie] = []
        for (partitionKey, items) in partitions {
            guard host == partitionKey || host.hasSuffix("." + partitionKey) else { continue }
            let live = items.filter { $0.expiresDate.map { $0 > now } ?? true }
            partitions[partitionKey] = live
            for cookie in live {
                if cookie.isSecure && !isHTTPS { continue }
                guard Self.domainMatches(host: host, cookieDomain: cookie.domain.lowercased()),
                      Self.pathMatches(requestPath: path, cookiePath: cookie.path) else { continue }
                matched.append(cookie)
            }
        }
        return matched
    }

    public func clearCookies(forHost host: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard let host = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !host.isEmpty else {
            partitions.removeAll()
            userAgents.removeAll()
            return
        }
        let targetKey = Self.partitionKey(forDomain: host)
        for key in Array(partitions.keys) {
            if key == targetKey || host == key || host.hasSuffix("." + key) || key.hasSuffix("." + host) {
                partitions.removeValue(forKey: key)
            }
        }
        for key in Array(userAgents.keys) {
            if key == targetKey || host == key || host.hasSuffix("." + key) || key.hasSuffix("." + host) {
                userAgents.removeValue(forKey: key)
            }
        }
    }

    private static func partitionKey(forDomain domain: String) -> String {
        let cleaned = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cleaned.hasPrefix(".") ? String(cleaned.dropFirst()) : cleaned
    }

    private static func domainMatches(host: String, cookieDomain: String) -> Bool {
        if cookieDomain.hasPrefix(".") {
            let suffix = String(cookieDomain.dropFirst())
            return host == suffix || host.hasSuffix("." + suffix)
        }
        return host == cookieDomain
    }

    private static func pathMatches(requestPath: String, cookiePath: String) -> Bool {
        if cookiePath.isEmpty || cookiePath == "/" { return true }
        if requestPath == cookiePath { return true }
        if cookiePath.hasSuffix("/") { return requestPath.hasPrefix(cookiePath) }
        return requestPath.hasPrefix(cookiePath + "/")
    }
}
