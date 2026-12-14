import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

@main
struct FastPullMain {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = FastPullApp()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }
}

private final class OverlayWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
private final class GlobalShortcut {
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
    }

    func register() -> OSStatus {
        var descriptor = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                       eventKind: UInt32(kEventHotKeyPressed))
        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(), { _, _, context in
                guard let context else { return OSStatus(eventNotHandledErr) }
                let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
                DispatchQueue.main.async { shortcut.action() }
                return noErr
            }, 1, &descriptor, Unmanaged.passUnretained(self).toOpaque(), &handler
        )
        guard handlerStatus == noErr else { return handlerStatus }
        let hotKey = EventHotKeyID(signature: 0x46504D4D, id: 1)
        return RegisterEventHotKey(UInt32(kVK_ANSI_M), UInt32(controlKey | optionKey), hotKey,
                                   GetApplicationEventTarget(), 0, &registration)
    }

    func unregister() {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
        registration = nil
        handler = nil
    }
}

@MainActor
private final class FastPullApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let model = SearchModel()
    private var panel: OverlayWindow!
    private var preview: OverlayWindow?
    private var statusItem: NSStatusItem!
    private var keyEvents: Any?
    private var searchScreen: NSScreen?
    private var shortcut: GlobalShortcut?
    private var shortcutAvailable = false
    private var loginItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        makePanel()
        makeStatusMenu()
        model.google.warm()

        model.onDismiss = { [weak self] in self?.dismiss() }
        model.onDragChange = { [weak self] state in
            guard let self else { return }
            // Let the user drop into the window directly behind the picker.
            if state == .copied { self.dismiss() }
            self.panel.ignoresMouseEvents = state == .dragging
            self.panel.alphaValue = state == .dragging ? 0 : 1
            if state == .cancelled, self.panel.isVisible { self.panel.makeKey() }
        }
        model.onEnrichedResults = { [weak self] results in
            (self?.preview?.contentView as? MemePreview)?.updateOriginal(from: results)
        }
        model.onStateChange = { [weak self] _ in self?.resizePanel() }
        model.onOpen = { [weak self] meme, fitToScreen in
            self?.openPreview(meme, fitToScreen: fitToScreen)
        }

        shortcut = GlobalShortcut { [weak self] in self?.toggle() }
        shortcutAvailable = shortcut?.register() == noErr
        if !shortcutAvailable {
            statusItem.button?.toolTip = "FastPull Meme · ⌃⌥M unavailable"
        }
        keyEvents = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKey(event)
        }

        if !UserDefaults.standard.bool(forKey: "hasLaunched") {
            UserDefaults.standard.set(true, forKey: "hasLaunched")
            showSearch()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyEvents { NSEvent.removeMonitor(keyEvents) }
        shortcut?.unregister()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showSearch() }
        return false
    }

    private var overlayBehavior: NSWindow.CollectionBehavior {
        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        if #available(macOS 15.0, *) { behavior.insert(.canJoinAllApplications) }
        return behavior
    }

    private func makePanel() {
        panel = OverlayWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: PickerLayout.base),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.collectionBehavior = overlayBehavior
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.title = "FastPull Meme"
        panel.contentView = NSHostingView(rootView: SearchView(model: model))
    }

    private func makeStatusMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: "FastPull Meme")
        icon?.isTemplate = true
        statusItem.button?.image = icon
        statusItem.button?.toolTip = "FastPull Meme · ⌃⌥M"

        let menu = NSMenu()
        menu.delegate = self
        let search = NSMenuItem(title: "Search Google Images", action: #selector(menuSearch), keyEquivalent: "m")
        search.keyEquivalentModifierMask = [.control, .option]
        search.target = self
        menu.addItem(search)

        loginItem = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit FastPull Meme", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        if let item = menu.items.first {
            item.title = shortcutAvailable ? "Search Google Images" : "Search Google Images (⌃⌥M unavailable)"
            item.keyEquivalent = shortcutAvailable ? "m" : ""
        }
        let status = SMAppService.mainApp.status
        loginItem.state = status == .enabled ? .on : .off
        loginItem.title = status == .requiresApproval ? "Approve Open at Login…" : "Open at Login"
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled:
                try service.unregister()
            case .requiresApproval:
                SMAppService.openSystemSettingsLoginItems()
            default:
                try service.register()
            }
        } catch {
            let alert = NSAlert(error: error)
            NSApp.activate()
            alert.runModal()
        }
    }

    @objc private func menuSearch() {
        if preview != nil { dismiss() }
        showSearch()
    }

    private func toggle() {
        guard !panel.ignoresMouseEvents else { return }
        if panel.isVisible || preview != nil {
            dismiss()
        } else {
            showSearch()
        }
    }

    private func showSearch() {
        searchScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        resizePanel()
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in self?.model.focusRequest += 1 }
    }

    private func resizePanel() {
        guard let frame = (searchScreen ?? NSScreen.main)?.visibleFrame else { return }
        let width = min(640, frame.width - 30)
        let height = PickerLayout.height(for: model.state, count: model.results.count, screen: frame.height)
        let top = max(frame.minY + height, frame.maxY - frame.height * 0.15)
        panel.setFrame(NSRect(x: frame.midX - width / 2, y: top - height,
                              width: width, height: height), display: panel.isVisible)
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        let isReturn = event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter)
        if let preview, event.window === preview {
            if event.keyCode == UInt16(kVK_Escape) {
                dismiss()
                return nil
            }
            if isReturn {
                if !event.isARepeat { (preview.contentView as? MemePreview)?.enlargeToFit() }
                return nil
            }
        }
        guard event.window === panel, !panel.ignoresMouseEvents else { return event }
        let editor = panel.firstResponder as? NSTextView
        guard editor?.hasMarkedText() != true else { return event }
        if isReturn, event.isARepeat, editor?.isFieldEditor == true { return nil }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "a",
           let editor, editor.isFieldEditor {
            editor.selectAll(nil)
            return nil
        }
        switch event.keyCode {
        case UInt16(kVK_Escape):
            dismiss()
            return nil
        case UInt16(kVK_DownArrow) where model.moveSelection(1),
             UInt16(kVK_UpArrow) where model.moveSelection(-1):
            return nil
        default:
            return event
        }
    }

    private func openPreview(_ meme: Meme, fitToScreen: Bool) {
        guard preview == nil, let screen = searchScreen ?? NSScreen.main else { return }
        let window = OverlayWindow(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false, screen: screen)
        window.setFrame(screen.frame, display: false)
        window.backgroundColor = .black
        window.isOpaque = true
        window.hasShadow = false
        window.level = .screenSaver
        window.hidesOnDeactivate = false
        window.collectionBehavior = overlayBehavior
        window.title = meme.label

        window.contentView = MemePreview(meme: meme, pictures: model.pictures, screenSize: screen.frame.size,
                                         fitToScreen: fitToScreen, target: self, close: #selector(closePreview)) { [weak self, weak window] in
            guard let self, let window, self.preview === window,
                  let content = window.contentView as? MemePreview else {
                return AsyncStream { $0.finish() }
            }
            content.hostDetailView(self.model.google.webView)
            return self.model.detailURLs(for: meme)
        }
        preview = window
        panel.orderOut(nil)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window.contentView)
    }

    @objc private func closePreview() { dismiss() }

    private func dismiss() {
        (preview?.contentView as? MemePreview)?.stopHostingDetailView()
        preview?.orderOut(nil)
        preview = nil
        panel.orderOut(nil)
        model.reset()
        searchScreen = nil
    }
}

