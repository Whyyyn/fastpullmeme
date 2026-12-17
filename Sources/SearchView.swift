import AppKit
import SwiftUI
import WebKit

// The border and hard shadow are part of the window, including in the idle state.
enum PickerLayout {
    static let title: CGFloat = 30
    static let input: CGFloat = 60
    static let footer: CGFloat = 36
    static let tile: CGFloat = 118
    static let gap: CGFloat = 10
    static let shadow: CGFloat = 4
    static let border: CGFloat = 2
    static var base: CGFloat { title + input + 2 * border + shadow }

    static func height(for state: SearchModel.State, count: Int, screen: CGFloat) -> CGFloat {
        switch state {
        case .idle: return base
        case .error, .loading: return base + footer
        case .google, .web: return min(570, screen * 0.77)
        case .results: return base + CGFloat((count + 2) / 3) * (tile + gap) + footer
        }
    }
}

private struct Pixels: View {
    let rows: [String]
    var step: CGFloat = 2

    var body: some View {
        Canvas { context, _ in
            for (y, row) in rows.enumerated() {
                for (x, pixel) in row.enumerated() where pixel == "#" {
                    context.fill(Path(CGRect(x: CGFloat(x) * step, y: CGFloat(y) * step,
                                             width: step, height: step)), with: .foreground)
                }
            }
        }
        .frame(width: CGFloat(rows.first?.count ?? 0) * step, height: CGFloat(rows.count) * step)
        .accessibilityHidden(true)
    }

    static let pencil = Pixels(rows: [
        ".......##.", "......#.##", ".....#.#.#", "....#.#.#.", "...#...#..",
        "..#...#...", ".#...#....", ".##.#.....", "#.##......", "###......."
    ])
    static let lens = Pixels(rows: [
        "...####.....", "..######....", ".##....##...", "##......##..",
        "##......##..", "##......##..", "##......##..", ".##....##...",
        "..#######...", "...#######..", "........###.", ".........###"
    ])
    static let cross = Pixels(rows: ["#....#", ".#..#.", "..##..", "..##..", ".#..#.", "#....#"])
    static let erase = Pixels(rows: [
        "...#########", "..#........#", ".#...#..#..#", "#.....##...#",
        "#.....##...#", ".#...#..#..#", "..#........#", "...#########"
    ])
}

// The title strip or forehead moves the window. Result cards own their own file drags.
private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}

    final class Handle: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

struct SearchView: View {
    @ObservedObject var model: SearchModel
    @ObservedObject var appearance: PickerAppearance
    private var hasFace: Bool { appearance.caps != .plain }

    var body: some View {
        Group {
            if hasFace {
                let caps = appearance.caps
                Group {
                    if let meme = appearance.preview {
                        QuickMemePreview(model: model, result: meme, inMouth: true)
                    } else {
                        picker
                    }
                }
                .background(.black)
                .padding(caps.padding)
                .background { WojakFace(caps: caps) }
                .overlay(alignment: .top) {
                    WindowDragArea().frame(maxWidth: .infinity).frame(height: caps.top)
                }
            } else {
                picker
                    .padding(PickerLayout.border)
                    .background(.white)
                    .overlay { Rectangle().strokeBorder(.black, lineWidth: PickerLayout.border).allowsHitTesting(false) }
                    .background { Color.black.offset(x: PickerLayout.shadow, y: PickerLayout.shadow) }
                    .padding([.bottom, .trailing], PickerLayout.shadow)
            }
        }
        .font(.system(size: 12, weight: .medium, design: .monospaced))
        .foregroundStyle(hasFace ? Color.white : .black)
        .preferredColorScheme(hasFace ? .dark : .light)
    }

