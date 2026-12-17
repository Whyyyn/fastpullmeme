import SwiftUI
import WebKit

struct GiphyMark: View {
    private static let mark = Bundle.main.url(forResource: "PoweredByGIPHY", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        Group {
            if let mark = Self.mark {
                Image(nsImage: mark).resizable().scaledToFit()
            } else {
                Text("Powered by GIPHY").foregroundStyle(.black)
            }
        }
        .frame(width: 136, height: 29)
        .background(.white)
        .accessibilityLabel("Powered by GIPHY")
    }
}

struct GIFView: NSViewRepresentable {
    let image: NSImage
    var enlarge = true
    var fullScreen = false

    func makeNSView(context: Context) -> NSImageView {
        let view = fullScreen ? ZoomImageView() : NSImageView()
        if fullScreen { view.wantsLayer = true }
        view.animates = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        view.imageScaling = enlarge ? .scaleProportionallyUpOrDown : .scaleProportionallyDown
        if view.image !== image { view.image = image }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSImageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    static func dismantleNSView(_ view: NSImageView, coordinator: Void) { view.image = nil }
}

struct GiphyTile: View {
    @ObservedObject var gif: GiphyPlayback
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let frame = gif.current {
                GIFView(image: frame.image).padding(4)
            } else {
                Text(gif.failed ? "GIF unavailable" : "…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text(gif.hit.credit)
                .lineLimit(1)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 4).padding(.vertical, 2)
                .background(.black).padding(4)
        }
    }
}

struct GiphyPreview: View {
    @ObservedObject var gif: GiphyPlayback
    let close: () -> Void

    var body: some View {
        ZStack {
            Color.black
            if let frame = gif.current {
                GIFView(image: frame.image, enlarge: gif.enlarged, fullScreen: true)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 44)
                    .accessibilityLabel(gif.hit.meme.label)
            } else {
                Text(gif.failed ? "Couldn’t load this GIF" : "Loading GIF…").foregroundStyle(.white)
            }
        }
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 0) {
                GiphyMark()
                Text(gif.hit.credit).lineLimit(1)
                    .foregroundStyle(.white).padding(.horizontal, 8)
            }
            .background(.black).padding(8)
        }
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
                Text(" Esc ").foregroundStyle(.black).background(.white)
            }
            .buttonStyle(.plain).padding(12)
        }
        .font(.system(size: 13, weight: .bold, design: .monospaced))
    }
}

// Without an API key the user can browse GIPHY directly in an isolated web view.
// The app doesn't extract results from the web page.
struct GiphyBrowser: NSViewRepresentable {
    let url: URL
    @Binding var failed: Bool
    @Binding var loading: Bool
    var onSelect: ((URL) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(failed: $failed, loading: $loading) }
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        let web = WKWebView(frame: .zero, configuration: config)
        context.coordinator.zoomOnLoad = onSelect == nil
        web.navigationDelegate = context.coordinator
        if let onSelect {
            context.coordinator.navigation = web.observe(\.url, options: [.new]) { [weak web] _, change in
                guard let url = change.newValue ?? nil, let player = GiphyClient.playerURL(for: url) else { return }
                Task { @MainActor in
                    guard let web, web.window?.isVisible == true, web.url == url else { return }
                    onSelect(player)
                }
            }
        }
        web.load(URLRequest(url: url, timeoutInterval: 15))
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {}
    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.navigation = nil
        web.navigationDelegate = nil
        web.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var zoomOnLoad = false
        var navigation: NSKeyValueObservation?
        @Binding var failed: Bool
        @Binding var loading: Bool
        init(failed: Binding<Bool>, loading: Binding<Bool>) {
            _failed = failed
            _loading = loading
        }

        func webView(_ web: WKWebView, didCommit navigation: WKNavigation!) {
            loading = false
            if zoomOnLoad {
                zoomOnLoad = false
                FullScreenZoom.play(on: web)
            }
        }

        func webView(_ web: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
                failed = true
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard action.targetFrame?.isMainFrame != false else { decisionHandler(.allow); return }
            guard let url = action.request.url, url.scheme == "https", let host = url.host,
                  host == "giphy.com" || host.hasSuffix(".giphy.com") else {
                decisionHandler(.cancel)
                return
            }
            if action.targetFrame == nil { web.load(action.request) }
            decisionHandler(action.targetFrame == nil ? .cancel : .allow)
        }

        func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { failed = true }
        }

        func webView(_ web: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { failed = true }
        }
    }
}

struct GiphyWebPanel: View {
    let url: URL
    let settings: () -> Void
    let onSelect: (URL) -> Void
    @State private var failed = false
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(loading && !failed ? "Loading GIPHY…" : "GIPHY web")
                Spacer()
                Button("Enable native GIFs…", action: settings)
                Button("Open in browser ↗") { NSWorkspace.shared.open(url) }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .frame(height: PickerLayout.footer)
            .overlay(alignment: .top) { Color.black.frame(height: 1) }
            if failed {
                Button("Couldn’t load GIPHY. Retry") { loading = true; failed = false }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GiphyBrowser(url: url, failed: $failed, loading: $loading, onSelect: onSelect)
            }
        }
    }
}

struct GiphyPlayer: View {
    let url: URL
    let close: () -> Void
    @State private var failed = false
    @State private var loading = true

    var body: some View {
        ZStack {
            Color.black
            if failed {
                Button("Couldn’t load the GIF. Retry") { loading = true; failed = false }
            } else {
                GiphyBrowser(url: url, failed: $failed, loading: $loading)
                if loading {
                    Text("Loading GIF…").foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
                Text(" Esc ").font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(.black).background(.white)
            }
            .buttonStyle(.plain).padding(28)
        }
    }
}
