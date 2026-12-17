import SwiftUI

enum WindowStyle: String, CaseIterable {
    case paint = "Classic Paint"
    case wojak = "Wojak"

    static let preference = "pickerWindowStyle"
    static var saved: Self {
        UserDefaults.standard.string(forKey: preference).flatMap(Self.init(rawValue:)) ?? .paint
    }
}

// Keep the mouth wide enough for the existing picker. Only its height changes
// as each row arrives. Short screens use smaller caps to leave room for results.
struct MouthFrame: Equatable {
    var side: CGFloat
    var top: CGFloat
    var bottom: CGFloat
    static let plain = Self(side: 0, top: 0, bottom: 0)

    init(side: CGFloat, top: CGFloat, bottom: CGFloat) {
        self.side = side
        self.top = top
        self.bottom = bottom
    }

    init(screen: CGSize) {
        let scale = min(1, max(0.35, (screen.height - 370) / 390))
        side = min(100, max(24, (screen.width - 660) / 2)).rounded()
        top = (296 * scale).rounded()
        bottom = (94 * scale).rounded()
    }

    var padding: EdgeInsets { EdgeInsets(top: top, leading: side, bottom: bottom, trailing: side) }
}

struct WojakFace: View {
    let caps: MouthFrame
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bounce = false

    var body: some View {
        GeometryReader { geometry in
            Color.clear
                .keyframeAnimator(initialValue: CGFloat.zero, trigger: bounce) { _, drop in
                    WojakDrawing(caps: caps, jawOffset: drop * min(1, caps.bottom / 80))
                } keyframes: { _ in
                    MoveKeyframe(-18)
                    CubicKeyframe(9, duration: 0.10)
                    CubicKeyframe(-4, duration: 0.09)
                    CubicKeyframe(0, duration: 0.11)
                }
                .onChange(of: geometry.size.height) { old, new in
                    if !reduceMotion, old > 0, new - old > 36 { bounce.toggle() }
                }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// Only the lower edge moves. The search field and tiles stay under the pointer.
private struct WojakDrawing: View {
    let caps: MouthFrame
    let jawOffset: CGFloat
    private static let art = Bundle.main.url(forResource: "Wojak", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    // Clip to the outline of the supplied 600 x 800 drawing. Leave the
    // background transparent so the head floats over the desktop.
    private static let outline: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 306, y: 155))
        path.addLines([
            CGPoint(x: 360,y: 155), CGPoint(x: 388,y: 165), CGPoint(x: 434,y: 201),
            CGPoint(x: 461,y: 238), CGPoint(x: 467,y: 271), CGPoint(x: 466,y: 311),
            CGPoint(x: 484,y: 320), CGPoint(x: 475,y: 375), CGPoint(x: 477,y: 418),
            CGPoint(x: 472,y: 450), CGPoint(x: 477,y: 471), CGPoint(x: 502,y: 472),
            CGPoint(x: 502,y: 506), CGPoint(x: 490,y: 506), CGPoint(x: 495,y: 550),
            CGPoint(x: 472,y: 574), CGPoint(x: 481,y: 656), CGPoint(x: 476,y: 682),
            CGPoint(x: 446,y: 716), CGPoint(x: 423,y: 720), CGPoint(x: 405,y: 765),
            CGPoint(x: 381,y: 794), CGPoint(x: 352,y: 800), CGPoint(x: 242,y: 800),
            CGPoint(x: 220,y: 796), CGPoint(x: 191,y: 746), CGPoint(x: 143,y: 673),
            CGPoint(x: 131,y: 650), CGPoint(x: 136,y: 606), CGPoint(x: 124,y: 566),
            CGPoint(x: 92,y: 548), CGPoint(x: 92,y: 530), CGPoint(x: 111,y: 526),
            CGPoint(x: 113,y: 497), CGPoint(x: 136,y: 474), CGPoint(x: 137,y: 365),
            CGPoint(x: 128,y: 340), CGPoint(x: 130,y: 318), CGPoint(x: 136,y: 311),
            CGPoint(x: 134,y: 281), CGPoint(x: 143,y: 255), CGPoint(x: 176,y: 208),
            CGPoint(x: 217,y: 177), CGPoint(x: 244,y: 167)
        ])
        path.closeSubpath()
        return path
    }()

    var body: some View {
        Canvas { context, size in
            guard let art = Self.art else { return }
            let image = context.resolve(Image(nsImage: art).interpolation(.high))
            // Stretch the upper face evenly between the temples. Below the
            // nose, nine-slice the jaw with the seam inside the black mouth.
            let sy: [CGFloat] = [151, 479, 556, 639, 800]
            let chin = size.height + jawOffset
            let dy = [0, (caps.top * 328 / 405).rounded(), caps.top, chin - caps.bottom, min(chin, size.height)]
            for row in 0..<4 {
                let sx: [CGFloat] = row == 0 ? [92, 146, 461, 502] : [92, 228, 378, 502]
                let dx = row == 0
                    ? [0, (caps.side * 54 / 136).rounded(), size.width - (caps.side * 41 / 124).rounded(), size.width]
                    : [0, caps.side, size.width - caps.side, size.width]
                for col in 0..<3 {
                    let target = CGRect(x: dx[col], y: dy[row], width: dx[col+1] - dx[col],
                                        height: dy[row+1] - dy[row])
                    guard target.width > 0, target.height > 0 else { continue }
                    if row == 2 && col == 1 {
                        context.fill(Path(target), with: .color(.black))
                        continue
                    }
                    var slice = context
                    slice.clip(to: Path(target))
                    slice.translateBy(x: target.minX, y: target.minY)
                    slice.scaleBy(x: target.width / (sx[col+1] - sx[col]),
                                  y: target.height / (sy[row+1] - sy[row]))
                    slice.translateBy(x: -sx[col], y: -sy[row])
                    slice.clip(to: Self.outline)
                    slice.draw(image, in: CGRect(x: 0, y: 0, width: 600, height: 800))
                }
            }
        }
    }
}

@MainActor
final class PickerAppearance: ObservableObject {
    @Published var caps = MouthFrame.plain
    @Published var preview: Meme?
}

struct StyleSettings: View {
    @State var selection: WindowStyle
    let onSelect: (WindowStyle) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Window style").font(.system(size: 16, weight: .bold, design: .monospaced))
            HStack(spacing: 14) {
                ForEach(WindowStyle.allCases, id: \.self) { style in
                    let selected = selection == style
                    Button {
                        selection = style
                        onSelect(style)
                    } label: {
                        VStack(spacing: 0) {
                            sample(style).frame(width: 174, height: 110)
                            HStack {
                                Text(style.rawValue)
                                Spacer()
                                if selected { Image(systemName: "checkmark") }
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(selected ? Color.black : .white)
                            .foregroundStyle(selected ? Color.white : .black)
                        }
                        .background(.white)
                        .border(.black, width: selected ? 3 : 1)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Text(selection == .wojak ? "Drag his forehead to move the window." : "Drag the title bar to move the window.")
                .font(.system(size: 12, design: .monospaced))
        }
        .font(.system(size: 13, weight: .bold, design: .monospaced))
        .foregroundStyle(.black)
        .padding(20)
        .background(.white)
    }

    @ViewBuilder private func sample(_ style: WindowStyle) -> some View {
        let query = HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
            Text("meme")
            Spacer()
        }
        .font(.system(size: 10, weight: .bold, design: .monospaced))
        .padding(.horizontal, 6)
        .frame(height: 18)
        .foregroundStyle(style == .wojak ? Color.white : .black)

        if style == .wojak {
            WojakFace(caps: MouthFrame(side: 19, top: 54, bottom: 18))
                .frame(width: 152, height: 96)
                .overlay { query.frame(width: 108).offset(y: 18) }
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    Image(systemName: "pencil")
                    VStack(spacing: 1) {
                        ForEach(0..<3, id: \.self) { _ in Color.black.frame(height: 1) }
                    }
                    Image(systemName: "xmark.square")
                }
                .font(.system(size: 10)).padding(4).border(.black)
                query.padding(.vertical, 3)
            }
            .frame(width: 142)
            .background(.white)
            .border(.black, width: 2)
            .background { Color.black.offset(x: 3, y: 3) }
        }
    }
}

