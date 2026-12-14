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
        case .google: return min(570, screen * 0.77)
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
                                             width: step, height: step)), with: .color(.black))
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

struct SearchView: View {
    @ObservedObject var model: SearchModel

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            searchBar
            switch model.state {
            case .idle: EmptyView()
            case .loading:
                statusRow(model.openFirstWhenReady ? "Opening first result…" : "Searching Google Images…")
            case .error(let message): statusRow(message)
            case .results: resultGrid
            case .google(let message):
                statusRow(message)
                GoogleWebView(webView: model.google.webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .font(.system(size: 12, weight: .medium, design: .monospaced))
        .foregroundStyle(.black)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(PickerLayout.border)
        .background(.white)
        .overlay { Rectangle().strokeBorder(.black, lineWidth: PickerLayout.border).allowsHitTesting(false) }
        .background { Color.black.offset(x: PickerLayout.shadow, y: PickerLayout.shadow) }
        .padding([.bottom, .trailing], PickerLayout.shadow)
        .preferredColorScheme(.light)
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
            Button { model.onDismiss?() } label: {
                Pixels.cross.frame(width: 20, height: 20)
                    .border(.black, width: 1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close search")
        }
        .padding(.horizontal, 6)
        .frame(height: PickerLayout.title)
        .overlay(alignment: .bottom) { Color.black.frame(height: 1) }
    }

    private var searchBar: some View {
        HStack(spacing: 13) {
            Pixels.lens
            QueryInput(model: model).frame(height: 29)
            if !model.hasTypedQuery {
                Text("Google Images").fixedSize()
            } else {
                Button {
                    model.reset()
                    model.focusRequest += 1
                } label: {
                    Pixels.erase.frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: PickerLayout.input)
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
            HStack(spacing: 16) {
                Text("Google Images")
                Spacer()
                Text("↑↓ Select")
                Text("↵ Open")
                Text("Drag to copy")
                Text("Esc Close")
            }
            .padding(.horizontal, 13)
            .frame(height: PickerLayout.footer)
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

    private var pictures: PictureStore { model.pictures }

    private var selectionFrame: some View {
        ZStack {
            Rectangle().strokeBorder(.black, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            ForEach([0, 1, 2, 3, 5, 6, 7, 8], id: \.self) { index in
                let x: [HorizontalAlignment] = [.leading, .center, .trailing]
                let y: [VerticalAlignment] = [.top, .center, .bottom]
                Color.black.frame(width: 6, height: 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: Alignment(horizontal: x[index % 3], vertical: y[index / 3]))
                    .padding(-2)
            }
        }
    }

    var body: some View {
        Color.white
            .frame(height: PickerLayout.tile)
            .overlay {
                if let image {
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
                    Text("\(Int(size.width)) × \(Int(size.height))")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.black).padding(4)
                }
            }
            .overlay { MemeDrag(model: model, meme: meme, image: image) }
            .onHover { hovered = $0 }
            .task(id: hovered) {
                guard hovered else { return }
                try? await Task.sleep(for: .milliseconds(80))
                if !Task.isCancelled { model.prepareDrag(meme) }
            }
            .task(id: meme) {
                image = pictures.bestImage(for: meme)
                if image == nil {
                    let thumbnail = await pictures.load(meme.thumbnail)
                    guard !Task.isCancelled else { return }
                    image = pictures.bestImage(for: meme) ?? thumbnail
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

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .monospacedSystemFont(ofSize: 22, weight: .medium)
        field.textColor = .black
        field.lineBreakMode = .byClipping
        field.cell?.usesSingleLineMode = true
        field.setAccessibilityLabel("Search Google Images")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        if field.stringValue != model.query, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = model.query
        }
        guard context.coordinator.focusRequest != model.focusRequest else { return }
        context.coordinator.focusRequest = model.focusRequest
        DispatchQueue.main.async { [weak field] in
            guard let field, let window = field.window, window.isKeyWindow else { return }
            window.makeFirstResponder(field)
            let caret = SearchModel.seed == field.stringValue ? 0 : field.stringValue.utf16.count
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
