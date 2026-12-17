import AppKit
import CoreGraphics

struct SourceImages {
    // A post's social preview can be a square crop that loses the caption.
    // Use the public media redirect so the CDN supplies a current, signed URL.
    static func instagramMedia(for page: URL) -> [URL] {
        guard let host = page.host?.lowercased(),
              ["instagram.com", "www.instagram.com", "m.instagram.com"].contains(host),
              ["https", "http"].contains(page.scheme), page.user == nil, page.password == nil,
              page.port == nil else { return [] }
        let path = page.path.split(separator: "/")
        guard (2...3).contains(path.count), ["p", "reel", "tv"].contains(path[path.count - 2]),
              let code = path.last, code.wholeMatch(of: #/[A-Za-z0-9_-]{5,32}/#) != nil else { return [] }
        return ["l", "m"].compactMap { URL(string: "https://www.instagram.com/p/\(code)/media/?size=\($0)") }
    }

    static func instagramEmbed(for page: URL) -> URL? {
        guard !instagramMedia(for: page).isEmpty else { return nil }
        return URL(string: "https://www.instagram.com/p/\(page.lastPathComponent)/embed/captioned/")
    }

    // The embedded post has its own CDN renditions. The ordinary social
    // preview can be cropped, and /media/ can fail independently of these.
    private static func instagramPhotos(in tag: String, relativeTo base: URL) -> [URL] {
        let attrs = readAttributes(tag)
        guard attrs["class"]?.split(whereSeparator: \.isWhitespace).contains("EmbeddedMediaImage") == true,
              let main = imageURL(attrs["src"], relativeTo: base),
              main.scheme == "https", let host = main.host,
              host.hasSuffix(".cdninstagram.com") || host.hasSuffix(".fbcdn.net") else { return [] }
        var sizes: [(URL, Int)] = []
        for entry in attrs["srcset"]?.split(separator: ",") ?? [] {
            let parts = entry.split(whereSeparator: \.isWhitespace)
            guard parts.count == 2, parts[1].hasSuffix("w"), let width = Int(parts[1].dropLast()),
                  let url = imageURL(String(parts[0]), relativeTo: base),
                  url != main, url.scheme == "https", url.host == host, url.path == main.path,
                  url.query?.hasPrefix("stp=c") != true else { continue }
            sizes.append((url, width))
        }
        return [main] + sizes.sorted { $0.1 > $1.1 }.prefix(2).map(\.0)
    }

    private static let imageTags = try! NSRegularExpression(
        pattern: #"<(?:meta|link|img|video|source|a)\b(?:[^"'<>]|"[^"]*"|'[^']*')*>"#,
        options: [.caseInsensitive]
    )
    private static let redditPostTags = try! NSRegularExpression(
        pattern: #"<(?:shreddit-screenview-data|shreddit-post)\b(?:[^"'<>]|"[^"]*"|'[^']*')*>"#,
        options: [.caseInsensitive]
    )
    private static let attributes = try! NSRegularExpression(
        pattern: #"([a-zA-Z_:][\w:.-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#
    )

    private static let imageExtensions: Set<String> = ["avif", "gif", "heic", "jpeg", "jpg", "png", "webp"]

    static func candidates(at page: URL, session: URLSession,
                           earlyImages: (@MainActor ([URL]) -> Void)? = nil) async -> Result<[URL], ImageAccessError> {
        guard let scheme = page.scheme, ["http", "https"].contains(scheme),
              page.user == nil, page.password == nil else { return .failure(.invalidImage) }
        // The normal post can be a script-only shell. The public embed carries
        // the post's media URL even when no Open Graph tags are present.
        if let embed = redditEmbed(for: page) {
            let result = await readPage(embed, session: session, earlyImages: earlyImages)
            if case .success(let urls) = result, !urls.isEmpty { return result }
            guard !Task.isCancelled else { return result }
            let fallback = await readPage(page, session: session, earlyImages: earlyImages)
            if case .success(let urls) = fallback, urls.isEmpty { return result }
            return fallback
        }
        return await readPage(page, session: session, earlyImages: earlyImages)
    }

    private static func readPage(_ page: URL, session: URLSession,
                                 earlyImages: (@MainActor ([URL]) -> Void)?) async -> Result<[URL], ImageAccessError> {
        if imageExtensions.contains(page.pathExtension.lowercased()) { return .success([page]) }
        do {
            let (bytes, response) = try await session.bytes(from: page)
            guard let http = response as? HTTPURLResponse else { return .failure(.invalidImage) }
            let finalPage = http.url ?? page
            let isEmbed = page.host == "www.instagram.com" && page.path.hasSuffix("/embed/captioned")
            if !isEmbed && instagramMedia(for: page).isEmpty {
                let media = instagramMedia(for: finalPage)
                if let embed = instagramEmbed(for: finalPage) {
                    await earlyImages?(media)
                    if case .success(let urls) = await readPage(embed, session: session, earlyImages: nil) {
                        return .success(urls + media)
                    }
                    return .success(media)
                }
            }
            // Google sometimes returns an opaque /url link. Once it resolves
            // we can recognize the Reddit post even on a non-HTML response.
            if redditEmbed(for: page) == nil, page.host != "embed.reddit.com",
               let embed = redditEmbed(for: finalPage) {
                let result = await readPage(embed, session: session, earlyImages: earlyImages)
                if case .success(let urls) = result, !urls.isEmpty { return result }
            }
            guard 200..<300 ~= http.statusCode else {
                return .failure(.http(http.statusCode, host: http.url?.host))
            }
            if http.mimeType?.hasPrefix("image/") == true { return .success([http.url ?? page]) }
            guard http.mimeType == "text/html" || http.mimeType == "application/xhtml+xml" else {
                return .success([])
            }
            var data: [UInt8] = []
            data.reserveCapacity(min(1_500_000, max(32_768, Int(http.expectedContentLength))))
            var tagStart = 0
            var scanning = earlyImages != nil && !isEmbed
            var scanPost = earlyImages != nil && finalPage.host == "embed.reddit.com"
            for try await byte in bytes {
                data.append(byte)
                if scanning || scanPost || isEmbed {
                    if byte == 60 { tagStart = data.count - 1 } // <
                    if byte == 62 { // >
                        let tag = data[tagStart...]
                        let prefix = String(decoding: tag.prefix(7), as: UTF8.self).lowercased()
                        if isEmbed && prefix.hasPrefix("<img") {
                            let urls = instagramPhotos(in: String(decoding: tag, as: UTF8.self), relativeTo: finalPage)
                            if !urls.isEmpty { return .success(urls) }
                        }
                        if prefix == "</head>" || prefix.hasPrefix("<body") { scanning = false }
                        if scanPost && prefix == "<shredd" {
                            let urls = redditOriginals(in: String(decoding: tag, as: UTF8.self), relativeTo: finalPage)
                            if !urls.isEmpty {
                                await earlyImages?(urls)
                                scanPost = false
                            }
                        }
                        if scanning && (prefix.hasPrefix("<meta") || prefix.hasPrefix("<link")) {
                            let urls = candidates(in: String(decoding: tag, as: UTF8.self), relativeTo: finalPage)
                            if !urls.isEmpty {
                                await earlyImages?(urls)
                                scanning = false
                            }
                        }
                    }
                }
                if data.count.isMultiple(of: 8192) { try Task.checkCancellation() }
                if data.count >= 1_500_000 { break }
            }
            if isEmbed { return .success([]) }
            let images = candidates(in: String(decoding: data, as: UTF8.self), relativeTo: finalPage)
            return .success(images)
        } catch {
            if (error as? URLError)?.code == .appTransportSecurityRequiresSecureConnection,
               let secureURL = ImageFile.secureURL(for: page) {
                return await readPage(secureURL, session: session, earlyImages: earlyImages)
            }
            return .failure(ImageFile.connectionError(error, for: page))
        }
    }

    private static func redditEmbed(for page: URL) -> URL? {
        guard let host = page.host, ["reddit.com", "www.reddit.com", "old.reddit.com"].contains(host),
              page.user == nil, page.password == nil,
              page.path.hasPrefix("/r/"), page.path.contains("/comments/"),
              var parts = URLComponents(url: page, resolvingAgainstBaseURL: false)
        else { return nil }
        parts.scheme = "https"
        parts.host = "embed.reddit.com"
        parts.port = nil
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    private static func redditOriginals(in html: String, relativeTo base: URL) -> [URL] {
        let path = base.pathComponents
        guard let index = path.firstIndex(of: "comments"), path.indices.contains(index + 1) else { return [] }
        let postID = "t3_" + path[index + 1]
        let text = html as NSString
        var originals: [URL] = []
        for match in redditPostTags.matches(in: html, range: NSRange(location: 0, length: text.length)).prefix(12) {
            let attrs = readAttributes(text.substring(with: match.range))
            let raw: String?
            if let data = attrs["data"] {
                let json = data.replacingOccurrences(of: "&quot;", with: "\"")
                guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                      let post = object["post"] as? [String: Any], post["id"] as? String == postID else { continue }
                raw = post["url"] as? String
            } else {
                guard attrs["id"] == postID else { continue }
                raw = attrs["content-href"]
            }
            if let url = imageURL(raw, relativeTo: base), url.host == "i.redd.it", url.scheme == "https",
               imageExtensions.contains(url.pathExtension.lowercased()) {
                originals.append(url)
            }
        }
        return originals
    }

    static func candidates(in html: String, relativeTo base: URL) -> [URL] {
        var advertised: [URL] = []
        var linked: [URL] = []
        var responsive: [(url: URL, width: Int)] = []
        var images: [URL] = []
        let nsHTML = html as NSString
        let range = NSRange(location: 0, length: nsHTML.length)
        for match in imageTags.matches(in: html, range: range).prefix(500) {
            let tag = nsHTML.substring(with: match.range)
            let values = readAttributes(tag)
            let start = tag.prefix(8).lowercased()
            if start.hasPrefix("<meta") {
                let kind = (values["property"] ?? values["name"])?.lowercased()
                if ["og:image", "og:image:url", "og:image:secure_url", "twitter:image", "twitter:image:src"].contains(kind),
                   let url = imageURL(values["content"], relativeTo: base) { advertised.append(url) }
            } else if start.hasPrefix("<link") {
                if values["rel"]?.lowercased() == "image_src",
                   let url = imageURL(values["href"], relativeTo: base) { advertised.append(url) }
            } else if start.hasPrefix("<a") {
                if let url = imageURL(values["href"], relativeTo: base),
                   imageExtensions.contains(url.pathExtension.lowercased()) { linked.append(url) }
            } else if start.hasPrefix("<video") {
                if let url = imageURL(values["poster"], relativeTo: base) { images.append(url) }
            } else {
                for name in ["srcset", "data-srcset"] {
                    for candidate in values[name]?.split(separator: ",") ?? [] {
                        let parts = candidate.split(whereSeparator: \.isWhitespace)
                        guard let token = parts.first, let url = imageURL(String(token), relativeTo: base) else { continue }
                        let width = parts.last.flatMap { $0.hasSuffix("w") ? Int($0.dropLast()) : nil } ?? 0
                        responsive.append((url, width))
                    }
                }
                if let width = Int(values["width"] ?? ""), width < 120 { continue }
                for name in ["data-original", "data-src", "src"] {
                    if let url = imageURL(values[name], relativeTo: base) { images.append(url) }
                }
            }
        }
        var seen: Set<URL> = []
        var ranked = advertised + responsive.sorted { $0.width > $1.width }.map(\.url) + linked + images
        if base.host == "embed.reddit.com" || redditEmbed(for: base) != nil {
            let originals = redditOriginals(in: html, relativeTo: base)
            // Don't waste image checks on community icons or tracking pixels.
            ranked = originals + ranked.filter { url in
                url.host != "styles.redditmedia.com" && url.host != "id.rlcdn.com"
            }
        }
        return Array(ranked.filter { seen.insert($0).inserted }.prefix(9))
    }

    private static func readAttributes(_ tag: String) -> [String: String] {
        let nsTag = tag as NSString
        var values: [String: String] = [:]
        for match in attributes.matches(in: tag, range: NSRange(location: 0, length: nsTag.length)) {
            let key = nsTag.substring(with: match.range(at: 1)).lowercased()
            if let range = (2...4).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }) {
                values[key] = nsTag.substring(with: range)
            }
        }
        return values
    }