    private var picker: some View {
        VStack(spacing: 0) {
            if !hasFace { titleBar }
            searchBar
            switch model.state {
            case .idle: EmptyView()
            case .loading:
                statusRow(model.openFirstWhenReady ? "Opening first result…" : "Searching \(model.provider.rawValue)…")
            case .error(let message):
                if model.provider == .giphy {
                    HStack {
                        Text(message).lineLimit(1)
                        Spacer()
                        Button("Web search") { model.updateGiphyKey(nil) }
                        Button("Key…") { model.onGiphySettings?() }
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12).frame(height: PickerLayout.footer)
                } else { statusRow(message) }
            case .web(let url):
                GiphyWebPanel(url: url, settings: { model.onGiphySettings?() },
                              onSelect: { model.onWebGIF?($0) }).id(url)
            case .results: resultGrid
            case .google(let message):
                statusRow(message)
                GoogleWebView(webView: model.google.webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var lines: some View {
        VStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { _ in Color.black.frame(height: 1) }
        }
    }

    private var titleBar: some View {
        HStack(spacing: 10) {
            Pixels.pencil
            lines
            Text("FastPull Meme")
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .fixedSize()
            lines
            closeButton
        }
        .padding(.horizontal, 6)
        .frame(height: PickerLayout.title)
        .overlay { WindowDragArea().padding(.trailing, 32) }
        .overlay(alignment: .bottom) { Color.black.frame(height: 1) }
    }

    private var closeButton: some View {
        Button { model.onDismiss?() } label: {
            Pixels.cross.frame(width: 20, height: 20)
                .border(.foreground, width: 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close search")
    }

    private var searchBar: some View {
        HStack(spacing: 13) {
            Pixels.lens
            QueryInput(model: model, inMouth: hasFace).frame(height: 29)
            if model.hasTypedQuery {
                Button {
                    model.reset()
                    model.focusRequest += 1
                } label: {
                    Pixels.erase.frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
            HStack(spacing: 0) {
                providerButton(.google, shortcut: "⌘1")
                providerButton(.giphy, shortcut: "⌘2")
            }
            .fixedSize().border(.foreground, width: hasFace ? 0 : 1)
            if hasFace { closeButton }
        }
        .padding(.horizontal, 16)
        .frame(height: PickerLayout.input)
    }

    private func providerButton(_ provider: SearchModel.Provider, shortcut: String) -> some View {
        let active = model.provider == provider
        return Button { model.switchTo(provider) } label: {
            Text(provider.rawValue).bold()
                .foregroundStyle(hasFace || active ? Color.white : .black)
                .padding(.horizontal, 10).frame(height: 26)
                .background(hasFace ? Color.clear : (active ? .black : .white))
                .overlay(alignment: .bottom) {
                    if hasFace && active { Color.white.frame(height: 2).padding(.horizontal, 9) }
                }
        }
        .buttonStyle(.plain)
        .help("Search " + provider.rawValue + "  " + shortcut)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func statusRow(_ message: String) -> some View {
        Text(message)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: PickerLayout.footer)
            .overlay(alignment: .top) { Color.black.frame(height: 1) }
    }

    private var resultGrid: some View {
        VStack(spacing: 0) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: PickerLayout.gap), count: 3),
                      spacing: PickerLayout.gap) {
                ForEach(Array(model.results.enumerated()), id: \.element.id) { index, meme in
                    MemeCard(meme: meme, model: model, selected: model.selection == index)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, PickerLayout.gap)
            HStack(spacing: hasFace ? 12 : 16) {
                if model.provider == .giphy { GiphyMark() } else { Text("Google Images") }
                Spacer()
                Text("↑↓ Select")
                Text("Space Preview")
                Text("↵ Open")
                Text("Drag to copy")
                Text("Esc Close")
            }
            .padding(.horizontal, 13)
            .frame(height: PickerLayout.footer)
            .lineLimit(1).minimumScaleFactor(0.75)
            .overlay(alignment: .top) { Color.black.frame(height: 1) }
        }
    }
}

private struct MemeCard: View {
    let meme: Meme
    let model: SearchModel
    let selected: Bool
    @State private var image: NSImage?
    @State private var hovered = false
    @State private var resolving = false

    private var pictures: PictureStore { model.pictures }

    private var selectionFrame: some View {
        ZStack {
            Rectangle().strokeBorder(.foreground, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            ForEach([0, 1, 2, 3, 5, 6, 7, 8], id: \.self) { index in
                let x: [HorizontalAlignment] = [.leading, .center, .trailing]
                let y: [VerticalAlignment] = [.top, .center, .bottom]
                Rectangle().fill(.foreground).frame(width: 6, height: 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: Alignment(horizontal: x[index % 3], vertical: y[index / 3]))
                    .padding(-2)
            }
        }
    }

    var body: some View {
        Color.clear
            .frame(height: PickerLayout.tile)
            .overlay {
                if let gif = model.gifs[meme.id] {
                    GiphyTile(gif: gif)
                } else if let image {
                    Image(nsImage: image).resizable().scaledToFit().padding(4)
                } else {
                    Text("…").font(.system(size: 18, design: .monospaced))
                }
            }
            .overlay {
                if selected { selectionFrame }
                else { Rectangle().strokeBorder(.black, lineWidth: hovered ? 2 : 1) }
            }
            .overlay(alignment: .bottomLeading) {
                if hovered, let size = image?.pixelSize {
                    Text("\(Int(size.width)) × \(Int(size.height))" + (resolving ? "  Loading…" : ""))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.black).padding(4)
                }
            }
            .overlay { MemeDrag(model: model, meme: meme, image: image) }
            .onHover { inside in
                hovered = inside
                if inside, let index = model.results.firstIndex(where: { $0.id == meme.id }) {
                    model.hoveredID = meme.id
                    model.selection = index
                } else if !inside && model.hoveredID == meme.id { model.hoveredID = nil }
            }
            .task(id: hovered) {
                guard hovered else { return }
                try? await Task.sleep(for: .milliseconds(80))
                if !Task.isCancelled {
                    model.prepareDrag(meme)
                    resolving = pictures.isResolving(meme)
                }
            }
            .task(id: meme) {
                guard model.provider == .google else { return }
                if hovered { model.prepareDrag(meme) }
                image = pictures.bestImage(for: meme)
                if image == nil {
                    let thumbnail = await pictures.load(meme.thumbnail)
                    guard !Task.isCancelled else { return }
                    image = pictures.bestImage(for: meme) ?? thumbnail
                }
            }
            .onReceive(pictures.lookupChanged) { url in
                if hovered && (url == meme.thumbnail || url == meme.original ||
                    url == pictures.preview(for: meme.id, thumbnail: meme.thumbnail)?.url) {
                    resolving = pictures.isResolving(meme)
                }
            }
            .onReceive(pictures.imageReady) { url in
                let preview = pictures.preview(for: meme.id, thumbnail: meme.thumbnail)
                if url == meme.thumbnail || url == meme.original || url == preview?.url {
                    image = pictures.bestImage(for: meme) ?? image
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(meme.label)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Click for full screen or drag to copy the image")
            .accessibilityAction { model.open(meme) }
    }
}

private struct GoogleWebView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Void) {
        nsView.frame.size = NSSize(width: 900, height: 680)
    }
}

private struct QueryInput: NSViewRepresentable {
    @ObservedObject var model: SearchModel
    let inMouth: Bool

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .monospacedSystemFont(ofSize: 22, weight: .medium)
        field.appearance = NSAppearance(named: inMouth ? .darkAqua : .aqua)
        field.textColor = inMouth ? .white : .black
        field.lineBreakMode = .byClipping
        field.cell?.usesSingleLineMode = true
        field.setAccessibilityLabel("Search Google Images")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        field.placeholderString = model.provider == .giphy ? "Search GIFs" : nil
        field.setAccessibilityLabel("Search " + model.provider.rawValue)
        if field.stringValue != model.query, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = model.query
        }
        guard context.coordinator.focusRequest != model.focusRequest else { return }
        context.coordinator.focusRequest = model.focusRequest
        DispatchQueue.main.async { [weak field] in
            guard let field, let window = field.window, window.isKeyWindow else { return }
            window.makeFirstResponder(field)
            (field.currentEditor() as? NSTextView)?.insertionPointColor = inMouth ? .white : .controlAccentColor
            let suffix = model.provider == .google && field.stringValue.hasSuffix(SearchModel.seed)
            let caret = field.stringValue.utf16.count - (suffix ? SearchModel.seed.utf16.count : 0)
            field.currentEditor()?.selectedRange = NSRange(location: caret, length: 0)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        private let model: SearchModel
        var focusRequest = 0

        init(model: SearchModel) { self.model = model }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField,
                  (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            model.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else { return false }
            model.submit()
            return true
        }
    }
}

struct QuickMemePreview: View {
    @ObservedObject var model: SearchModel
    let result: Meme
    var inMouth = false
    @State private var image: NSImage?
    @State private var resolving = false

    private var meme: Meme {
        model.results.first { $0.id == result.id && $0.thumbnail == result.thumbnail } ?? result
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Preview   ·   Space close   ·   Enter full screen   ·   Drag to copy")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .frame(maxWidth: .infinity).padding(10)
                .overlay { WindowDragArea() }
            ZStack {
                Color.clear
                if let gif = model.gifs[meme.id] { GiphyTile(gif: gif) }
                else if let image { Image(nsImage: image).resizable().scaledToFit().padding(8) }
                else { Text("Loading…") }
                MemeDrag(model: model, meme: meme, image: image)
            }
            if let size = image?.pixelSize {
                Text("\(Int(size.width)) × \(Int(size.height))" + (resolving ? "  Loading…" : ""))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .padding(.bottom, 9)
            }
        }
        .background(inMouth ? Color.black : .white)
        .foregroundStyle(inMouth ? Color.white : .black)
        .overlay { Rectangle().strokeBorder(.black, lineWidth: 2).allowsHitTesting(false) }
        .task(id: meme) {
            guard model.provider == .google else { return }
            resolving = model.pictures.isResolving(meme)
            image = model.pictures.bestImage(for: meme)
            if image == nil {
                let thumbnail = await model.pictures.load(meme.thumbnail)
                guard !Task.isCancelled else { return }
                image = model.pictures.bestImage(for: meme) ?? thumbnail
            }
        }
        .onReceive(model.pictures.lookupChanged) { _ in resolving = model.pictures.isResolving(meme) }
        .onReceive(model.pictures.imageReady) { _ in image = model.pictures.bestImage(for: meme) ?? image }
    }
}
