import AppKit
import Security

enum GiphyKey {
    private static var attributes: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.fastpullmeme.app.giphy",
         kSecAttrAccount as String: "GIPHY API key"]
    }

    static func read() -> String? {
        if let value = ProcessInfo.processInfo.environment["GIPHY_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty { return value }
        var query = attributes
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ key: String?) -> Bool {
        let query = attributes as CFDictionary
        guard let key else {
            let result = SecItemDelete(query)
            return result == errSecSuccess || result == errSecItemNotFound
        }
        let value = [kSecValueData as String: Data(key.utf8)]
        let result = SecItemUpdate(query, value as CFDictionary)
        if result == errSecItemNotFound {
            let entry = attributes.merging(value) { _, new in new }
            return SecItemAdd(entry as CFDictionary, nil) == errSecSuccess
        }
        return result == errSecSuccess
    }
}

struct GiphyHit: Decodable {
    struct Rendition: Decodable { let url: URL }
    struct Images: Decodable {
        let fixed_width: Rendition?
        let fixed_height: Rendition?
        let original: Rendition
    }
    let id: String
    let title: String?
    let username: String?
    let source: String?
    let source_tld: String?
    let images: Images

    var credit: String {
        if let username, !username.isEmpty { return "@" + username }
        if let source_tld, !source_tld.isEmpty { return source_tld }
        return source.flatMap { URL(string: $0)?.host } ?? "GIPHY"
    }

    var meme: Meme {
        let small = images.fixed_width ?? images.fixed_height ?? images.original
        return Meme(id: "giphy-" + id, title: title ?? "GIF", thumbnail: small.url,
                    original: images.original.url, sourcePage: nil)
    }
}

struct GiphyClient {
    enum Failure: String, Error {
        case key = "GIPHY rejected the key. Update it or use web search."
        case limit = "GIPHY search limit reached. Try again later or use web search."
        case unavailable = "GIPHY couldn’t load. Press Return to retry."
        case noResults = "No GIFs found. Try different words."
        case length = "GIPHY accepts up to 50 characters."
    }
    struct Response: Decodable { let data: [GiphyHit] }
    let session: URLSession

    init(session: URLSession? = nil) {
        if let session { self.session = session; return }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 12
        self.session = URLSession(configuration: config)
    }

    static func webURL(_ query: String) -> URL {
        let slug = query.split(whereSeparator: \.isWhitespace).joined(separator: "-")
        var parts = URLComponents(string: "https://giphy.com/")!
        if !slug.isEmpty, slug != ".", slug != ".." {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_~."))
            parts.percentEncodedPath = "/search/" + (slug.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }
        return parts.url!
    }

    // A user-selected GIF detail link ends in its public ID. Keep the site's
    // embed player in charge of playback and attribution in web mode.
    static func playerURL(for url: URL) -> URL? {
        let parts = url.pathComponents
        guard url.scheme == "https", ["giphy.com", "www.giphy.com"].contains(url.host),
              parts.count == 3, parts[1] == "gifs",
              let id = parts[2].split(separator: "-").last, (5...80).contains(id.count),
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return URL(string: "https://giphy.com/embed/\(id)")
    }

    static func searchURL(query: String, key: String) throws -> URL {
        guard query.count <= 50 else { throw Failure.length }
        var parts = URLComponents(string: "https://api.giphy.com/v1/gifs/search")!
        parts.queryItems = [URLQueryItem(name: "api_key", value: key),
                            URLQueryItem(name: "q", value: query),
                            URLQueryItem(name: "limit", value: "6")]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw Failure.unavailable }
        return url
    }

    func search(query: String, key: String) async throws -> [GiphyHit] {
        let url = try Self.searchURL(query: query, key: key)
        let (data, response) = try await session.data(from: url)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 401, 403: throw Failure.key
        case 429: throw Failure.limit
        default: throw Failure.unavailable
        }
        let hits = try JSONDecoder().decode(Response.self, from: data).data
        guard !hits.isEmpty else { throw Failure.noResults }
        return hits
    }

    func gif(at url: URL) async throws -> Data {
        guard url.scheme == "https", let host = url.host, host.hasSuffix(".giphy.com"),
              url.user == nil, url.password == nil else { throw Failure.unavailable }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              data.count <= ImageFile.maxBytes,
              data.starts(with: "GIF89a".utf8) || data.starts(with: "GIF87a".utf8)
        else { throw Failure.unavailable }
        return data
    }
}

// Only the visible search owns GIF bytes. There is no query, URL or disk cache.
@MainActor
final class GiphyPlayback: ObservableObject {
    struct Frame {
        let data: Data
        let image: NSImage
    }
    let hit: GiphyHit
    private let client: GiphyClient
    @Published private(set) var current: Frame?
    @Published private(set) var failed = false
    @Published var enlarged = false
    private var small: Task<Void, Never>?
    private var large: Task<Void, Never>?
    private var hasOriginal = false

    init(_ hit: GiphyHit, client: GiphyClient) {
        self.hit = hit
        self.client = client
        small = load(hit.meme.thumbnail, original: false)
    }

    func upgrade() {
        guard let url = hit.meme.original, url != hit.meme.thumbnail, large == nil else { return }
        large = load(url, original: true)
    }

    func cancel() {
        small?.cancel()
        large?.cancel()
    }

    private func load(_ url: URL, original: Bool) -> Task<Void, Never> {
        Task { [weak self, client] in
            let data = try? await client.gif(at: url)
            guard let self, !Task.isCancelled, !self.hasOriginal else { return }
            guard let data, let image = NSImage(data: data), image.isValid else {
                if !original { self.failed = self.current == nil }
                return
            }
            self.hasOriginal = original
            self.current = Frame(data: data, image: image)
            self.failed = false
            if original { self.small?.cancel() }
        }
    }
}
