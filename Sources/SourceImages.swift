import AppKit
import CoreGraphics

struct SourceImages {
    private static let imageTags = try! NSRegularExpression(
        pattern: #"<(?:meta|link|img|video|source|a)\b(?:[^"'<>]|"[^"]*"|'[^']*')*>"#,
        options: [.caseInsensitive]
    )
    private static let attributes = try! NSRegularExpression(
        pattern: #"([a-zA-Z_:][\w:.-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#
    )

    private static let imageExtensions: Set<String> = ["avif", "gif", "heic", "jpeg", "jpg", "png", "webp"]

    static func candidates(at page: URL, session: URLSession,
                           earlyImages: (@MainActor ([URL]) -> Void)? = nil) async -> Result<[URL], ImageAccessError> {
        if imageExtensions.contains(page.pathExtension.lowercased()) { return .success([page]) }
        guard let scheme = page.scheme, ["http", "https"].contains(scheme) else { return .failure(.invalidImage) }
        do {
            let (bytes, response) = try await session.bytes(from: page)
            guard let http = response as? HTTPURLResponse else { return .failure(.invalidImage) }
            guard 200..<300 ~= http.statusCode else {
                return .failure(.http(http.statusCode, host: http.url?.host))
            }
            if http.mimeType?.hasPrefix("image/") == true { return .success([http.url ?? page]) }
            guard http.mimeType == "text/html" || http.mimeType == "application/xhtml+xml" else {
                return .success([])
            }
            let finalPage = http.url ?? page
            var data: [UInt8] = []
            data.reserveCapacity(min(1_500_000, max(32_768, Int(http.expectedContentLength))))
            var tagStart = 0
            var scanning = earlyImages != nil
            for try await byte in bytes {
                data.append(byte)
                if scanning {
                    if byte == 60 { tagStart = data.count - 1 } // <
                    if byte == 62 { // >
                        let tag = data[tagStart...]
                        let prefix = String(decoding: tag.prefix(7), as: UTF8.self).lowercased()
                        if prefix == "</head>" || prefix.hasPrefix("<body") { scanning = false }
                        if prefix.hasPrefix("<meta") || prefix.hasPrefix("<link") {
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
            let images = candidates(in: String(decoding: data, as: UTF8.self), relativeTo: finalPage)
            if images.isEmpty, let embed = redditEmbed(for: finalPage) {
                return await candidates(at: embed, session: session, earlyImages: earlyImages)
            }
            return .success(images)
        } catch {
            if (error as? URLError)?.code == .appTransportSecurityRequiresSecureConnection,
               let secureURL = ImageFile.secureURL(for: page) {
                return await candidates(at: secureURL, session: session, earlyImages: earlyImages)
            }
            return .failure(ImageFile.connectionError(error, for: page))
        }
    }

    private static func redditEmbed(for page: URL) -> URL? {
        guard let host = page.host, ["reddit.com", "www.reddit.com"].contains(host),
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
        let ranked = advertised + responsive.sorted { $0.width > $1.width }.map(\.url) + linked + images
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
        if abs(log(aspect / candidateAspect)) < 0.13,
           let signature = ImageSignature(bitmap), matches(signature) {
            return .sameFrame
        }

        let cropWidth = min(width, height * aspect)
        let cropHeight = min(height, width / aspect)
        let fraction = (cropWidth * cropHeight) / (width * height)
        guard (0.35..<0.94).contains(fraction) else { return nil }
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
