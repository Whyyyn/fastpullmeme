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
    private var detailRedirect: URL?
    private var lastResults: [Meme] = []
    var onResults: (([Meme]) -> Void)?
    var onFallback: ((String) -> Void)?
    var onFailure: ((String) -> Void)?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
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
        navigation = webView.load(URLRequest(url: url, timeoutInterval: 12))
        scheduleFallback(after: .seconds(12), message: "Google Images is taking longer than expected.")
    }

    func detailURLs(for meme: Meme, query: String) -> AsyncStream<URL> {
        AsyncStream { continuation in
            let task = Task { @MainActor [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                if self.navigation == nil, !query.isEmpty { self.search(query) }
                let currentRevision = self.revision
                self.detailRevision = currentRevision
                self.webView.configuration.preferences.inactiveSchedulingPolicy = .none
                defer {
                    if self.detailRevision == currentRevision {
                        self.detailRevision = nil
                        self.detailRedirect = nil
                        self.webView.configuration.preferences.inactiveSchedulingPolicy = .suspend
                    }
                    continuation.finish()
                }
                var seen: Set<URL> = []
                if let original = meme.original { seen.insert(original) }
                let arguments: [String: Any] = [
                    "token": currentRevision, "id": meme.id, "thumb": meme.thumbnail.absoluteString
                ]
                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .seconds(5))
                while !Task.isCancelled, self.navigation != nil, self.revision == currentRevision,
                      !self.showingPage, clock.now < deadline {
                    let value = try? await self.webView.callAsyncJavaScript(
                        "return window.fastPullDetail?.(token, id, thumb) ?? [];",
                        arguments: arguments, in: nil, contentWorld: self.contentWorld
                    )
                    guard !Task.isCancelled, self.revision == currentRevision else { return }
                    let candidates = (value as? [String] ?? []).compactMap { URL(string: $0) }
                    for url in candidates + [self.detailRedirect].compactMap({ $0 }) {
                        if seen.insert(url).inserted { continuation.yield(url) }
                    }
                    try? await Task.sleep(for: .milliseconds(110))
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

    init() {
        cache.countLimit = 100
        cache.totalCostLimit = 128 * 1_024 * 1_024
        previews.countLimit = 100
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 7
        configuration.timeoutIntervalForResource = 10
        session = URLSession(configuration: configuration)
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
        if let source = sources.first(where: { $0.meme.thumbnail == meme.thumbnail }),
           case .match(_, let image, let expanded) = source.best {
            if !expanded, let direct = meme.original.flatMap(cached), direct.pixelCount > image.pixelCount {
                return direct
            }
            return image
        }
        let remembered = preview(for: meme.id, thumbnail: meme.thumbnail)
        if let remembered, remembered.expandsFrame, let image = cached(remembered.url) { return image }
        return [remembered?.url, meme.original, meme.thumbnail]
            .compactMap { $0.flatMap(cached) }
            .max { $0.pixelCount < $1.pixelCount }
    }

    func preview(for memeID: String, thumbnail: URL) -> Preview? {
        previews.object(forKey: previewKey(memeID, thumbnail: thumbnail))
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
        var checks: [URL: Task<Void, Never>] = [:]
        var started = Set<URL>()
        var candidates: [URL] = []
        var best: SourceCheck?
        var failure: ImageAccessError?
        var checkedImage = false
        var viewer: AsyncStream<SourceCheck>.Continuation?

        init(_ meme: Meme) { self.meme = meme }

        func cancel() {
            pageTask?.cancel()
            checks.values.forEach { $0.cancel() }
            viewer?.finish()
        }
    }

    private var sources: [SourceLookup] = []

    func prefetchSource(for meme: Meme, keeping selected: Meme? = nil) {
        guard meme.sourcePage != nil, meme.original == nil,
              preview(for: meme.id, thumbnail: meme.thumbnail) == nil else { return }
        _ = prepareSource(for: meme, keeping: selected)
    }

    func cancelSourcePrefetch() {
        sources.forEach { $0.cancel() }
        sources.removeAll()
    }

    private func prepareSource(for meme: Meme, keeping selected: Meme? = nil) -> SourceLookup {
        if let index = sources.firstIndex(where: {
            $0.meme.sourcePage == meme.sourcePage && $0.meme.thumbnail == meme.thumbnail
        }) {
            let lookup = sources.remove(at: index)
            sources.append(lookup)
            return lookup
        }
        // Keep the keyboard selection warm while the pointer visits a card.
        if sources.count == 2 {
            let index = sources[0].meme.id == selected?.id ? 1 : 0
            sources.remove(at: index).cancel()
        }
        let lookup = SourceLookup(meme)
        sources.append(lookup)
        guard let page = meme.sourcePage else { return lookup }
        prefetch(meme.thumbnail)
        lookup.pageTask = Task { [weak self, session] in
            let result = await SourceImages.candidates(at: page, session: session) { [weak self] urls in
                guard !Task.isCancelled else { return }
                lookup.candidates = urls
                self?.startChecks(lookup)
            }
            guard !Task.isCancelled else { return }
            lookup.pageTask = nil
            switch result {
            case .success(let urls): lookup.candidates = urls
            case .failure(let issue): lookup.failure = issue
            }
            self?.startChecks(lookup)
        }
        return lookup
    }

    private func startChecks(_ lookup: SourceLookup) {
        let meme = lookup.meme
        for url in lookup.candidates {
            if lookup.checks.count >= 3 || (lookup.viewer == nil && lookup.started.count >= 2) { break }
            guard url != meme.thumbnail, url != meme.original, lookup.started.insert(url).inserted else { continue }
            lookup.checks[url] = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                async let thumbnail = self.load(meme.thumbnail)
                let download = await self.loadImage(url)
                if let reference = await thumbnail, !Task.isCancelled {
                    let result = await Self.check(download, url: url, thumbnail: reference)
                    if !Task.isCancelled { self.record(result, for: lookup) }
                }
                lookup.checks[url] = nil
                if !Task.isCancelled { self.startChecks(lookup) }
            }
        }
        if lookup.pageTask == nil, lookup.checks.isEmpty, let viewer = lookup.viewer {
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
        guard meme.sourcePage != nil, !Task.isCancelled else { return nil }
        let lookup = prepareSource(for: meme)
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
            let result = await Self.fetch(url, session: session)
            if let self {
                self.downloads[url] = nil
                if case .success(let image) = result {
                    self.cache.setObject(image, forKey: url as NSURL, cost: image.pixelCount * 4)
                    self.imageReady.send(url)
                }
            }
            return result
        }
        downloads[url] = download
        return download
    }

    nonisolated private static func fetch(_ url: URL, session: URLSession) async -> ImageDownloadResult {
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
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failure(.invalidImage) }
            guard 200..<300 ~= http.statusCode else {
                return .failure(.http(http.statusCode, host: http.url?.host))
            }
            return ImageFile.decode(data)
        } catch {
            if (error as? URLError)?.code == .appTransportSecurityRequiresSecureConnection,
               let secureURL = ImageFile.secureURL(for: url) {
                return await fetch(secureURL, session: session)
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
        case idle, loading, results, google(String), error(String)
    }

    private enum PendingPreview {
        case standard, fitScreen
    }

    static let seed = " meme"

    @Published var query = SearchModel.seed {
        didSet { if query != oldValue { schedule() } }
    }
    @Published private(set) var state: State = .idle
    @Published private(set) var results: [Meme] = []
    @Published private var pendingPreview: PendingPreview?
    @Published var selection = 0
    @Published var focusRequest = 0

    let google = GoogleImages()
    let pictures = PictureStore()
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
    private var searchResults: [String: (results: [Meme], date: Date)] = [:]
    private var activeQuery = ""
    private var searchStarted = false
    private var refreshingCachedResults = false
    private var previewHasOpened = false
    private var prefetchedOriginals: Set<URL> = []

    init() {
        google.onResults = { [weak self] results in self?.show(results) }
        google.onFallback = { [weak self] message in
            if let self, self.results.isEmpty { self.transition(to: .google(message)) }
        }
        google.onFailure = { [weak self] message in
            if let self, self.results.isEmpty {
                self.pendingPreview = nil
                self.transition(to: .error(message))
            }
        }
    }

    var openFirstWhenReady: Bool { pendingPreview != nil }
    var hasTypedQuery: Bool { query != Self.seed && !query.isEmpty }

    func reset() {
        if query != Self.seed {
            query = Self.seed
        } else if state != .idle {
            schedule()
        }
    }

    func detailURLs(for meme: Meme) -> AsyncStream<URL> {
        google.detailURLs(for: meme, query: activeQuery)
    }

    func prepareDrag(_ meme: Meme) {
        guard !previewHasOpened, results.contains(where: { $0.id == meme.id }) else { return }
        prefetchOriginal(meme)
        pictures.prefetchSource(for: meme, keeping: results.indices.contains(selection) ? results[selection] : nil)
    }

    func open(_ meme: Meme, fitToScreen: Bool = false) {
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
        prefetchOriginal(results[selection])
        pictures.prefetchSource(for: results[selection])
        return true
    }

    private func schedule() {
        delayedSearch?.cancel()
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
        if let entry = searchResults[activeQuery], Date().timeIntervalSince(entry.date) < 3_600 {
            show(entry.results, store: false)
            if entry.results.count < 6 {
                refreshingCachedResults = true
                searchStarted = true
                google.search(activeQuery)
            }
            return
        }
        transition(to: .loading)
        delayedSearch = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            if !Task.isCancelled { self?.start() }
        }
    }

    private func start() {
        delayedSearch?.cancel()
        searchStarted = true
        transition(to: .loading)
        google.search(activeQuery)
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
        for result in results { pictures.prefetch(result.thumbnail) }
        if let first = results.first { prefetchOriginal(first) }
        if results.indices.contains(selection) {
            prefetchOriginal(results[selection])
            if !previewHasOpened { pictures.prefetchSource(for: results[selection]) }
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
        guard let url = pictures.preview(for: meme.id, thumbnail: meme.thumbnail)?.url ?? meme.original,
              prefetchedOriginals.insert(url).inserted else { return }
        pictures.prefetch(url)
    }

    private func transition(to state: State) {
        guard self.state != state else { return }
        self.state = state
        onStateChange?(state)
    }
}
