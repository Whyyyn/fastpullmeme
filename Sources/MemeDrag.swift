import AppKit
import SwiftUI

// A single item supports both file drop targets and image-only editors.
enum MemeExport {
    // Share the rendition directly, without writing GIPHY content to disk.
    static func gif(_ frame: GiphyPlayback.Frame, url: URL) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setData(frame.data, forType: NSPasteboard.PasteboardType("com.compuserve.gif"))
        item.setString(url.absoluteString, forType: .URL)
        return item
    }

    static func item(for image: NSImage) -> NSPasteboardItem? {
        guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let png = NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:])
        else { return nil }
        let item = NSPasteboardItem()
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("FastPull-\(UUID().uuidString).png")
        do {
            try png.write(to: file, options: .withoutOverwriting)
            item.setString(file.absoluteString, forType: .fileURL)
            // Give asynchronous importers time to copy the file.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3600) {
                try? FileManager.default.removeItem(at: file)
            }
        } catch {
            // The raw PNG representation still works without a temporary file.
        }
        item.setData(png, forType: .png)
        return item
    }
}

struct MemeDrag: NSViewRepresentable {
    let model: SearchModel
    let meme: Meme
    let image: NSImage?

    func makeNSView(context: Context) -> DragView { DragView() }

    func updateNSView(_ view: DragView, context: Context) {
        view.card = self
        view.toolTip = meme.label
    }

    final class DragView: NSView, NSDraggingSource {
        var card: MemeDrag?
        private var start: NSPoint?
        private var dragModel: SearchModel?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
            if let card { card.model.prepareDrag(card.meme) }
        }

        override func mouseUp(with event: NSEvent) {
            defer { start = nil }
            guard start != nil, let card, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            card.model.open(card.meme)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, let card else { return }
            let point = event.locationInWindow
            guard hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
            self.start = nil
            let image: NSImage
            let writer: NSPasteboardItem
            if let gif = card.model.gifs[card.meme.id] {
                guard let frame = gif.current else { return }
                image = frame.image
                writer = MemeExport.gif(frame, url: card.meme.original ?? card.meme.thumbnail)
            } else {
                guard let best = card.model.pictures.bestImage(for: card.meme) ?? card.image,
                      let png = MemeExport.item(for: best) else { return }
                image = best
                writer = png
            }
            let item = NSDraggingItem(pasteboardWriter: writer)
            let size = image.pixelSize
            let scale = min(146 / size.width, 96 / size.height)
            let center = convert(point, from: nil)
            let frame = NSRect(x: center.x - size.width * scale / 2, y: center.y - size.height * scale / 2,
                               width: size.width * scale, height: size.height * scale)
            item.setDraggingFrame(frame, contents: image)
            dragModel = card.model
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }

        func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
            dragModel?.changeDragState(.dragging)
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            dragModel?.changeDragState(operation.isEmpty ? .cancelled : .copied)
            dragModel = nil
        }
    }
}