    private static func imageURL(_ raw: String?, relativeTo base: URL) -> URL? {
        guard let raw else { return nil }
        let value = raw.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#38;", with: "&")
            .replacingOccurrences(of: "&#x26;", with: "&", options: .caseInsensitive)
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: base)?.absoluteURL,
              url != base, url.user == nil, url.password == nil,
              let scheme = url.scheme, ["https", "http"].contains(scheme), url.host != nil
        else { return nil }
        return url
    }
}

struct ImageSignature {
    private static let side = 48
    private let aspect: Double
    private let pixels: [UInt8]

    init?(_ image: NSImage) {
        guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        self.init(bitmap)
    }

    private init?(_ bitmap: CGImage) {
        aspect = Double(bitmap.width) / Double(bitmap.height)
        let side = Self.side
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let captured = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side * 4, space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            let bounds = CGRect(x: 0, y: 0, width: side, height: side)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(bounds)
            context.interpolationQuality = .high
            context.draw(bitmap, in: bounds)
            return true
        }
        guard captured else { return nil }
        self.pixels = pixels
    }

    enum Match {
        case sameFrame, expandedFrame
    }

    func match(in image: NSImage) -> Match? {
        guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = Double(bitmap.width)
        let height = Double(bitmap.height)
        let candidateAspect = width / height
        // A few pixels of thumbnail rounding are normal. A wider difference
        // must show that the candidate contains the entire reference frame.
        if abs(log(aspect / candidateAspect)) < 0.025,
           let signature = ImageSignature(bitmap), matches(signature) {
            return .sameFrame
        }

        let cropWidth = min(width, height * aspect)
        let cropHeight = min(height, width / aspect)
        let fraction = (cropWidth * cropHeight) / (width * height)
        guard (0.30..<0.98).contains(fraction) else { return nil }
        for position in [0.5, 0.25, 0.75, 0.0, 1.0] {
            let cropRect = CGRect(x: (width - cropWidth) * position,
                                  y: (height - cropHeight) * position,
                                  width: cropWidth, height: cropHeight).integral
            if let crop = bitmap.cropping(to: cropRect), let signature = ImageSignature(crop),
               matches(signature) {
                return .expandedFrame
            }
        }
        return nil
    }

    private func matches(_ other: ImageSignature) -> Bool {
        guard abs(log(aspect / other.aspect)) < 0.13 else { return false }
        let side = Self.side
        let blockSize = 8
        var total = 0
        var mismatchedBlocks = 0
        for top in stride(from: 0, to: side, by: blockSize) {
            for left in stride(from: 0, to: side, by: blockSize) {
                var error = 0
                for y in top..<(top + blockSize) {
                    for x in left..<(left + blockSize) {
                        let pixel = (y * side + x) * 4
                        for channel in 0..<3 {
                            error += abs(Int(pixels[pixel + channel]) - Int(other.pixels[pixel + channel]))
                        }
                    }
                }
                total += error
                if error > blockSize * blockSize * 3 * 45 { mismatchedBlocks += 1 }
            }
        }
        return total < side * side * 3 * 19 && mismatchedBlocks <= 3
    }
}
