import AppKit
import ImageIO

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

// URLSession delivers this task's callbacks serially. Keep one request and
// decode at most two low-cost previews as progressive JPEG scans arrive.
private final class ImageTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let preview: @Sendable (NSImage) -> Void
    private var continuation: CheckedContinuation<Data, Error>?
    private var bytes = Data()
    private var nextSize = 8 * 1024
    private var previews = 0
    private var problem: ImageAccessError?

    init(preview: @escaping @Sendable (NSImage) -> Void) { self.preview = preview }

    func run(_ request: URLRequest, session: URLSession) async throws -> Data {
        let task = session.dataTask(with: request)
        task.delegate = self
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            if !(200..<300).contains(http.statusCode) {
                problem = .http(http.statusCode, host: http.url?.host)
            } else if http.expectedContentLength > ImageFile.maxBytes {
                problem = .tooLarge
            }
        } else { problem = .invalidImage }
        completionHandler(problem == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard bytes.count + data.count <= ImageFile.maxBytes else {
            problem = .tooLarge
            dataTask.cancel()
            return
        }
        bytes.append(data)
        guard previews < 2, bytes.count >= nextSize, bytes.count <= 2_000_000,
              bytes.starts(with: [0xff, 0xd8]), !bytes.suffix(2).elementsEqual([0xff, 0xd9]) else { return }
        let expected = dataTask.countOfBytesExpectedToReceive
        if expected > 0 && Int64(bytes.count) * 5 >= expected * 4 { return }
        nextSize = bytes.count * 2
        // A second scan means the first pass has covered the full image.
        let scan = Data([0xff, 0xda])
        guard let first = bytes.range(of: scan),
              bytes[..<first.lowerBound].range(of: Data([0xff, 0xc2])) != nil,
              let next = bytes.range(of: scan, options: .backwards, in: first.upperBound..<bytes.endIndex)
        else { return }
        var pass = bytes.prefix(upTo: next.lowerBound)
        pass.append(contentsOf: [0xff, 0xd9])
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: previews == 0 ? 480 : 768
        ]
        guard let source = CGImageSourceCreateWithData(pass as CFData, nil),
              let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return }
        previews += 1
        let image = NSImage(size: NSSize(width: bitmap.width, height: bitmap.height))
        image.addRepresentation(NSBitmapImageRep(cgImage: bitmap))
        preview(image)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = problem ?? error { continuation?.resume(throwing: error) }
        else { continuation?.resume(returning: bytes) }
        continuation = nil
    }
}

extension ImageFile {
    static func receive(_ request: URLRequest, session: URLSession,
                        preview: @escaping @Sendable (NSImage) -> Void) async throws -> Data {
        try await ImageTransfer(preview: preview).run(request, session: session)
    }
}
