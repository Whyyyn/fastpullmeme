import AppKit
import WebKit

// Synthetic version of a Google thumbnail whose Reddit post has no og:image.
private final class ImageFixture: URLProtocol {
    static let page = URL(string: "https://www.reddit.com/r/memes/comments/sample/example/")!
    static let embed = URL(string: "https://embed.reddit.com/r/memes/comments/sample/example/")!
    static let original = URL(string: "https://i.redd.it/original.jpg")!
    static let apple = URL(string: "https://www.instagram.com/p/Ctjr8xxLuzw/?utm_source=test")!
    static let large = URL(string: "https://www.instagram.com/p/Ctjr8xxLuzw/media/?size=l")!
    static let medium = URL(string: "https://www.instagram.com/p/Ctjr8xxLuzw/media/?size=m")!
    static let googlePreview = URL(string: "https://encrypted-tbn0.gstatic.com/images?q=tbn:example")!
    static let harry = URL(string: "https://www.instagram.com/p/DNX6QXNAWGc/")!
    static let harryEmbed = harry.appendingPathComponent("embed/captioned", isDirectory: true)
    static let harryPhoto = URL(string: "https://scontent-example.cdninstagram.com/post.jpg?width=700&token=example")!
    static let retryPage = URL(string: "https://www.instagram.com/p/retry123/")!
    static let retryPhoto = URL(string: "https://scontent-example.cdninstagram.com/retry.jpg")!
    static var retryRequests = 0
    static let html = """
    <html><head></head><body>
    <shreddit-screenview-data data="{&quot;post&quot;:{&quot;id&quot;:&quot;t3_sample&quot;,&quot;url&quot;:&quot;https://i.redd.it/original.jpg&quot;}}"></shreddit-screenview-data>
    <shreddit-post id="t3_unrelated" content-href="https://i.redd.it/unrelated.jpg"></shreddit-post>
    <img src="https://styles.redditmedia.com/icon.png">
    <img src="https://preview.redd.it/small.jpg" srcset="https://preview.redd.it/small.jpg 320w">
    </body></html>
    """
    static func image(_ width: Int, _ height: Int, different: Bool = false) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(gray: different ? 0 : 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: different ? 1 : 0, alpha: 1)
        context.fill(CGRect(x: 0, y: height / 3, width: width, height: height / 3))
        return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let mime: String
        let body: Data
        let status: Int
        switch url {
        case Self.embed:
            (mime, body, status) = ("text/html", Data(Self.html.utf8), 200)
        case Self.original:
            (mime, body, status) = ("image/png", Self.image(517, 730), 200)
        case Self.large:
            (mime, body, status) = ("image/png", Self.image(1080, 1350), 200)
        case Self.medium, Self.googlePreview:
            (mime, body, status) = ("image/png", Self.image(320, 400), 200)
        case Self.harryEmbed:
            let html = """
            <img src="https://scontent-example.cdninstagram.com/avatar.jpg">
            <img class="EmbeddedMediaImage" src="https://scontent-example.cdninstagram.com/post.jpg?width=700&amp;token=example"
                srcset="https://scontent-example.cdninstagram.com/post.jpg?stp=c0.88.700.700 700w">
            """
            (mime, body, status) = ("text/html", Data(html.utf8), 200)
        case Self.harryPhoto:
            (mime, body, status) = ("image/png", Self.image(700, 876), 200)
        case Self.retryPage.appendingPathComponent("embed/captioned", isDirectory: true):
            let html = "<img class='EmbeddedMediaImage' src='\(Self.retryPhoto)'>"
            (mime, body, status) = ("text/html", Data(html.utf8), 200)
        case Self.retryPhoto:
            Self.retryRequests += 1
            if Self.retryRequests == 1 {
                (mime, body, status) = ("text/plain", Data(), 500)
            } else {
                (mime, body, status) = ("image/png", Self.image(700, 876), 200)
            }
        default:
            (mime, body, status) = ("text/plain", Data(), 403)
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status,
            httpVersion: nil, headerFields: ["Content-Type": mime])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main struct ResolutionTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let candidates = SourceImages.candidates(in: ImageFixture.html, relativeTo: ImageFixture.embed)
        precondition(candidates.first == ImageFixture.original)
        precondition(candidates.count == 2)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ImageFixture.self]
        let store = PictureStore(session: URLSession(configuration: config))
        let small = ImageFixture.image(99, 140)
        let thumbnail = URL(string: "data:image/png;base64," + small.base64EncodedString())!
        let hit = Meme(id: "reddit", title: "Example", thumbnail: thumbnail,
                       original: URL(string: "https://example.org/blocked.jpg"), sourcePage: ImageFixture.page)
        let model = SearchModel(pictures: store)
        let first = Meme(id: "first", title: "", thumbnail: thumbnail, original: nil, sourcePage: nil)
        model.google.onResults?([first, hit])
        for _ in 0..<150 {
            if store.bestImage(for: hit)?.pixelCount == 517 * 730 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let best = store.bestImage(for: hit) else { preconditionFailure("No preview") }
        precondition(best.pixelSize == NSSize(width: 517, height: 730))
        let writer = MemeExport.item(for: best)!
        if let file = writer.string(forType: .fileURL), let url = URL(string: file) {
            try? FileManager.default.removeItem(at: url)
        }
        precondition(NSImage(data: writer.data(forType: .png)!)?.pixelSize == best.pixelSize)
        var received = false
        let failure = await store.findLargerSourceImage(for: hit) { url, image, _ in
            received = url == ImageFixture.original && image === best
            return true
        }
        precondition(failure == nil && received)
        let other = ImageFixture.image(99, 140, different: true)
        let wrong = Meme(id: "other", title: "", thumbnail: URL(string:"data:image/png;base64," + other.base64EncodedString())!,
                         original: nil, sourcePage: hit.sourcePage)
        let mismatch = await store.findLargerSourceImage(for: wrong) { _, _, _ in
            preconditionFailure("Unrelated photo accepted")
        }
        guard case .noMatchingSource = mismatch else { preconditionFailure("Expected rejection") }
        model.dismiss()

        let appleThumb = "data:image/png;base64," + ImageFixture.image(112, 140).base64EncodedString()
        // A large direct image that lost its top and bottom captions must
        // never displace the complete frame in either picker or full screen.
        let full = NSImage(data: ImageFixture.image(800, 1000))!
        let crop = full.cgImage(forProposedRect: nil, context: nil, hints: nil)!
            .cropping(to: CGRect(x: 0, y: 180, width: 800, height: 640))!
        let cropped = NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:])!
        let croppedURL = URL(string: "data:image/png;base64," + cropped.base64EncodedString())!
        let cutOff = Meme(id: "cutoff", title: "", thumbnail: URL(string: appleThumb)!,
                          original: croppedURL, sourcePage: nil)
        let checked = PictureStore(session: URLSession(configuration: config))
        _ = await checked.load(croppedURL)
        checked.prefetchSource(for: cutOff)
        let rejected = await checked.findLargerSourceImage(for: cutOff) { _, _, _ in
            preconditionFailure("Full screen accepted a cropped direct image")
        }
        guard case .noMatchingSource = rejected else { preconditionFailure("Expected crop rejection") }
        precondition(checked.bestImage(for: cutOff)?.pixelSize == NSSize(width: 112, height: 140))
        let restored = Meme(id: "restore", title: "", thumbnail: croppedURL,
                            original: URL(string: "data:image/png;base64," + ImageFixture.image(1600, 2000).base64EncodedString())!,
                            sourcePage: nil)
        var gotEdges = false
        _ = await checked.findLargerSourceImage(for: restored) { _, image, expanded in
            gotEdges = expanded && image.pixelCount == 1600 * 2000
            return true
        }
        precondition(gotEdges)
        let harry = Meme(id: "harry", title: "", thumbnail: URL(string: appleThumb)!,
                         original: nil, sourcePage: ImageFixture.harry)
        let instagram = PictureStore(session: URLSession(configuration: config))
        instagram.prefetchSource(for: harry)
        for _ in 0..<100 {
            if instagram.bestImage(for: harry)?.pixelCount == 700 * 876 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(instagram.bestImage(for: harry)?.pixelSize == NSSize(width: 700, height: 876))
        precondition(instagram.preview(for: harry.id, thumbnail: harry.thumbnail)?.url == ImageFixture.harryPhoto)
        let retry = Meme(id: "retry", title: "", thumbnail: URL(string: appleThumb)!,
                         original: nil, sourcePage: ImageFixture.retryPage)
        let retryStore = PictureStore(session: URLSession(configuration: config))
        retryStore.prefetchSource(for: retry)
        for _ in 0..<100 {
            if !retryStore.isResolving(retry) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(ImageFixture.retryRequests == 1 && retryStore.bestImage(for: retry)?.pixelCount == 112 * 140)
        retryStore.retrySmallPreview(retry)
        let retryFailure = await retryStore.findLargerSourceImage(for: retry) { _, _, _ in true }
        precondition(retryFailure == nil && retryStore.bestImage(for: retry)?.pixelCount == 700 * 876)
        precondition(ImageFixture.retryRequests == 2)
        let apple = Meme(id: "apple", title: "", thumbnail: URL(string: appleThumb)!,
                         original: nil, sourcePage: ImageFixture.apple)
        store.prefetchSource(for: apple)
        let appleFailure = await store.findLargerSourceImage(for: apple) { _, _, _ in false }
        precondition(appleFailure == nil && store.bestImage(for: apple)?.pixelCount == 1080 * 1350)
        precondition(SourceImages.instagramMedia(for: URL(string: "https://instagram.com.example.org/p/Ctjr8xxLuzw/")!).isEmpty)
        precondition(SourceImages.instagramMedia(for: URL(string: "https://www.instagram.com/profile/")!).isEmpty)

        // A live Google search is unnecessary. Exercise the real page script
        // on a local tile with an inline thumbnail and a blocked original.
        let web = WKWebView()
        let js = try String(contentsOfFile: "Sources/GoogleImages.js", encoding: .utf8)
        let value = try await web.evaluateJavaScript("""
        document.body.innerHTML = '<div data-docid="example"><button><img width="112" height="140" src="\(appleThumb)" data-src="\(ImageFixture.googlePreview)" data-iurl="https://example.org/blocked.jpg"></button></div>';
        document.querySelector('button').onclick = () => {
            const panel = document.createElement('div');
            panel.innerHTML = '<div data-id="example"><img id="irc_mi" src="\(appleThumb)" data-src="https://example.org/detail.jpg"></div>';
            document.body.append(panel);
        };
        let payload;
        window.webkit = {messageHandlers:{fastPullResults:{postMessage: json => payload = json}}};
        \(js)
        window.fastPullBegin(1);
        const detail = window.fastPullDetail(1, 'example', '', true);
        window.fastPullEnd(1);
        JSON.stringify({results:JSON.parse(payload).results,detail});
        """)
        struct Snapshot: Decodable { let results: [Meme]; let detail: [String] }
        let page = try JSONDecoder().decode(Snapshot.self, from: Data((value as! String).utf8))
        precondition(page.detail.contains("https://example.org/detail.jpg"))
        let generic = page.results[0]
        precondition(generic.alternatives == [ImageFixture.googlePreview])
        let fallback = PictureStore(session: URLSession(configuration: config))
        let issue = await fallback.findLargerSourceImage(for: generic) { _, _, _ in false }
        precondition(issue == nil && fallback.bestImage(for: generic)?.pixelCount == 320 * 400)
        try await testRenderedPreview(config, thumbnail: appleThumb)
        print("Resolution tests passed")
    }

    @MainActor static func testRenderedPreview(_ config: URLSessionConfiguration, thumbnail: String) async throws {
        let pictures = PictureStore(session: URLSession(configuration: config))
        let model = SearchModel(pictures: pictures)
        let google = model.google
        let full = ImageFixture.image(800, 1000).base64EncodedString()
        let other = ImageFixture.image(112, 140, different: true).base64EncodedString()
        let otherFull = ImageFixture.image(640, 800, different: true).base64EncodedString()
        // Blob images belong to the page. URLSession cannot fetch this image.
        let html = """
        <!doctype html><body>
        <div data-docid="render"><button onclick="showPhoto()">
        <img width="112" height="140" src="\(thumbnail)">
        </button></div>
        <div data-docid="other"><button onclick="showOther()">
        <img width="112" height="140" src="data:image/png;base64,\(other)">
        </button></div>
        <div data-id="render" style="position:absolute;top:50px;left:260px"></div>
        <script>
        const bytes = Uint8Array.from(atob('\(full)'), c => c.charCodeAt(0));
        const photo = new Image(400, 500);
        photo.id = 'irc_mi';
        photo.src = URL.createObjectURL(new Blob([bytes], {type:'image/png'}));
        function showPhoto() { document.querySelector('[data-id]').append(photo); }
        function showOther() {
            const panel = document.querySelector('[data-id]');
            panel.dataset.id = 'other';
            // A viewer can keep the previous photo visible as the next loads.
            setTimeout(() => photo.src = 'data:image/png;base64,\(otherFull)', 150);
        }
        </script>
        """
        google.observeResults(google.webView.loadHTMLString(html, baseURL: nil))
        for _ in 0..<150 {
            if google.hasLiveResults { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard model.results.count == 2 else { preconditionFailure("No local WebKit tiles") }
        let tile = model.results[0], second = model.results[1]
        let start = ContinuousClock.now
        model.prepareDrag(tile)
        for _ in 0..<180 {
            if let image = pictures.bestImage(for: tile), image.pixelCount >= 400 * 500 {
                print("Browser preview", image.pixelSize, start.duration(to: .now))
                model.prepareDrag(second)
                for _ in 0..<100 {
                    try await Task.sleep(for: .milliseconds(20))
                    guard let next = pictures.bestImage(for: second), next.pixelCount > 112 * 140 else { continue }
                    precondition(next.pixelCount == 640 * 800)
                    precondition(pictures.bestImage(for: tile) === image)
                    model.dismiss()
                    return
                }
                preconditionFailure("Switching results lost the new preview")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        preconditionFailure("Browser-only preview did not reach the picker")
    }
}