@MainActor
private final class MemePreview: NSView {
    private let pictures: PictureStore
    private let memeID: String
    private let thumbnailURL: URL
    private let screenSize: NSSize
    private var fitToScreen: Bool
    private let picture = NSImageView()
    private weak var detailView: NSView?
    private var detailCover: NSView?
    private let status = NSTextField(labelWithString: "")
    private var thumbnailLoad: Task<Void, Never>?
    private var detailLoad: Task<Void, Never>?
    private var sourceLoad: Task<Void, Never>?
    private var lookingUpSource = false
    private var originalLoads: [URL: Task<Void, Never>] = [:]
    private var attemptedURLs: Set<URL> = []
    private var thumbnailImage: NSImage?
    private var largerImage: NSImage?
    private var showsExpandedFrame = false
    private var lookingUpDetails = false
    private var thumbnailLoading = false
    private var originalFailure: ImageAccessError?
    private var sourceFailure: ImageAccessError?
    private var hasSourceLink = false

    init(meme: Meme, pictures: PictureStore, screenSize: NSSize, fitToScreen: Bool,
         target: AnyObject, close: Selector,
         details: @escaping () -> AsyncStream<URL>) {
        self.pictures = pictures
        memeID = meme.id
        thumbnailURL = meme.thumbnail
        self.screenSize = screenSize
        self.fitToScreen = fitToScreen
        super.init(frame: .zero)

        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.animates = true
        picture.setAccessibilityLabel(meme.label)
        picture.translatesAutoresizingMaskIntoConstraints = false
        addSubview(picture)

        let button = NSButton(title: "Esc", target: target, action: close)
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor.white.cgColor
        button.attributedTitle = NSAttributedString(string: " Esc ", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .bold), .foregroundColor: NSColor.black
        ])
        button.setAccessibilityLabel("Close full screen")
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)

        status.textColor = .white
        status.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        status.backgroundColor = .black
        status.drawsBackground = true
        status.alignment = .center
        status.translatesAutoresizingMaskIntoConstraints = false
        addSubview(status)

        NSLayoutConstraint.activate([
            picture.leadingAnchor.constraint(equalTo: leadingAnchor),
            picture.trailingAnchor.constraint(equalTo: trailingAnchor),
            picture.topAnchor.constraint(equalTo: topAnchor),
            picture.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.topAnchor.constraint(equalTo: topAnchor, constant: 32),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            status.centerXAnchor.constraint(equalTo: centerXAnchor),
            status.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -28)
        ])

        thumbnailImage = pictures.cached(thumbnailURL)
        if thumbnailImage == nil {
            thumbnailLoading = true
            thumbnailLoad = Task { [weak self, pictures, thumbnailURL] in
                let thumbnail = await pictures.load(thumbnailURL)
                guard let self, !Task.isCancelled else { return }
                self.thumbnailLoading = false
                self.thumbnailImage = thumbnail
                self.updatePicture()
            }
        }
        if let remembered = pictures.preview(for: memeID, thumbnail: thumbnailURL) {
            loadOriginal(remembered.url, expandsFrame: remembered.expandsFrame)
        }
        updateOriginal(from: [meme])
        if !hasScreenSizedImage, !meme.usesSourceRedirect {
            lookingUpDetails = true
            let hasOriginalCandidate = !attemptedURLs.isEmpty
            detailLoad = Task { [weak self] in
                if hasOriginalCandidate { try? await Task.sleep(for: .milliseconds(230)) }
                guard !Task.isCancelled, let alreadyHasLargeImage = self?.hasScreenSizedImage else { return }
                if !alreadyHasLargeImage {
                    for await url in details() {
                        guard !Task.isCancelled else { return }
                        self?.loadOriginal(url)
                    }
                }
                self?.stopHostingDetailView()
                self?.lookingUpDetails = false
                self?.updatePicture()
            }
        }
        updatePicture()
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    func hostDetailView(_ view: NSView) {
        guard detailView == nil else { return }
        let cover = NSView(frame: bounds)
        cover.autoresizingMask = [.width, .height]
        cover.wantsLayer = true
        cover.layer?.backgroundColor = NSColor.black.cgColor
        addSubview(cover, positioned: .below, relativeTo: picture)
        addSubview(view, positioned: .below, relativeTo: cover)
        detailCover = cover
        detailView = view
    }

    func stopHostingDetailView() {
        detailView?.removeFromSuperview()
        detailCover?.removeFromSuperview()
        detailView = nil
        detailCover = nil
    }

    deinit {
        thumbnailLoad?.cancel()
        detailLoad?.cancel()
        sourceLoad?.cancel()
        originalLoads.values.forEach { $0.cancel() }
    }

    func updateOriginal(from results: [Meme]) {
        guard let meme = results.first(where: { $0.id == memeID || $0.thumbnail == thumbnailURL }) else { return }
        if let url = meme.original { loadOriginal(url) }
        hasSourceLink = hasSourceLink || meme.sourcePage != nil
        if meme.sourcePage != nil, sourceLoad == nil, !hasScreenSizedImage {
            lookingUpSource = true
            sourceLoad = Task { [weak self, pictures] in
                guard !Task.isCancelled, let alreadyHasLargeImage = self?.hasScreenSizedImage else { return }
                if !alreadyHasLargeImage {
                    let failure = await pictures.findLargerSourceImage(for: meme) { [weak self] url, image, expandsFrame in
                        guard let self else { return true }
                        self.showLarger(image, from: url, expandsFrame: expandsFrame)
                        self.updatePicture()
                        return self.showsExpandedFrame && self.hasScreenSizedImage
                    }
                    self?.sourceFailure = failure
                }
                self?.lookingUpSource = false
                self?.updatePicture()
            }
        }
    }

    private func loadOriginal(_ url: URL, expandsFrame: Bool = false) {
        guard url != thumbnailURL, attemptedURLs.insert(url).inserted else { return }
        if let cached = pictures.cached(url) {
            showLarger(cached, from: url, expandsFrame: expandsFrame)
        } else {
            originalLoads[url] = Task { [weak self, pictures] in
                let result = await pictures.loadImage(url)
                guard let self, !Task.isCancelled else { return }
                self.originalLoads[url] = nil
                switch result {
                case .success(let original): self.showLarger(original, from: url, expandsFrame: expandsFrame)
                case .failure(let issue): self.originalFailure = issue
                }
                self.updatePicture()
            }
        }
        updatePicture()
    }

    private func showLarger(_ image: NSImage, from url: URL, expandsFrame: Bool = false) {
        if let current = largerImage {
            if showsExpandedFrame && !expandsFrame {
                let size = image.pixelSize
                let currentSize = current.pixelSize
                guard abs(log((size.width / size.height) / (currentSize.width / currentSize.height))) < 0.10 else { return }
            }
            if showsExpandedFrame || !expandsFrame {
                guard image.pixelCount >= current.pixelCount else { return }
            }
        }
        largerImage = image
        showsExpandedFrame = showsExpandedFrame || expandsFrame
        pictures.rememberPreview(url, for: memeID, thumbnail: thumbnailURL, expandsFrame: showsExpandedFrame)
    }

    private var usingLargerImage: Bool {
        guard let largerImage else { return false }
        return showsExpandedFrame || largerImage.pixelCount >= (thumbnailImage?.pixelCount ?? 0)
    }

    private var hasScreenSizedImage: Bool {
        guard usingLargerImage, let image = largerImage else { return false }
        let size = image.pixelSize
        return min(screenSize.width / size.width, screenSize.height / size.height) <= 1.35
    }

    func enlargeToFit() {
        fitToScreen = true
        updatePicture()
    }

    private func updatePicture() {
        let bestImage = usingLargerImage ? largerImage : thumbnailImage
        picture.imageScaling = fitToScreen || hasScreenSizedImage
            ? .scaleProportionallyUpOrDown : .scaleProportionallyDown
        if picture.image !== bestImage { picture.image = bestImage }
        if hasScreenSizedImage {
            status.stringValue = ""
        } else if lookingUpDetails || lookingUpSource || !originalLoads.isEmpty {
            status.stringValue = "  Looking for a larger image…  "
        } else if let bestImage {
            let size = bestImage.pixelSize
            let label = usingLargerImage ? "Source resolution" : "Google thumbnail"
            let noSourceLink = !hasSourceLink && attemptedURLs.isEmpty
            let reason = usingLargerImage ? nil :
                ((originalFailure ?? sourceFailure)?.summary ?? (noSourceLink ? "Google supplied no source link" : nil))
            let details = reason.map { " · \($0)" } ?? ""
            status.stringValue = "  \(label) · \(Int(size.width)) × \(Int(size.height))\(details)  "
        } else if thumbnailLoading {
            status.stringValue = "  Loading image…  "
        } else {
            status.stringValue = "  Couldn’t load this image  "
        }
        status.isHidden = status.stringValue.isEmpty
    }
}