// Screen coordinates survive moving the picker between displays and closing
// the Space preview. If Return beats the first grid layout, use the mouth.
@MainActor
struct MouthFlight {
    let face: CGRect
    let caps: MouthFrame
    let source: CGRect
    var mouth: CGRect {
        CGRect(x: face.minX + caps.side, y: face.minY + caps.bottom,
               width: face.width - 2 * caps.side, height: face.height - caps.top - caps.bottom)
    }

    init?(panel: NSWindow, appearance: PickerAppearance, meme: Meme?) {
        guard appearance.caps != .plain, panel.isVisible,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return nil }
        face = panel.frame
        caps = appearance.caps
        func tile(in view: NSView) -> CGRect? {
            if let drag = view as? MemeDrag.DragView, let meme, drag.card?.meme.id == meme.id {
                let pad: CGFloat = appearance.preview == nil ? 4 : 8
                let rect = drag.bounds.insetBy(dx: pad, dy: pad)
                if !rect.isEmpty { return panel.convertToScreen(drag.convert(rect, to: nil)) }
            }
            for child in view.subviews {
                if let rect = tile(in: child) { return rect }
            }
            return nil
        }
        source = panel.contentView.flatMap(tile) ?? .zero
    }
}

// Animate the media layer once, leaving the close button and status text still.
// The last frame is the unmodified, aspect-fitted layout.
@MainActor
enum FullScreenZoom {
    static func play(on view: NSView) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let layer = view.layer, !layer.bounds.isEmpty else { return }
        if let window = view.window as? OverlayWindow, let flight = window.mouthFlight {
            // During the first layout pass AppKit can still be attaching the
            // image layer. Wait for its parent before converting screen points.
            guard let parent = layer.superlayer else {
                DispatchQueue.main.async { [weak view, weak window] in
                    guard let view, let window, view.window === window,
                          view.layer?.superlayer != nil else { return }
                    play(on: view)
                }
                return
            }
            window.mouthFlight = nil
            fly(flight, in: window, view: view, layer: layer, parent: parent)
            return
        }
        // AppKit layers can have a corner anchor. Scale around the center
        // without changing that anchor or interfering with Auto Layout.
        let x = layer.bounds.width * (0.5 - layer.anchorPoint.x)
        let y = layer.bounds.height * (0.5 - layer.anchorPoint.y)
        let zoom = CAKeyframeAnimation(keyPath: "transform")
        zoom.values = [CGFloat(0.14), 1.12, 1].map { scale in
            var t = CATransform3DMakeScale(scale, scale, 1)
            t.m41 = x * (1 - scale)
            t.m42 = y * (1 - scale)
            return NSValue(caTransform3D: t)
        }
        zoom.keyTimes = [0, 0.55, 1]
        zoom.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.2, 0.03, 0.32, 1),
                                CAMediaTimingFunction(name: .easeOut)]
        zoom.duration = 0.23
        layer.add(zoom, forKey: "fullScreenZoom")
    }

    private static func fly(_ flight: MouthFlight, in window: NSWindow, view: NSView,
                            layer: CALayer, parent: CALayer) {
        // Use the very same nine-slice face, with an empty mouth behind the
        // live media. No screenshot, duplicated tiles or second image load.
        let size = flight.face.size
        let renderer = ImageRenderer(content: WojakDrawing(caps: flight.caps, jawOffset: 0)
            .frame(width: size.width, height: size.height))
        renderer.scale = window.backingScaleFactor
        func local(_ rect: CGRect) -> CGRect {
            layer.convert(view.convert(window.convertFromScreen(rect), from: nil), to: parent)
        }
        let face = local(flight.face)
        let mouth = local(flight.mouth)
        let source = flight.source.isEmpty ? mouth : local(flight.source)
        let destination = layer.convert(layer.bounds, to: parent)
        let center = CGPoint(x: destination.midX, y: destination.midY)
        let head = CALayer()
        head.contents = renderer.cgImage
        head.bounds = CGRect(origin: .zero, size: face.size)
        head.anchorPoint = CGPoint(x: (mouth.midX - face.minX) / face.width,
                                   y: (mouth.midY - face.minY) / face.height)
        head.position = CGPoint(x: mouth.midX, y: mouth.midY)
        let fill = 1.2 * max(window.frame.width / mouth.width, window.frame.height / mouth.height)
        let rush = CAMediaTimingFunction(controlPoints: 0.42, 0, 0.38, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        parent.insertSublayer(head, below: layer)
        CATransaction.setCompletionBlock { head.removeFromSuperlayer() }
        let pan = CABasicAnimation(keyPath: "position")
        pan.fromValue = head.position
        pan.toValue = center
        let push = CABasicAnimation(keyPath: "transform")
        push.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        push.toValue = NSValue(caTransform3D: CATransform3DMakeScale(fill, fill, 1))
        let camera = CAAnimationGroup()
        camera.animations = [pan, push]
        camera.duration = 0.30
        camera.timingFunction = rush
        camera.isRemovedOnCompletion = false
        camera.fillMode = .forwards
        head.add(camera, forKey: "mouthZoom")

        // Fit the first frame exactly inside the selected tile. Animate the
        // actual image view so an arriving original or a GIF stays live.
        let image = view as? NSImageView
        let natural = image?.image?.size ?? destination.size
        let startFit = min(source.width / natural.width, source.height / natural.height)
        var endFit = min(destination.width / natural.width, destination.height / natural.height)
        if image?.imageScaling == .scaleProportionallyDown { endFit = min(1, endFit) }
        let initial = min(startFit / endFit, 1)
        let dx = source.midX - center.x
        let dy = source.midY - center.y
        func pose(_ scale: CGFloat, _ offset: CGFloat) -> NSValue {
            var t = CATransform3DMakeScale(scale, scale, 1)
            t.m41 = (center.x - layer.position.x) * (1 - scale) + dx * offset
            t.m42 = (center.y - layer.position.y) * (1 - scale) + dy * offset
            return NSValue(caTransform3D: t)
        }
        let flightPath = CAKeyframeAnimation(keyPath: "transform")
        flightPath.values = [pose(initial, 1), pose(1.08, 0), pose(1, 0)]
        flightPath.keyTimes = [0, 0.7, 1]
        flightPath.timingFunctions = [rush, CAMediaTimingFunction(name: .easeOut)]
        flightPath.duration = 0.36
        layer.add(flightPath, forKey: "mouthFlight")
        CATransaction.commit()
    }
}

final class ZoomImageView: NSImageView {
    private var entered = false

    override var image: NSImage? {
        didSet { if !entered { needsLayout = true } }
    }

    override func layout() {
        super.layout()
        guard !entered, window != nil, image != nil, !bounds.isEmpty else { return }
        entered = true
        FullScreenZoom.play(on: self)
    }
}
