import AppKit
import Combine
import SwiftUI
import WebKit

struct Meme: Decodable, Hashable, Identifiable {
    let id: String
    let title: String
    let thumbnail: URL
    let original: URL?
    let sourcePage: URL?
    var alternatives: [URL]? = nil

    var label: String { title.isEmpty ? "Meme" : title }

    var usesSourceRedirect: Bool {
        guard let sourcePage else { return false }
        return sourcePage.path == "/url" && ["www.google.com", "google.com"].contains(sourcePage.host)
    }
}

private struct GooglePage: Decodable {
    let token: Int
    let results: [Meme]
    let challenge: Bool
}

@MainActor
private final class GoogleMessages: NSObject, WKScriptMessageHandler {
    var receive: ((String) -> Void)?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        if message.frameInfo.isMainFrame, let body = message.body as? String {
            receive?(body)
        }
    }
}

@MainActor
final class GoogleImages: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    private let contentWorld: WKContentWorld
    private var navigation: WKNavigation?
    private var fallback: Task<Void, Never>?
    private var revision = 0
    private var showingPage = false
    private var detailRevision: Int?
    private var detailRequest = 0
    private var detailRedirect: URL?
    private var lastResults: [Meme] = []
    var onResults: (([Meme]) -> Void)?
    var onFallback: ((String) -> Void)?
    var onFailure: ((String) -> Void)?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        let contentWorld = WKContentWorld.world(name: "FastPullImages")
        self.contentWorld = contentWorld
        let messages = GoogleMessages()
        let controller = configuration.userContentController
        controller.add(messages, contentWorld: contentWorld, name: "fastPullResults")
        if let url = Bundle.main.url(forResource: "GoogleImages", withExtension: "js"),
           let script = try? String(contentsOf: url, encoding: .utf8) {
            controller.addUserScript(
                WKUserScript(source: script, injectionTime: .atDocumentStart,
                             forMainFrameOnly: true, in: contentWorld)
            )
        }
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 680),
                            configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        messages.receive = { [weak self] json in self?.receive(json) }
    }

    func warm() {
        webView.loadHTMLString("""
            <!doctype html>
            <link rel="preconnect" href="https://www.google.com">
            <link rel="preconnect" href="https://encrypted-tbn0.gstatic.com">
            """, baseURL: nil)
    }

    func search(_ query: String) {
        stop()
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.google.com"
        components.path = "/search"
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "udm", value: "2")
        ]
        // Form-style search query parsing treats a literal plus as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { return }
        observeResults(webView.load(URLRequest(url: url, timeoutInterval: 12)))
    }

    func observeResults(_ navigation: WKNavigation?) {
        self.navigation = navigation
        scheduleFallback(after: .seconds(12), message: "Google Images is taking longer than expected.")
    }

    var hasLiveResults: Bool { navigation != nil && !showingPage && !lastResults.isEmpty }

    enum Detail {
        case link(URL)
        case rendered(NSImage)
    }

    static func readFrame(_ frame: [String: Any], in view: WKWebView) async -> NSImage? {
        if let inline = frame["inline"] as? String, inline.count < 6_000_000,
           let comma = inline.firstIndex(of: ","),
           let data = Data(base64Encoded: String(inline[inline.index(after: comma)...])) {
            return try? ImageFile.decode(data).get()
        }
        guard let x = frame["x"] as? Double, let y = frame["y"] as? Double,
              let width = frame["width"] as? Double, let height = frame["height"] as? Double,
              let naturalWidth = frame["naturalWidth"] as? Double, naturalWidth > 0,
              width >= 80, height >= 80 else { return nil }
        let rect = CGRect(x: x, y: y, width: width, height: height)
        guard view.bounds.contains(rect) else { return nil }
        let snapshot = WKSnapshotConfiguration()
        snapshot.rect = rect
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        snapshot.snapshotWidth = NSNumber(value: min(width, naturalWidth / scale))
        return try? await view.takeSnapshot(configuration: snapshot)
    }

    func details(for meme: Meme, query: String, browsing: Bool = false) -> AsyncStream<Detail> {
        AsyncStream { continuation in
            let task = Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled, !browsing || self.hasLiveResults else {
                    continuation.finish()
                    return
                }
                if self.navigation == nil, !query.isEmpty { self.search(query) }
                let currentRevision = self.revision
                self.detailRequest += 1
                let request = self.detailRequest
                self.detailRedirect = nil
                self.detailRevision = currentRevision
                self.webView.configuration.preferences.inactiveSchedulingPolicy = .none
                defer {
                    if self.detailRevision == currentRevision, self.detailRequest == request {
                        self.detailRevision = nil
                        self.detailRedirect = nil
                        self.webView.configuration.preferences.inactiveSchedulingPolicy = .suspend
                    }
                    continuation.finish()
                }
                var seen: Set<URL> = []
                if let original = meme.original { seen.insert(original) }
                let arguments: [String: Any] = [
                    "token": currentRevision, "id": meme.id, "thumb": meme.thumbnail.absoluteString,
                    "browsing": browsing, "request": request
                ]
                let clock = ContinuousClock()
                let start = clock.now
                let deadline = start.advanced(by: .seconds(6))
                while !Task.isCancelled, self.navigation != nil, self.revision == currentRevision,
                      self.detailRequest == request, !self.showingPage, clock.now < deadline {
                    let value = try? await self.webView.callAsyncJavaScript(
                        """
                        const links = window.fastPullDetail?.(token, id, thumb, browsing);
                        if (links === null) return null;
                        return { links: links || [], frame: window.fastPullFrame?.(token, id, request) ?? null };
                        """,
                        arguments: arguments, in: nil, contentWorld: self.contentWorld
                    )
                    guard !Task.isCancelled, self.revision == currentRevision, self.detailRequest == request,
                          let result = value as? [String: Any] else { return }
                    if let frame = result["frame"] as? [String: Any],
                       let image = await Self.readFrame(frame, in: self.webView) {
                        guard !Task.isCancelled, self.revision == currentRevision,
                              self.detailRequest == request, !self.showingPage else { return }
                        continuation.yield(.rendered(image))
                    }
                    let candidates = (result["links"] as? [String] ?? []).compactMap { URL(string: $0) }
                    for url in candidates + [self.detailRedirect].compactMap({ $0 }) {
                        if seen.insert(url).inserted { continuation.yield(.link(url)) }
                    }
                    try? await Task.sleep(for: .milliseconds(clock.now - start < .seconds(1) ? 85 : 220))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func stop() {
        if navigation != nil {
            webView.evaluateJavaScript("window.fastPullEnd?.(\(revision));",
                                       in: nil, in: contentWorld, completionHandler: nil)
        }
        revision += 1
        fallback?.cancel()
        fallback = nil
        navigation = nil
        detailRevision = nil
        detailRedirect = nil
        webView.configuration.preferences.inactiveSchedulingPolicy = .suspend
        lastResults = []
        showingPage = false
        webView.stopLoading()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if showingPage, navigation !== self.navigation {
            revision += 1
            self.navigation = navigation
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigation != nil, response.isForMainFrame, let http = response.response as? HTTPURLResponse,
           http.statusCode == 429 || http.url?.host == "consent.google.com" ||
           http.url?.path.hasPrefix("/sorry") == true {
            showPage("Google needs your attention. Follow the steps shown below.")
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard navigation === self.navigation, self.navigation != nil else { return }
        beginObservation()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === self.navigation, self.navigation != nil else { return }
        beginObservation()
        if lastResults.isEmpty, !showingPage {
            scheduleFallback(after: .seconds(2), message: "View the results in Google Images.")
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(navigation, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        fail(navigation, error)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, action.targetFrame?.isMainFrame != false else {
            decisionHandler(.allow)
            return
        }
        if url.scheme == "https", let host = url.host,
           host == "google.com" || host.hasSuffix(".google.com") {
            if detailRevision == revision, url.path == "/imgres",
               let target = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first(where: { $0.name == "imgurl" })?.value,
               let original = URL(string: target), ["https", "http"].contains(original.scheme ?? "") {
                detailRedirect = original
                decisionHandler(.cancel)
                return
            }
            if action.targetFrame == nil { webView.load(action.request) }
            decisionHandler(action.targetFrame == nil ? .cancel : .allow)
            return
        }
        if showingPage, action.navigationType == .linkActivated,
           ["http", "https"].contains(url.scheme ?? "") {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(url.absoluteString == "about:blank" ? .allow : .cancel)
    }

    private func beginObservation() {
        // Set the token before testing for the script in case document-start injection is queued.
        let source = "window.fastPullToken = \(revision); window.fastPullBegin?.(window.fastPullToken);"
        webView.evaluateJavaScript(source, in: nil, in: contentWorld, completionHandler: nil)
    }

    private func receive(_ json: String) {
        guard navigation != nil,
              let page = try? JSONDecoder().decode(GooglePage.self, from: Data(json.utf8)),
              page.token == revision
        else { return }
        if page.challenge {
            showPage("Google needs your attention. Follow the steps shown below.")
        } else if !page.results.isEmpty, showingPage || page.results != lastResults {
            fallback?.cancel()
            showingPage = false
            lastResults = page.results
            onResults?(page.results)
        }
    }

    private func scheduleFallback(after delay: Duration, message: String) {
        fallback?.cancel()
        let currentRevision = revision
        fallback = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.revision == currentRevision,
                  self.lastResults.isEmpty else { return }
            self.showPage(message)
        }
    }

    private func showPage(_ message: String) {
        guard !showingPage else { return }
        showingPage = true
        onFallback?(message)
    }

    private func fail(_ navigation: WKNavigation?, _ error: Error) {
        guard navigation === self.navigation, self.navigation != nil,
              (error as NSError).code != NSURLErrorCancelled
        else { return }
        fallback?.cancel()
        if lastResults.isEmpty {
            onFailure?("Google Images couldn’t load. Press Return to retry.")
        }
    }
}

@MainActor
final class PictureStore {
    let imageReady = PassthroughSubject<URL, Never>()
    let lookupChanged = PassthroughSubject<URL, Never>()

    private enum SourceCheck {
        case match(URL, NSImage, expandsFrame: Bool)
        case differentImage
        case inaccessible(ImageAccessError)
    }

    private let cache = NSCache<NSURL, NSImage>()
    final class Preview {
        let url: URL
        let expandsFrame: Bool

        init(url: URL, expandsFrame: Bool) {
            self.url = url
            self.expandsFrame = expandsFrame
        }
    }

    private let previews = NSCache<NSString, Preview>()
    private var downloads: [URL: Task<ImageDownloadResult, Never>] = [:]
    private let session: URLSession

    init(session: URLSession? = nil) {
        cache.countLimit = 100
        cache.totalCostLimit = 128 * 1_024 * 1_024
        previews.countLimit = 100
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 7
        configuration.timeoutIntervalForResource = 10
        self.session = session ?? URLSession(configuration: configuration)
    }

    func cached(_ url: URL) -> NSImage? {
        if let image = cache.object(forKey: url as NSURL) { return image }
        // NSCache can evict even a just-inserted image under memory pressure.
        // The active lookup still owns the match needed by the picker and drag.
        for source in sources {
            if case .match(let matched, let image, _) = source.best, matched == url { return image }
        }
        return nil
    }

    func bestImage(for meme: Meme) -> NSImage? {
        // A cached direct URL may be a cropped rendition. Only promote it
        // once the lookup has checked it against this particular thumbnail.
        let source = sources.first { $0.meme.thumbnail == meme.thumbnail && $0.meme.id == meme.id }
        let remembered = preview(for: meme.id, thumbnail: meme.thumbnail)
        if let remembered, remembered.expandsFrame, let image = cached(remembered.url) { return image }
        var best = remembered.flatMap { cached($0.url) } ?? cached(meme.thumbnail)
        if case .match(_, let image, let expanded) = source?.best,
           expanded || image.pixelCount > (best?.pixelCount ?? 0) { best = image }
        if let stage = source?.stage, stage.pixelCount > (best?.pixelCount ?? 0),
           source?.hasExpandedImage != true { return stage }
        return best
    }

    func preview(for memeID: String, thumbnail: URL) -> Preview? {
        let item = previews.object(forKey: previewKey(memeID, thumbnail: thumbnail))
        if let item, item.url.scheme == "fastpull-frame", cached(item.url) == nil { return nil }
        return item
    }

    // A rendered preview is a temporary rendition, never a cached response
    // for the original URL. A higher resolution download can still replace it.
    func verifiedFrame(_ image: NSImage, thumbnail: URL) async -> Preview? {
        guard let reference = await load(thumbnail), !Task.isCancelled else { return nil }
        let url = URL(string: "fastpull-frame://image/\(UUID().uuidString)")!
        let check = await Self.check(.success(image), url: url, thumbnail: reference)
        guard case .match(_, _, let expanded) = check, !Task.isCancelled else { return nil }
        cache.setObject(image, forKey: url as NSURL, cost: image.pixelCount * 4)
        return Preview(url: url, expandsFrame: expanded)
    }

    func rememberPreview(_ url: URL, for memeID: String, thumbnail: URL, expandsFrame: Bool) {
        previews.setObject(Preview(url: url, expandsFrame: expandsFrame),
                           forKey: previewKey(memeID, thumbnail: thumbnail))
        imageReady.send(url)
    }

    private func previewKey(_ memeID: String, thumbnail: URL) -> NSString {
        "\(memeID):\(thumbnail.hashValue)" as NSString
    }

    func prefetch(_ url: URL?) {
        guard let url, cached(url) == nil else { return }
        _ = download(url)
    }

    func load(_ url: URL?) async -> NSImage? {
        guard let url else { return nil }
        return try? await loadImage(url).get()
    }

    func loadImage(_ url: URL) async -> ImageDownloadResult {
        if let cached = cached(url) { return .success(cached) }
        return await download(url).value
    }

    // The picker and full-screen view share a lookup. A slow HTML body must
    // never hold up a matching image already advertised by the page.
    @MainActor
    private final class SourceLookup {
        let meme: Meme
        var pageTask: Task<Void, Never>?
        var pendingPage: URL?
        var embeddedOriginal: URL?
        var checks: [URL: Task<Void, Never>] = [:]
        var started = Set<URL>()
        var candidates: [URL] = []
        var extra: [URL] = []
        var best: SourceCheck?
        var hasExpandedImage: Bool {
            if case .match(_, _, true) = best { return true }
            return false
        }
        var stage: NSImage?
        var stageURL: URL?
        var failure: ImageAccessError?
        var retriedEmbed = false
        var embedRateLimited = false
        var transientFailures = Set<URL>()
        var checkedImage = false
        var viewer: AsyncStream<SourceCheck>.Continuation?

        init(_ meme: Meme) {
            self.meme = meme
            let options = meme.alternatives ?? []
            // Give one smaller Google preview a slot alongside the original.
            extra = Array(options.prefix(1)) + [meme.original].compactMap { $0 } + Array(options.dropFirst())
        }

        func cancel() {
            pageTask?.cancel()
            checks.values.forEach { $0.cancel() }
            viewer?.finish()
        }
    }

    private var sources: [SourceLookup] = []

    func stage(for meme: Meme) -> NSImage? {
        sources.first { $0.meme.id == meme.id && $0.meme.thumbnail == meme.thumbnail }?.stage
    }

    private func showStage(_ image: NSImage, from url: URL) async {
        for lookup in sources where lookup.checks[url] != nil {
            let meme = lookup.meme
            guard let thumbnail = cached(meme.thumbnail),
                  image.pixelCount > (bestImage(for: meme)?.pixelCount ?? 0),
                  case .match = await Self.check(.success(image), url: url, thumbnail: thumbnail),
                  downloads[url] != nil, lookup.checks[url] != nil,
                  sources.contains(where: { $0 === lookup }),
                  image.pixelCount > (bestImage(for: meme)?.pixelCount ?? 0) else { continue }
            lookup.stage = image
            lookup.stageURL = url
            imageReady.send(meme.thumbnail)
        }
    }
    private var detailTask: Task<Void, Never>?
    private var detailTarget: URL?

    func stopDetail() {
        detailTask?.cancel()
        detailTask = nil
        let old = detailTarget
        detailTarget = nil
        if let old { lookupChanged.send(old) }
    }

    // Check only the current selection, on the already loaded results page.
    func checkDetail(for meme: Meme, google: GoogleImages) {
        if detailTarget == meme.thumbnail { return }
        stopDetail()
        guard google.hasLiveResults, (bestImage(for: meme)?.pixelCount ?? 0) < 500 * 500 else { return }
        detailTarget = meme.thumbnail
        lookupChanged.send(meme.thumbnail)
        detailTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.stopDetail() } }
            guard (self.bestImage(for: meme)?.pixelCount ?? 0) < 500 * 500 else { return }
            let lookup = self.prepareSource(for: meme)
            for await detail in google.details(for: meme, query: "", browsing: true) {
                guard !Task.isCancelled, self.sources.contains(where: { $0 === lookup }),
                      (self.bestImage(for: meme)?.pixelCount ?? 0) < 500 * 500 else { break }
                switch detail {
                case .rendered(let image):
                    guard let frame = await self.verifiedFrame(image, thumbnail: meme.thumbnail),
                          self.sources.contains(where: { $0 === lookup }) else { continue }
                    self.record(.match(frame.url, image, expandsFrame: frame.expandsFrame), for: lookup)
                case .link(let url):
                    guard !lookup.extra.contains(url) else { continue }
                    lookup.extra.insert(url, at: 0)
                    self.startChecks(lookup)
                }
            }
        }
    }

    func prefetchSource(for meme: Meme, keeping selected: Meme? = nil) {
        guard meme.original != nil || meme.sourcePage != nil || meme.alternatives?.isEmpty == false else { return }
        // A direct URL can be broken or another small rendition. Don't let
        // its presence alone prevent an independent source lookup.
        if let preview = preview(for: meme.id, thumbnail: meme.thumbnail),
           let best = cached(preview.url), best.pixelCount >= 500 * 500,
           meme.original == nil || meme.original == preview.url { return }
        _ = prepareSource(for: meme, keeping: selected)
    }

    // A completed lookup stays alive while the grid is open. Give a user
    // opening a small result one fresh chance to get the public embed.
    func retrySmallPreview(_ meme: Meme) {
        guard let page = meme.sourcePage, let embed = SourceImages.instagramEmbed(for: page),
              let lookup = sources.first(where: { $0.meme.thumbnail == meme.thumbnail && $0.meme.sourcePage == page }),
              !lookup.retriedEmbed, !lookup.embedRateLimited,
              lookup.pageTask == nil, lookup.checks.isEmpty,
              (bestImage(for: meme)?.pixelCount ?? 0) < 500 * 500 else { return }
        lookup.retriedEmbed = true
        readSourcePage(embed, for: lookup, isInstagramEmbed: true)
        lookupChanged.send(meme.thumbnail)
    }

    func isResolving(_ meme: Meme) -> Bool {
        if detailTarget == meme.thumbnail { return true }
        if let url = meme.original, downloads[url] != nil { return true }
        if let url = preview(for: meme.id, thumbnail: meme.thumbnail)?.url, downloads[url] != nil { return true }
        return sources.contains {
            $0.meme.thumbnail == meme.thumbnail && ($0.pageTask != nil || !$0.checks.isEmpty)
        }
    }

    func cancelSourcePrefetch() {
        stopDetail()
        sources.forEach { $0.cancel() }
        sources.removeAll()
    }

    private func prepareSource(for meme: Meme, keeping selected: Meme? = nil) -> SourceLookup {
        if let index = sources.firstIndex(where: {
            $0.meme.id == meme.id && $0.meme.sourcePage == meme.sourcePage && $0.meme.thumbnail == meme.thumbnail
        }) {
            let lookup = sources.remove(at: index)
            sources.append(lookup)
            let options = [meme.original].compactMap { $0 } + (meme.alternatives ?? [])
            let added = options.filter { !lookup.extra.contains($0) }
            if !added.isEmpty {
                lookup.extra += added
                startChecks(lookup)
            }
            return lookup
        }
        // Keep the keyboard selection warm while the pointer visits a card.
        if sources.count == 2 {
            let index = sources[0].meme.id == selected?.id ? 1 : 0
            let old = sources.remove(at: index)
            old.cancel()
            lookupChanged.send(old.meme.thumbnail)
        }
        let lookup = SourceLookup(meme)
        sources.append(lookup)
        prefetch(meme.thumbnail)
        if let page = meme.sourcePage {
            let media = SourceImages.instagramMedia(for: page)
            if let embed = SourceImages.instagramEmbed(for: page), let original = media.first {
                // Leave room for Google's preview and the embed even when
                // the public media redirect stalls on Instagram's CDN.
                lookup.extra.insert(original, at: 0)
                lookup.pendingPage = page
                readSourcePage(embed, for: lookup, isInstagramEmbed: true, fallback: Array(media.dropFirst()))
            } else {
                readSourcePage(page, for: lookup)
            }
        }
        startChecks(lookup)
        lookupChanged.send(meme.thumbnail)
        return lookup
    }

    private func readSourcePage(_ page: URL, for lookup: SourceLookup,
                                isInstagramEmbed: Bool = false, fallback: [URL] = []) {
        lookup.pageTask = Task { [weak self, session] in
            let result = await SourceImages.candidates(at: page, session: session) { [weak self] urls in
                guard !Task.isCancelled else { return }
                lookup.candidates = urls
                self?.startChecks(lookup)
            }
            guard !Task.isCancelled else { return }
            lookup.pageTask = nil
            switch result {
            case .success(let urls):
                lookup.candidates = urls
                if isInstagramEmbed, let primary = urls.first {
                    lookup.embeddedOriginal = primary
                    if lookup.retriedEmbed && lookup.transientFailures.contains(primary) {
                        lookup.started.remove(primary)
                    }
                    lookup.candidates.removeFirst()
                }
            case .failure(let issue):
                if isInstagramEmbed, case .http(429, _) = issue { lookup.embedRateLimited = true }
                lookup.failure = issue
            }
            lookup.candidates += fallback
            self?.startChecks(lookup)
        }
    }

    private func startChecks(_ lookup: SourceLookup) {
        let meme = lookup.meme
        let primary = [lookup.embeddedOriginal].compactMap { $0 }
        for url in primary + lookup.extra + lookup.candidates {
            let browsing = lookup.viewer == nil
            // Reserve a slot for the embedded original if two other hosts
            // are already busy. Smaller variants can wait for a free slot.
            let embedFirst = url == lookup.embeddedOriginal
            let limit = browsing && !embedFirst ? 2 : 3
            if lookup.checks.count >= limit { break }
            if browsing {
                if !embedFirst && lookup.started.count >= 6 { break }
                if case .match(let bestURL, let image, _) = lookup.best,
                   bestURL.scheme != "fastpull-frame", image.pixelCount >= 500 * 500 { break }
                if !embedFirst && !lookup.extra.contains(url), lookup.started.subtracting(lookup.extra).count >= 4 { break }
            }
            guard url != meme.thumbnail, lookup.started.insert(url).inserted else { continue }
            lookup.checks[url] = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                async let thumbnail = self.load(meme.thumbnail)
                let download = await self.loadImage(url)
                if let reference = await thumbnail, !Task.isCancelled {
                    let result = await Self.check(download, url: url, thumbnail: reference)
                    switch result {
                    case .inaccessible(.connection), .inaccessible(.http(500...599, _)):
                        lookup.transientFailures.insert(url)
                    default: break
                    }
                    if !Task.isCancelled { self.record(result, for: lookup) }
                } else if !Task.isCancelled, url == meme.original, case .success(let image) = download {
                    self.record(.match(url, image, expandsFrame: false), for: lookup)
                }
                if lookup.stageURL == url {
                    lookup.stage = nil
                    lookup.stageURL = nil
                    self.imageReady.send(meme.thumbnail)
                }
                lookup.checks[url] = nil
                if !Task.isCancelled { self.startChecks(lookup) }
            }
        }
        if lookup.pageTask == nil, lookup.checks.isEmpty {
            if lookup.best == nil, let page = lookup.pendingPage {
                lookup.pendingPage = nil
                readSourcePage(page, for: lookup)
                return
            }
            lookupChanged.send(meme.thumbnail)
            guard let viewer = lookup.viewer else { return }
            if lookup.best == nil {
                viewer.yield(.inaccessible(lookup.checkedImage ? .noMatchingSource : lookup.failure ?? .noMatchingSource))
            }
            viewer.finish()
        }
    }

    private func record(_ result: SourceCheck, for lookup: SourceLookup) {
        switch result {
        case .inaccessible(let issue):
            if lookup.failure == nil { lookup.failure = issue }
        case .differentImage:
            lookup.checkedImage = true
        case .match(let url, let image, let expanded):
            if case .match(_, let previous, let wasExpanded) = lookup.best {
                if wasExpanded && !expanded { return }
                if wasExpanded == expanded && previous.pixelCount >= image.pixelCount { return }
            }
            lookup.best = result
            if detailTarget == lookup.meme.thumbnail, image.pixelCount >= 500 * 500 { stopDetail() }
            if let viewer = lookup.viewer {
                viewer.yield(result)
            } else {
                rememberPreview(url, for: lookup.meme.id, thumbnail: lookup.meme.thumbnail, expandsFrame: expanded)
            }
        }
    }

    nonisolated private static func check(_ result: ImageDownloadResult, url: URL, thumbnail: NSImage) async -> SourceCheck {
        switch result {
        case .failure(let issue): return .inaccessible(issue)
        case .success(let image):
            guard let match = ImageSignature(thumbnail)?.match(in: image),
                  match == .expandedFrame || image.pixelCount >= Int(Double(thumbnail.pixelCount) * 1.3)
            else { return .differentImage }
            return .match(url, image, expandsFrame: match == .expandedFrame)
        }
    }

    func findLargerSourceImage(for meme: Meme, show: (URL, NSImage, Bool) -> Bool) async -> ImageAccessError? {
        guard meme.original != nil || meme.sourcePage != nil || meme.alternatives?.isEmpty == false,
              !Task.isCancelled else { return nil }
        let lookup = prepareSource(for: meme)
        retrySmallPreview(meme)
        let (stream, viewer) = AsyncStream.makeStream(of: SourceCheck.self)
        lookup.viewer = viewer
        defer { lookup.viewer = nil }
        if let best = lookup.best { viewer.yield(best) }
        startChecks(lookup)
        for await result in stream {
            guard !Task.isCancelled else { return nil }
            switch result {
            case .match(let url, let image, let expanded):
                if show(url, image, expanded) { return nil }
            case .inaccessible(let issue): return issue
            case .differentImage: break
            }
        }
        return nil
    }

    private func download(_ url: URL) -> Task<ImageDownloadResult, Never> {
        if let download = downloads[url] { return download }
        let download = Task { [weak self, session] in
            let result = await Self.fetch(url, session: session) { [weak self] image in
                Task { @MainActor [weak self] in await self?.showStage(image, from: url) }
            }
            if let self {
                self.downloads[url] = nil
                if case .success(let image) = result {
                    self.cache.setObject(image, forKey: url as NSURL, cost: image.pixelCount * 4)
                    self.imageReady.send(url)
                }
                self.lookupChanged.send(url)
            }
            return result
        }
        downloads[url] = download
        return download
    }

    nonisolated private static func fetch(_ url: URL, session: URLSession,
                                        preview: @escaping @Sendable (NSImage) -> Void) async -> ImageDownloadResult {
        if url.scheme == "data" {
            let value = url.absoluteString
            guard value.hasPrefix("data:image/"),
                  let separator = value.firstIndex(of: ","),
                  value[..<separator].hasSuffix(";base64"),
                  let decoded = Data(base64Encoded: String(value[value.index(after: separator)...]))
            else { return .failure(.invalidImage) }
            return ImageFile.decode(decoded)
        }

        guard let scheme = url.scheme, ["https", "http"].contains(scheme) else { return .failure(.invalidImage) }
        do {
            var request = URLRequest(url: url)
            request.setValue("image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
            let data = try await ImageFile.receive(request, session: session, preview: preview)
            return ImageFile.decode(data)
        } catch let issue as ImageAccessError {
            return .failure(issue)
        } catch {
            if (error as? URLError)?.code == .appTransportSecurityRequiresSecureConnection,
               let secureURL = ImageFile.secureURL(for: url) {
                return await fetch(secureURL, session: session, preview: preview)
            }
            return .failure(ImageFile.connectionError(error, for: url))
        }
    }
}

extension NSImage {
    var pixelSize: NSSize {
        let sizes = representations.map {
            NSSize(width: min(max($0.pixelsWide, 1), 10_000), height: min(max($0.pixelsHigh, 1), 10_000))
        }
        return sizes.max { $0.width * $0.height < $1.width * $1.height } ?? NSSize(width: 1, height: 1)
    }

    var pixelCount: Int {
        let size = pixelSize
        return Int(size.width * size.height)
    }
}

@MainActor
final class SearchModel: ObservableObject {
    enum State: Equatable {
        case idle, loading, results, google(String), web(URL), error(String)
    }

    private enum PendingPreview {
        case standard, fitScreen
    }

    enum Provider: String { case google = "Google", giphy = "GIPHY" }
    static let seed = " meme"
    @Published private(set) var provider: Provider = .google
    private let giphy: GiphyClient
    private var giphyKey: String?
    private let readGiphyKey: () -> String?
    private var gifSearch: Task<Void, Never>?
    private(set) var gifs: [String: GiphyPlayback] = [:]
    var onGiphySettings: (() -> Void)?
    var onWebGIF: ((URL) -> Void)?
    private var emptyQuery: String { provider == .google ? Self.seed : "" }

    @Published var query = SearchModel.seed {
        didSet { if query != oldValue { schedule() } }
    }
    @Published private(set) var state: State = .idle
    @Published private(set) var results: [Meme] = []
    @Published private var pendingPreview: PendingPreview?
    @Published var selection = 0
    var hoveredID: String?
    @Published var focusRequest = 0

    let google = GoogleImages()
    let pictures: PictureStore
    var onStateChange: ((State) -> Void)?
    var onDismiss: (() -> Void)?
    enum DragState { case dragging, copied, cancelled }
    var onDragChange: ((DragState) -> Void)?
    private var dragging = false

    func changeDragState(_ state: DragState) {
        dragging = state == .dragging
        onDragChange?(state)
    }

    var onOpen: ((Meme, Bool) -> Void)?
    var onEnrichedResults: (([Meme]) -> Void)?
    private var delayedSearch: Task<Void, Never>?
    private var nextResult: Task<Void, Never>?
    private var searchResults: [String: (results: [Meme], date: Date)] = [:]
    private var activeQuery = ""
    private var searchStarted = false
    private var refreshingCachedResults = false
    private var previewHasOpened = false
    private var prefetchedOriginals: Set<URL> = []

    init(giphy: GiphyClient = GiphyClient(), pictures: PictureStore? = nil,
         readGiphyKey: @escaping () -> String? = GiphyKey.read) {
        self.pictures = pictures ?? PictureStore()
        self.readGiphyKey = readGiphyKey
        self.giphy = giphy
        google.onResults = { [weak self] results in
            if self?.provider == .google { self?.show(results) }
        }
        google.onFallback = { [weak self] message in
            if let self, self.provider == .google, self.results.isEmpty { self.transition(to: .google(message)) }
        }
        google.onFailure = { [weak self] message in
            if let self, self.provider == .google, self.results.isEmpty {
                self.pendingPreview = nil
                self.transition(to: .error(message))
            }
        }
    }

    var openFirstWhenReady: Bool { pendingPreview != nil }
    var hasTypedQuery: Bool { query != emptyQuery && !query.isEmpty }

    func switchTo(_ next: Provider) {
        guard provider != next, !dragging else { return }
        let text = provider == .google && query.hasSuffix(Self.seed) ? String(query.dropLast(Self.seed.count)) : query
        provider = next
        giphyKey = next == .giphy ? readGiphyKey() : nil
        let updated = next == .google && !text.hasSuffix(Self.seed) ? text + Self.seed : text
        if query == updated { schedule() } else { query = updated }
        focusRequest += 1
    }

    func updateGiphyKey(_ key: String?) {
        giphyKey = key
        if provider == .giphy { schedule() }
    }

    func dismiss() {
        provider = .google
        giphyKey = nil
        reset()
    }

    func reset() {
        hoveredID = nil
        if query != emptyQuery {
            query = emptyQuery
        } else if state != .idle {
            schedule()
        }
    }

    func details(for meme: Meme) -> AsyncStream<GoogleImages.Detail> {
        google.details(for: meme, query: activeQuery)
    }

    func prepareDrag(_ meme: Meme) {
        guard !previewHasOpened, results.contains(where: { $0.id == meme.id }) else { return }
        nextResult?.cancel()
        prefetchOriginal(meme)
        if provider == .google {
            let selected = results.indices.contains(selection) ? results[selection] : nil
            pictures.prefetchSource(for: meme, keeping: selected)
            pictures.checkDetail(for: meme, google: google)
        }
    }

    func open(_ meme: Meme, fitToScreen: Bool = false) {
        nextResult?.cancel()
        pictures.stopDetail()
        gifs[meme.id]?.upgrade()
        previewHasOpened = true
        onOpen?(meme, fitToScreen)
    }

    func submit() {
        if state == .results, results.indices.contains(selection) {
            open(results[selection])
            return
        }
        guard !activeQuery.isEmpty else { return }
        switch state {
        case .loading:
            pendingPreview = pendingPreview == nil ? .standard : .fitScreen
            if !searchStarted { start() }
        case .error, .google:
            pendingPreview = .standard
            start()
        default:
            break
        }
    }

    func moveSelection(_ amount: Int) -> Bool {
        guard state == .results, !results.isEmpty else { return false }
        selection = (selection + amount + results.count) % results.count
        prepareDrag(results[selection])
        return true
    }

    private func schedule() {
        delayedSearch?.cancel()
        nextResult?.cancel()
        nextResult = nil
        gifSearch?.cancel()
        gifs.values.forEach { $0.cancel() }
        gifs.removeAll()
        pictures.cancelSourcePrefetch()
        google.stop()
        activeQuery = hasTypedQuery ? query.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        searchStarted = false
        refreshingCachedResults = false
        pendingPreview = nil
        previewHasOpened = false
        prefetchedOriginals.removeAll()
        results = []
        selection = 0
        guard !activeQuery.isEmpty else {
            transition(to: .idle)
            return
        }
        if provider == .google, let entry = searchResults[activeQuery], Date().timeIntervalSince(entry.date) < 3_600 {
            show(entry.results, store: false)
            if entry.results.count < 6 {
                refreshingCachedResults = true
                searchStarted = true
                google.search(activeQuery)
            }
            return
        }
        transition(to: .loading)
        let delay = provider == .google ? 160 : 400
        delayedSearch = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            if !Task.isCancelled { self?.start() }
        }
    }

    private func start() {
        delayedSearch?.cancel()
        searchStarted = true
        transition(to: .loading)
        guard provider == .giphy else { google.search(activeQuery); return }
        guard let key = giphyKey else {
            pendingPreview = nil
            transition(to: .web(GiphyClient.webURL(activeQuery)))
            return
        }
        gifSearch?.cancel()
        gifSearch = Task { [weak self, giphy, activeQuery] in
            do {
                let hits = try await giphy.search(query: activeQuery, key: key)
                guard let self, !Task.isCancelled else { return }
                for hit in hits { self.gifs[hit.meme.id] = GiphyPlayback(hit, client: giphy) }
                self.show(hits.map(\.meme), store: false)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.pendingPreview = nil
                self.transition(to: .error(((error as? GiphyClient.Failure) ?? .unavailable).rawValue))
            }
        }
    }

    private func show(_ results: [Meme], store: Bool = true) {
        // Keep the native dragging source mounted until AppKit reports the drop.
        guard !dragging else { return }
        if store {
            if refreshingCachedResults, results.count < self.results.count { return }
            refreshingCachedResults = false
            if searchResults[activeQuery] == nil, searchResults.count >= 64,
               let oldest = searchResults.min(by: { $0.value.date < $1.value.date })?.key {
                searchResults.removeValue(forKey: oldest)
            }
            searchResults[activeQuery] = (results, Date())
        }
        let selectedID = self.results.indices.contains(selection) ? self.results[selection].id : nil
        let countChanged = self.results.count != results.count
        self.results = results
        selection = results.firstIndex { $0.id == selectedID } ?? 0
        // Start the visible thumbnails without waiting for grid layout.
        if provider == .google {
            for result in results { pictures.prefetch(result.thumbnail) }
        }
        if let first = results.first { prefetchOriginal(first) }
        if results.indices.contains(selection) {
            prefetchOriginal(results[selection])
            if !previewHasOpened { pictures.prefetchSource(for: results[selection]) }
        }
        // Warm the runner-up once the query settles. A hover, key press or
        // new search takes precedence. Never issue a second Google search.
        if provider == .google, selection == 0, results.count > 1,
           nextResult == nil, !previewHasOpened, pendingPreview == nil {
            nextResult = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(90))
                guard let self, !Task.isCancelled, self.results.count > 1 else { return }
                let second = self.results[1]
                self.prefetchOriginal(second)
                self.pictures.prefetchSource(for: second, keeping: self.results[0])
            }
        }
        if state == .results {
            if countChanged { onStateChange?(.results) }
        } else {
            transition(to: .results)
        }
        onEnrichedResults?(results)
        if let pendingPreview, let first = results.first {
            self.pendingPreview = nil
            open(first, fitToScreen: pendingPreview == .fitScreen)
        }
    }

    private func prefetchOriginal(_ meme: Meme) {
        if let gif = gifs[meme.id] { gif.upgrade(); return }
        let remembered = pictures.preview(for: meme.id, thumbnail: meme.thumbnail)?.url
        for url in [remembered, meme.original].compactMap({ $0 }) where prefetchedOriginals.insert(url).inserted {
            pictures.prefetch(url)
        }
    }

    private func transition(to state: State) {
        guard self.state != state else { return }
        self.state = state
        onStateChange?(state)
    }
}
