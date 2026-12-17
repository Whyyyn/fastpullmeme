import AppKit
import ImageIO
import UniformTypeIdentifiers

// Inject a transport so the test needs neither a key nor access to GIPHY.
private final class Fixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let status: Int
        let body: Data
        if url.host == "api.giphy.com" {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            let text = query.first { $0.name == "q" }!.value!
            status = text == "limited" ? 429 : text == "bad key" ? 403 : 200
            let hits = (1...6).map { index in
                """
                {"id":"test\(index)","title":"Result \(index)","username":"author\(index)",
                 "images":{"fixed_width":{"url":"https://media1.giphy.com/small\(index).gif"},
                           "original":{"url":"https://media1.giphy.com/large\(index).gif?a=1&b=2"}}}
                """
            }
            body = Data((text == "empty" ? #"{"data":[]}"# : "{\"data\":[\(hits.joined(separator: ","))]}").utf8)
        } else {
            precondition(url.host == "media1.giphy.com")
            status = 200
            body = Self.gif(width: url.path.hasPrefix("/large") ? 360 : 120)
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status,
            httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    static func gif(width: Int) -> Data {
        let bytes = NSMutableData()
        let dest = CGImageDestinationCreateWithData(bytes, UTType.gif.identifier as CFString, 2, nil)!
        let context = CGContext(data: nil, width: width, height: width / 2, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for red in [0.2, 0.8] {
            context.setFillColor(red: red, green: 0.38, blue: 0.9, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: width / 2))
            CGImageDestinationAddImage(dest, context.makeImage()!,
                [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]] as CFDictionary)
        }
        precondition(CGImageDestinationFinalize(dest))
        return bytes as Data
    }
}

@main struct GiphyTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        let api = GiphyClient(session: URLSession(configuration: config))
        let url = try GiphyClient.searchURL(query: "C++ & #猫", key: "test")
        precondition(url.absoluteString.contains("C%2B%2B%20%26%20%23"))
        precondition(GiphyClient.webURL("cat /dog?").absoluteString == "https://giphy.com/search/cat-%2Fdog%3F")
        let page = URL(string: "https://giphy.com/gifs/hello-test123?foo=bar")!
        precondition(GiphyClient.playerURL(for: page)?.absoluteString == "https://giphy.com/embed/test123")
        precondition(GiphyClient.playerURL(for: URL(string: "https://example.org/gifs/test123")!) == nil)

        let model = SearchModel(giphy: api, readGiphyKey: { nil })
        model.query = "cat meme"
        model.switchTo(.giphy)
        model.submit()
        precondition(model.state == .web(GiphyClient.webURL("cat")))
        precondition(model.query == "cat")
        model.updateGiphyKey("test")
        var opened: String?
        model.onOpen = { meme, enlarged in
            precondition(enlarged)
            opened = meme.id
        }
        model.submit()
        model.submit()
        for _ in 0..<150 {
            if model.gifs["giphy-test1"]?.current?.image.pixelSize.width == 360 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(opened == "giphy-test1")
        precondition(model.results.map(\.title) == (1...6).map { "Result \($0)" })
        let gif = model.gifs[opened!]!
        let frame = gif.current!
        precondition(frame.image.pixelSize.width == 360 && gif.hit.credit == "@author1")
        let item = MemeExport.gif(frame, url: gif.hit.meme.original!)
        precondition(item.data(forType: .fileURL) == nil)
        precondition(item.string(forType: .URL)?.hasSuffix("?a=1&b=2") == true)
        let bytes = item.data(forType: NSPasteboard.PasteboardType(UTType.gif.identifier))!
        precondition(CGImageSourceGetCount(CGImageSourceCreateWithData(bytes as CFData, nil)!) == 2)
        precondition(model.pictures.cached(gif.hit.meme.thumbnail) == nil)

        model.dismiss()
        precondition(model.gifs.isEmpty && model.provider == .google && model.query == " meme")
        model.switchTo(.giphy)
        model.updateGiphyKey("test")
        model.query = "cancelled"
        model.submit()
        model.dismiss()
        try await Task.sleep(for: .milliseconds(100))
        precondition(model.state == .idle && model.results.isEmpty)
        for (query, expected) in [("limited", GiphyClient.Failure.limit), ("bad key", .key), ("empty", .noResults)] {
            do {
                _ = try await api.search(query: query, key: "test")
                preconditionFailure("Expected failure for \(query)")
            } catch let error as GiphyClient.Failure { precondition(error == expected) }
        }
        print("GIPHY tests passed")
    }
}
