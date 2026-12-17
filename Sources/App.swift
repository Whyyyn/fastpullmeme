import AppKit
import Combine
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

final class OverlayWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    var mouthFlight: MouthFlight?

    // Track the entire forehead before SwiftUI or the field editor can take
    // the click. Measure from the top so new rows don't move the grab point.
    var foreheadHeight: CGFloat = 0
    private var grab: NSPoint?

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            grab = nil
            let point = event.locationInWindow
            let depth = frame.height - point.y
            if depth >= 0, depth < foreheadHeight {
                grab = NSPoint(x: point.x, y: depth)
                NSCursor.closedHand.set()
                return
            }
        case .leftMouseDragged:
            if let grab {
                let cursor = convertPoint(toScreen: event.locationInWindow)
                setFrameTopLeftPoint(NSPoint(x: cursor.x - grab.x, y: cursor.y + grab.y))
                return
            }
        case .leftMouseUp:
            if grab != nil {
                grab = nil
                NSCursor.openHand.set()
                return
            }
        default: break
        }
        super.sendEvent(event)
    }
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
private final class FastPullApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let model = SearchModel()
    private let appearance = PickerAppearance()
    private var settingsWindow: NSPanel?
    private var style = WindowStyle.saved
    private var panel: OverlayWindow!
    private var preview: OverlayWindow?
    private var quickPreview: OverlayWindow?
    private var quickMeme: Meme?
    private var gifPreview: GiphyPlayback?
    private var statusItem: NSStatusItem!
    private var keyEvents: Any?
    private var hasShownPicker = false
    private var shortcut: GlobalShortcut?
    private var shortcutAvailable = false
    private var loginItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        makePanel()
        makeStatusMenu()
        model.google.warm()

        model.onWebGIF = { [weak self] url in
            guard let self, case .web = self.model.state else { return }
            let host = NSHostingView(rootView: GiphyPlayer(url: url) { [weak self] in self?.dismiss() })
            host.sizingOptions = []
            self.showPreview(title: "GIPHY") { _, _ in host }
        }
        model.onGiphySettings = { [weak self] in self?.giphySettings() }
        model.onDismiss = { [weak self] in self?.dismiss() }
        model.onDragChange = { [weak self] state in
            guard let self else { return }
            // Let the user drop into the window directly behind the picker.
            if state == .copied { self.dismiss() }
            self.quickPreview?.alphaValue = state == .dragging ? 0 : 1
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
        panel.isMovable = true
        panel.collectionBehavior = overlayBehavior
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.title = "FastPull Meme"
        let content = NSHostingView(rootView: SearchView(model: model, appearance: appearance))
        content.sizingOptions = []
        panel.contentView = content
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

        let gifSearch = NSMenuItem(title: "Search GIPHY", action: #selector(menuGiphy), keyEquivalent: "")
        gifSearch.target = self
        menu.addItem(gifSearch)
        let settings = NSMenuItem(title: "GIPHY API Key…", action: #selector(giphySettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())

        let preferences = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        preferences.target = self
        menu.addItem(preferences)
        loginItem = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit FastPull Meme", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    @objc private func showSettings() {
        closeQuickPreview()
        if settingsWindow == nil {
            let host = NSHostingView(rootView: StyleSettings(selection: style) { [weak self] choice in
                self?.setWindowStyle(choice)
            })
            let window = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "FastPull Meme Settings"
            window.level = .popUpMenu
            window.collectionBehavior = overlayBehavior
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.delegate = self
            window.contentView = host
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func setWindowStyle(_ choice: WindowStyle) {
        guard style != choice else { return }
        closeQuickPreview()
        style = choice
        UserDefaults.standard.set(choice.rawValue, forKey: WindowStyle.preference)
        hasShownPicker = false
        resizePanel()
        hasShownPicker = panel.isVisible
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === settingsWindow, panel.isVisible else { return }
        panel.makeKeyAndOrderFront(nil)
        model.focusRequest += 1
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
        model.switchTo(.google)
        showSearch()
    }

    @objc private func menuGiphy() {
        if preview != nil { dismiss() }
        model.switchTo(.giphy)
        showSearch()
    }

    @objc private func giphySettings() {
        if preview != nil { dismiss() }
        let reopen = panel.isVisible
        panel.orderOut(nil)
        defer { if reopen { showSearch() } }
        let alert = NSAlert()
        alert.messageText = "Enable native GIPHY search"
        alert.informativeText = "Enter a GIPHY API key to use the animated grid, full screen and GIF dragging. The key is saved in your Mac’s Keychain. Without one, you can browse GIPHY inside FastPull."
        let field = KeyField(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
        field.placeholderString = "GIPHY API key"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Get a Key ↗")
        if GiphyKey.read() != nil { alert.addButton(withTitle: "Remove Key") }
        NSApp.activate()
        let key: String?
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard key?.isEmpty == false else { return }
        case .alertThirdButtonReturn:
            NSWorkspace.shared.open(URL(string: "https://developers.giphy.com/dashboard/")!)
            return
        case NSApplication.ModalResponse(rawValue: 1003): key = nil
        default: return
        }
        if GiphyKey.save(key) {
            model.updateGiphyKey(GiphyKey.read())
        } else {
            let error = NSAlert()
            error.messageText = "Couldn’t update the GIPHY key in Keychain."
            error.runModal()
        }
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
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        resizePanel(on: screen)
        hasShownPicker = true
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in self?.model.focusRequest += 1 }
    }

    private func resizePanel(on target: NSScreen? = nil) {
        guard panel.isVisible || target != nil, let screen = target ?? panel.screen ?? NSScreen.main else { return }
        let frame = screen.visibleFrame
        let keepPosition = hasShownPicker && panel.screen == screen
        var width = min(640, frame.width - 30)
        var height = PickerLayout.height(for: model.state, count: model.results.count, screen: frame.height)
        var topMargin = frame.height * 0.15
        let caps = style == .wojak ? MouthFrame(screen: frame.size) : .plain
        if caps != .plain {
            let faceHeight = caps.top + caps.bottom
            // Reserve both rows before searching so the eyes stay put when the jaw drops.
            let gridHeight = PickerLayout.input + 2 * (PickerLayout.tile + PickerLayout.gap) + PickerLayout.footer
            topMargin = min(topMargin, max(6, (frame.height - faceHeight - gridHeight) / 2))
            var mouthHeight = height - PickerLayout.base + PickerLayout.input
            if appearance.preview != nil {
                let spaceBelow = (keepPosition ? panel.frame.maxY : frame.maxY - topMargin) - frame.minY
                mouthHeight = min(500, max(gridHeight, spaceBelow - faceHeight))
            }
            width = min(632 + 2 * caps.side, frame.width - 30)
            height = min(frame.height - 12, faceHeight + mouthHeight)
        }
        panel.foreheadHeight = caps.top
        if appearance.caps != caps { appearance.caps = caps }
        // Grow down from the title bar, shifting only enough to fit the display.
        let left = keepPosition ? panel.frame.minX : frame.midX - width / 2
        let top = keepPosition ? panel.frame.maxY : frame.maxY - topMargin
        let x = min(max(left, frame.minX), frame.maxX - width)
        let y = max(frame.minY, min(top, frame.maxY) - height)
        panel.setFrame(NSRect(x: x, y: y,
                              width: width, height: height), display: panel.isVisible)
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if let settingsWindow, event.window === settingsWindow,
           event.keyCode == UInt16(kVK_Escape) || (modifiers == .command && event.keyCode == UInt16(kVK_ANSI_W)) {
            settingsWindow.close()
            return nil
        }
        if modifiers == .command, event.keyCode == UInt16(kVK_ANSI_Comma),
           event.window === panel || (quickPreview != nil && event.window === quickPreview) {
            showSettings()
            return nil
        }
        if (quickPreview != nil && event.window === quickPreview) || (appearance.preview != nil && event.window === panel) {
            if event.keyCode == UInt16(kVK_Space) || event.keyCode == UInt16(kVK_Escape) {
                if !event.isARepeat { closeQuickPreview() }
                return nil
            }
            if event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
                if !event.isARepeat, let meme = quickMeme { model.open(meme) }
                return nil
            }
            if appearance.preview != nil { return event }
        }
        let isReturn = event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter)
        if let preview, event.window === preview {
            if event.keyCode == UInt16(kVK_Escape) {
                dismiss()
                return nil
            }
            if isReturn {
                if !event.isARepeat {
                    gifPreview?.enlarged = true
                    (preview.contentView as? MemePreview)?.enlargeToFit()
                }
                return nil
            }
        }
        guard event.window === panel, !panel.ignoresMouseEvents else { return event }
        let editor = panel.firstResponder as? NSTextView
        guard editor?.hasMarkedText() != true else { return event }
        if isReturn, event.isARepeat, editor?.isFieldEditor == true { return nil }
        if modifiers == .command, [UInt16(kVK_ANSI_1), UInt16(kVK_ANSI_2)].contains(event.keyCode) {
            model.switchTo(event.keyCode == UInt16(kVK_ANSI_1) ? .google : .giphy)
            return nil
        }
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "a",
           let editor, editor.isFieldEditor {
            editor.selectAll(nil)
            return nil
        }
        switch event.keyCode {
        case UInt16(kVK_Space) where modifiers.isEmpty && model.hoveredID != nil && model.state == .results:
            if !event.isARepeat, let meme = model.results.first(where: { $0.id == model.hoveredID }) { showQuickPreview(meme) }
            return nil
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

    private func showQuickPreview(_ meme: Meme) {
        guard quickMeme == nil, let screen = panel.screen ?? NSScreen.main else { return }
        model.prepareDrag(meme)
        model.pictures.retrySmallPreview(meme)
        quickMeme = meme
        if style == .wojak {
            appearance.preview = meme
            resizePanel()
            return
        }
        let width = min(600, screen.visibleFrame.width - 40)
        let height = min(500, screen.visibleFrame.height - 40)
        let rect = NSRect(x: screen.visibleFrame.midX - width / 2, y: screen.visibleFrame.midY - height / 2,
                          width: width, height: height)
        let window = OverlayWindow(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        window.setFrame(rect, display: false)
        window.level = .popUpMenu
        window.isMovable = true
        window.collectionBehavior = overlayBehavior
        window.hidesOnDeactivate = false
        let content = NSHostingView(rootView: QuickMemePreview(model: model, result: meme))
        content.sizingOptions = []
        window.contentView = content
        quickPreview = window
        window.makeKeyAndOrderFront(nil)
    }

    private func closeQuickPreview() {
        guard quickMeme != nil else { return }
        if appearance.preview != nil {
            appearance.preview = nil
            resizePanel()
            model.focusRequest += 1
        }
        quickPreview?.orderOut(nil)
        quickPreview = nil
        quickMeme = nil
        if panel.isVisible { panel.makeKey() }
    }

    private func openPreview(_ meme: Meme, fitToScreen: Bool) {
        let screen = quickPreview?.screen
        showPreview(title: meme.label, on: screen, meme: meme) { window, screen in
            if let gif = self.model.gifs[meme.id] {
                self.gifPreview = gif
                gif.enlarged = fitToScreen
                let host = NSHostingView(rootView: GiphyPreview(gif: gif) { [weak self] in self?.dismiss() })
                host.sizingOptions = []
                return host
            } else {
                return MemePreview(meme: meme, pictures: self.model.pictures, screenSize: screen.frame.size,
                                   fitToScreen: fitToScreen, target: self, close: #selector(closePreview)) { [weak self, weak window] in
                    guard let self, let window, self.preview === window,
                          let content = window.contentView as? MemePreview else {
                        return AsyncStream { $0.finish() }
                    }
                    content.hostDetailView(self.model.google.webView)
                    return self.model.details(for: meme)
                }
            }
        }
    }

    private func showPreview(title: String, on target: NSScreen? = nil, meme: Meme? = nil,
                             makeContent: (OverlayWindow, NSScreen) -> NSView) {
        guard preview == nil, let screen = target ?? panel.screen ?? NSScreen.main else { return }
        // Capture the live layout before closing Space preview or hiding the picker.
        let flight = MouthFlight(panel: panel, appearance: appearance, meme: meme)
        closeQuickPreview()
        let window = OverlayWindow(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false, screen: screen)
        window.mouthFlight = flight
        window.setFrame(screen.frame, display: false)
        window.backgroundColor = .black
        window.isOpaque = true
        window.hasShadow = false
        window.level = .screenSaver
        window.hidesOnDeactivate = false
        window.collectionBehavior = overlayBehavior
        window.title = title
        window.contentView = makeContent(window, screen)
        preview = window
        panel.orderOut(nil)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window.contentView)
    }

    @objc private func closePreview() { dismiss() }

    private func dismiss() {
        closeQuickPreview()
        (preview?.contentView as? MemePreview)?.stopHostingDetailView()
        preview?.orderOut(nil)
        preview = nil
        gifPreview = nil
        panel.orderOut(nil)
        model.dismiss()
    }
}

@MainActor
private final class MemePreview: NSView {
    private let pictures: PictureStore
    private let memeID: String
    private let thumbnailURL: URL
    private let screenSize: NSSize
    private var fitToScreen: Bool
    private let picture = ZoomImageView()
    private weak var detailView: NSView?
    private var detailCover: NSView?
    private let status = NSTextField(labelWithString: "")
    private var thumbnailLoad: Task<Void, Never>?
    private var detailLoad: Task<Void, Never>?
    private var sourceLoad: Task<Void, Never>?
    private var lookingUpSource = false
    private var originalLoads: [URL: Task<Void, Never>] = [:]
    private var originalURL: URL?
    private var attemptedURLs: Set<URL> = []
    private var thumbnailImage: NSImage?
    private var stage: NSImage?
    private var stageSubscription: AnyCancellable?
    private var largerImage: NSImage?
    private var isRenderedPreview = false
    private var showsExpandedFrame = false
    private var lookingUpDetails = false
    private var thumbnailLoading = false
    private var originalFailure: ImageAccessError?
    private var sourceFailure: ImageAccessError?
    private var hasSourceLink = false

    init(meme: Meme, pictures: PictureStore, screenSize: NSSize, fitToScreen: Bool,
         target: AnyObject, close: Selector,
         details: @escaping () -> AsyncStream<GoogleImages.Detail>) {
        self.pictures = pictures
        memeID = meme.id
        thumbnailURL = meme.thumbnail
        self.screenSize = screenSize
        self.fitToScreen = fitToScreen
        super.init(frame: NSRect(origin: .zero, size: screenSize))

        picture.wantsLayer = true
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.imageAlignment = .alignCenter
        picture.imageFrameStyle = .none
        picture.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        picture.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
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
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.translatesAutoresizingMaskIntoConstraints = false
        addSubview(status)

        // Keep the image inside the display cutout and away from the controls.
        // Fixed gutters also prevent the image jumping when the status changes.
        let safe = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            picture.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
            picture.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
            picture.topAnchor.constraint(equalTo: safe.topAnchor, constant: 32),
            picture.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -32),
            button.centerYAnchor.constraint(equalTo: safe.topAnchor, constant: 16),
            button.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            status.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            status.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -16),
            status.centerYAnchor.constraint(equalTo: safe.bottomAnchor, constant: -16)
        ])

        thumbnailImage = pictures.cached(thumbnailURL)
        stage = pictures.stage(for: meme)
        stageSubscription = pictures.imageReady.sink { [weak self, weak pictures] url in
            guard let self, url == self.thumbnailURL else { return }
            self.stage = pictures?.stage(for: meme)
            self.updatePicture()
        }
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
            detailLoad = Task { [weak self] in
                guard !Task.isCancelled, let alreadyHasLargeImage = self?.hasScreenSizedImage else { return }
                if !alreadyHasLargeImage {
                    for await detail in details() {
                        guard !Task.isCancelled else { return }
                        switch detail {
                        case .link(let url): self?.loadOriginal(url)
                        case .rendered(let image):
                            guard let frame = await pictures.verifiedFrame(image, thumbnail: meme.thumbnail) else { continue }
                            self?.showLarger(image, from: frame.url, expandsFrame: frame.expandsFrame)
                            self?.updatePicture()
                        }
                        if self?.hasScreenSizedImage == true { break }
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
        if sourceLoad != nil, let url = meme.original, url != self.originalURL { loadOriginal(url) }
        hasSourceLink = hasSourceLink || meme.sourcePage != nil
        if meme.original != nil || meme.sourcePage != nil || meme.alternatives?.isEmpty == false,
           sourceLoad == nil, !hasScreenSizedImage {
            originalURL = meme.original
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
        if let cached = pictures.cached(url), pictures.preview(for: memeID, thumbnail: thumbnailURL)?.url == url {
            showLarger(cached, from: url, expandsFrame: expandsFrame)
        } else {
            originalLoads[url] = Task { [weak self, pictures] in
                let result = await pictures.loadImage(url)
                let reference = await pictures.load(self?.thumbnailURL)
                guard let self, !Task.isCancelled else { return }
                self.originalLoads[url] = nil
                switch result {
                case .success(let original):
                    let match = reference.flatMap { ImageSignature($0)?.match(in: original) }
                    if reference == nil || match != nil {
                        self.showLarger(original, from: url, expandsFrame: expandsFrame || match == .expandedFrame)
                    } else { self.originalFailure = .noMatchingSource }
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
                guard abs(log((size.width / size.height) / (currentSize.width / currentSize.height))) < 0.025 else { return }
            }
            if showsExpandedFrame || !expandsFrame {
                guard image.pixelCount >= current.pixelCount else { return }
            }
        }
        largerImage = image
        isRenderedPreview = url.scheme == "fastpull-frame"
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
        var bestImage = usingLargerImage ? largerImage : thumbnailImage
        if !showsExpandedFrame, let stage, stage.pixelCount > (bestImage?.pixelCount ?? 0) { bestImage = stage }
        picture.imageScaling = fitToScreen || hasScreenSizedImage
            ? .scaleProportionallyUpOrDown : .scaleProportionallyDown
        if picture.image !== bestImage { picture.image = bestImage }
        if hasScreenSizedImage {
            status.stringValue = ""
        } else if lookingUpDetails || lookingUpSource || !originalLoads.isEmpty {
            status.stringValue = "  Looking for a larger image…  "
        } else if let bestImage {
            let size = bestImage.pixelSize
            let label = usingLargerImage ? (isRenderedPreview ? "Google preview" : "Source resolution") : "Google thumbnail"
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

private final class KeyField: NSSecureTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let editor = currentEditor() as? NSTextView {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "v": editor.pasteAsPlainText(nil); return true
            case "a": editor.selectAll(nil); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}
