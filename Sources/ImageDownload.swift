import AppKit

enum ImageAccessError: Error {
    case http(Int, host: String?)
    case connection(URLError.Code, host: String?)
    case invalidImage
    case noMatchingSource
    case tooLarge

    var summary: String {
        switch self {
        case .http(let status, let host):
            return [host, "HTTP \(status)"].compactMap { $0 }.joined(separator: " · ")
        case .connection(let code, let host):
            let reason: String
            switch code {
            case .timedOut: reason = "connection timed out"
            case .cannotFindHost, .dnsLookupFailed: reason = "couldn’t find host"
            case .appTransportSecurityRequiresSecureConnection: reason = "HTTPS required"
            case .secureConnectionFailed, .serverCertificateUntrusted: reason = "secure connection failed"
            default: reason = "connection failed"
            }
            return [host, reason].compactMap { $0 }.joined(separator: " · ")
        case .invalidImage: return "response wasn’t an image"
        case .noMatchingSource: return "matching image not found at source"
        case .tooLarge: return "image exceeds 32 MB"
        }
    }
}

typealias ImageDownloadResult = Result<NSImage, ImageAccessError>

enum ImageFile {
    static let maxBytes = 32 * 1_024 * 1_024

    static func decode(_ data: Data) -> ImageDownloadResult {
        guard data.count <= maxBytes else { return .failure(.tooLarge) }
        guard let image = NSImage(data: data), image.isValid else { return .failure(.invalidImage) }
        return .success(image)
    }

    static func secureURL(for url: URL) -> URL? {
        guard url.scheme == "http", var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        parts.scheme = "https"
        if parts.port == 80 { parts.port = nil }
        return parts.url
    }

    static func connectionError(_ error: Error, for url: URL) -> ImageAccessError {
        let failure = error as? URLError
        return .connection(failure?.code ?? .unknown, host: failure?.failingURL?.host ?? url.host)
    }
}
