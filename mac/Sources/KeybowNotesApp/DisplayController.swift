import AppKit
import KeybowKit
import WebKit

/// Shows what a Display action asks for: a HUD panel above everything, sized
/// to its text, on the overlay's screen. Markdown is drawn in the HUD's own
/// style; an HTML document as a web page would be, but with its scripts off.
/// Links open in the default browser. It never takes focus: Esc closes it
/// from any app — taken as a hot key while it's up, which needs no
/// permission — and a click lets it take keys itself.
@MainActor
final class DisplayController: NSObject, WKNavigationDelegate, WKUIDelegate, NSTextFieldDelegate, NSTextViewDelegate {
    /// The widest a display gets: text wider than this wraps.
    static let widest: CGFloat = 620
    static let narrowest: CGFloat = 260
    static let padding: CGFloat = 20
    static let buttonBarHeight: CGFloat = 48
    /// Room on the right for the close button, when there are no others.
    static let closeRoom: CGFloat = 16
    /// An Ask is at least this wide, for room to type.
    static let askWidth: CGFloat = 440
    static let fieldHeight: CGFloat = 28
    static let tallFieldHeight: CGFloat = 96

    /// Where it goes: the overlay's screen.
    var screen: () -> NSScreen = { NSScreen.main ?? NSScreen.screens[0] }
    /// Called as it appears, so the overlay can make way.
    var onShow: (() -> Void)?

    private var panel: DisplayPanel?
    private var webView: DisplayWebView?
    private var display: ModuleDisplay?
    private var continuation: CheckedContinuation<ModuleDisplay.Result, Never>?
    private var fadeTask: Task<Void, Never>?
    private var monitors: [Any] = []
    private var escapeKey: EscapeKey?
    private var loaded = false
    /// An Ask's answer: one line, or several.
    private var answerField: NSTextField?
    private var answerView: NSTextView?
    private var answerBox: NSView?
    private var okButton: NSButton?

    /// Shows it, replacing any other, and waits for it to go away.
    func show(_ display: ModuleDisplay) async -> ModuleDisplay.Result {
        finish(.dismissed, quickly: true)
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            present(display)
        }
    }

    /// Closes it if it's the one showing, and says whether it was.
    func close(_ display: ModuleDisplay) -> Bool {
        guard self.display == display else { return false }
        finish(.dismissed, quickly: true)
        return true
    }

    // MARK: - Showing

    private func present(_ display: ModuleDisplay) {
        self.display = display
        loaded = false
        let width = min(Self.widest, screen().visibleFrame.width * 0.5)
        let textWidth = width - Self.padding * 2 - (display.buttons.isEmpty ? Self.closeRoom : 0)

        let panel = DisplayPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 120))
        // Its controls in the HUD's dark, whatever the Mac's appearance.
        panel.appearance = NSAppearance(named: .darkAqua)
        // An Ask takes the keyboard as it opens; a display only when clicked.
        panel.becomesKeyOnlyIfNeeded = display.field == nil
        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        // A mask, not a layer's corner radius: the window's edge follows it.
        background.maskImage = OverlayController.roundedMask(radius: 14)
        panel.contentView = background

        let configuration = WKWebViewConfiguration()
        // Its own text, and values placed in it, could hold a script: none run.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        // Laid out at its widest, and shortest, to begin with: text wraps only
        // where it must, and the page is no taller than what's on it.
        let web = DisplayWebView(frame: NSRect(x: Self.padding, y: Self.padding, width: textWidth, height: 1),
                                 configuration: configuration)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.onHover = { [weak self] inside in self?.pointer(inside: inside) }
        web.setValue(false, forKey: "drawsBackground")
        web.underPageBackgroundColor = .clear
        background.addSubview(web)
        self.webView = web
        self.panel = panel

        if display.buttons.isEmpty {
            let close = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")!,
                                 target: self, action: #selector(closeChosen))
            close.isBordered = false
            close.contentTintColor = .secondaryLabelColor
            close.toolTip = "Close (Esc)"
            close.identifier = NSUserInterfaceItemIdentifier("close")
            background.addSubview(close)
        } else {
            for button in display.buttons {
                let control = NSButton(title: button == .ok ? display.okTitle : "Cancel", target: self,
                                       action: button == .ok ? #selector(okChosen) : #selector(cancelChosen))
                control.bezelStyle = .rounded
                control.controlSize = .large
                if button == .ok {
                    control.keyEquivalent = "\r"
                    // Return starts a new line in a tall field: ⌘Return is OK.
                    if display.field?.multiline == true { control.keyEquivalentModifierMask = .command }
                    okButton = control
                }
                if button == .cancel { control.keyEquivalent = "\u{1b}" }
                control.identifier = NSUserInterfaceItemIdentifier(button.rawValue)
                background.addSubview(control)
            }
        }
        if let field = display.field { addAnswer(field, to: background) }

        web.loadHTMLString(Self.page(for: display.content, width: textWidth), baseURL: nil)
        // A page that's slow to finish — a picture from far away — shows anyway.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, self.webView === web, !self.loaded else { return }
            self.sizeAndShow(contentSize: NSSize(width: textWidth, height: 200))
        }
    }

    /// The field an Ask's answer is typed in, holding its starting text.
    private func addAnswer(_ field: ModuleDisplay.Field, to background: NSView) {
        if field.multiline {
            // In a rounded box of its own, like the one-line field's.
            let box = AnswerBox()
            let scroll = NSTextView.scrollableTextView()
            scroll.borderType = .noBorder
            scroll.drawsBackground = false
            scroll.autoresizingMask = [.width, .height]
            if let text = scroll.documentView as? NSTextView {
                text.font = .systemFont(ofSize: 15)
                text.textContainerInset = NSSize(width: 4, height: 6)
                text.drawsBackground = false
                text.isRichText = false
                text.allowsUndo = true
                text.string = field.initial
                text.delegate = self
                answerView = text
            }
            box.addSubview(scroll)
            answerBox = box
            background.addSubview(box)
        } else {
            let text = NSTextField(string: field.initial)
            text.placeholderString = field.hint.isEmpty ? nil : field.hint
            text.font = .systemFont(ofSize: 15)
            text.bezelStyle = .roundedBezel
            text.lineBreakMode = .byTruncatingTail
            text.cell?.isScrollable = true
            text.delegate = self
            answerField = text
            answerBox = text
            background.addSubview(text)
        }
        answerChanged()
    }

    private var answer: String {
        (answerField?.stringValue ?? answerView?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// OK waits for something to be typed.
    private func answerChanged() {
        okButton?.isEnabled = !answer.isEmpty
    }

    func controlTextDidChange(_ notification: Notification) { answerChanged() }
    func textDidChange(_ notification: Notification) { answerChanged() }

    /// The page: Markdown in the HUD's style; an HTML document as it is, over
    /// a dark page, in a width that fits.
    static func page(for content: ModuleDisplay.Content, width: CGFloat) -> String {
        let base = """
            <style>
            :root { color-scheme: dark; }
            /* No scroll bar while it's measured: one would take width, and wrap it again. */
            html { overflow: hidden; }
            html, body { margin: 0; background: transparent; }
            body { font: 15px/1.45 -apple-system, sans-serif; color: rgba(255,255,255,0.92); -webkit-font-smoothing: antialiased; }
            a { color: #7ab7ff; }
            h1, h2, h3 { font-weight: 600; margin: 0.2em 0 0.4em; line-height: 1.25; }
            h1 { font-size: 21px; } h2 { font-size: 18px; } h3 { font-size: 16px; }
            ul, ol { margin: 0.3em 0; padding-left: 1.4em; }
            li { margin: 0.15em 0; }
            table { border-collapse: collapse; margin: 0.3em 0; }
            th, td { border: 1px solid rgba(255,255,255,0.25) !important; padding: 3px 9px !important; vertical-align: top; }
            th { font-weight: 600; background: rgba(255,255,255,0.06); }
            #keybow-content { display: inline-block; max-width: \(Int(width))px; overflow-wrap: break-word; }
            #keybow-content > div:has(> br:only-child) { height: 0.6em; }
            </style>
            """
        switch content {
        case .markdown(let text):
            return "<!DOCTYPE html><html><head><meta charset=\"utf-8\">\(base)</head>"
                + "<body><div id=\"keybow-content\">\(NotesHTML.from(markdown: text, links: true, tables: true))</div></body></html>"
        case .fragment(let html):
            return "<!DOCTYPE html><html><head><meta charset=\"utf-8\">\(base)</head>"
                + "<body><div id=\"keybow-content\">\(html)</div></body></html>"
        case .html(let document):
            // Its own styles come after these, so they win.
            if let head = document.range(of: "<head[^>]*>", options: [.regularExpression, .caseInsensitive]) {
                return document.replacingCharacters(in: head.upperBound..<head.upperBound, with: base)
            }
            return base + document
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView, !loaded else { return }
        // Measured by the app, not the page: its scripts are off, ours aren't.
        let measure = """
            (() => { const c = document.getElementById('keybow-content');
                     const w = c ? Math.ceil(c.getBoundingClientRect().width) : document.documentElement.scrollWidth;
                     return [w, Math.ceil(document.documentElement.scrollHeight)]; })()
            """
        webView.evaluateJavaScript(measure) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, webView === self.webView else { return }
                let numbers = (result as? [NSNumber])?.map { CGFloat($0.doubleValue) } ?? []
                let size = numbers.count == 2 ? NSSize(width: numbers[0], height: numbers[1]) : NSSize(width: 400, height: 200)
                self.sizeAndShow(contentSize: size)
            }
        }
    }

    private func sizeAndShow(contentSize: NSSize) {
        guard let panel, let webView, let display, let background = panel.contentView else { return }
        let firstTime = !loaded
        loaded = true
        let area = screen().visibleFrame
        let buttons = display.buttons.isEmpty ? 0 : Self.buttonBarHeight
        let closeRoom = display.buttons.isEmpty ? Self.closeRoom : 0
        let fieldHeight = display.field.map { $0.multiline ? Self.tallFieldHeight : Self.fieldHeight } ?? 0
        // The field sits over the buttons, with a gap above it for the question.
        let answerRoom = fieldHeight > 0 ? fieldHeight + 14 : 0
        let isDocument: Bool
        if case .html = display.content { isDocument = true } else { isDocument = false }
        let textWidth = isDocument ? min(Self.widest, area.width * 0.5) - Self.padding * 2 - closeRoom : contentSize.width
        let tallest = area.height * 0.7 - buttons - answerRoom
        let scrolls = contentSize.height > tallest
        // Taller than there's room for: it scrolls, and the scroll bar may take width.
        let scroller = scrolls && NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let pageWidth = textWidth + 1 + scroller
        let width = max(display.field == nil ? Self.narrowest : Self.askWidth, pageWidth + Self.padding * 2 + closeRoom)
        let pageHeight = min(contentSize.height + 1, tallest)
        let height = pageHeight + Self.padding * 2 + buttons + answerRoom
        if scrolls { webView.evaluateJavaScript("document.documentElement.style.overflow = 'auto'") }

        // Centred, a little above the middle: clear of the overlay below.
        let origin = NSPoint(x: (area.midX - width / 2).rounded(), y: (area.minY + area.height * 0.55 - height / 2).rounded())
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
        webView.frame = NSRect(x: Self.padding, y: Self.padding + buttons + answerRoom,
                               width: width - Self.padding * 2 - closeRoom, height: pageHeight)
        answerBox?.frame = NSRect(x: Self.padding, y: buttons + 6, width: width - Self.padding * 2, height: fieldHeight)

        var right = width - 16
        for case let button as NSButton in background.subviews.reversed() {
            if button.identifier?.rawValue == "close" {
                button.frame = NSRect(x: width - 26, y: height - 26, width: 18, height: 18)
            } else {
                button.sizeToFit()
                let buttonWidth = max(84, button.frame.width)
                right -= buttonWidth
                button.frame = NSRect(x: right, y: 12, width: buttonWidth, height: button.frame.height)
                right -= 8
            }
        }

        guard firstTime else { return }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 1
        }
        onShow?()
        watchKeys()
        if display.buttons.isEmpty { fade(after: display.fadeAfter) }
        // An Ask takes the keyboard — the panel doesn't activate the app, so
        // the app in use stays in front, and gets it back once it's answered.
        if let answerBox {
            panel.makeKey()
            panel.makeFirstResponder(answerView ?? answerBox)
            answerView?.selectAll(nil)
            Log.info("display: asking; \(panel.isKeyWindow ? "has the keyboard" : "hasn't the keyboard")")
        }
        // Development builds only: choose OK or Cancel by itself, for testing
        // what follows without a click.
        if Bundle.main.bundleIdentifier == nil, !display.buttons.isEmpty,
           let answer = ProcessInfo.processInfo.environment["KEYBOW_DEBUG_DISPLAY_ANSWER"] {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, self.display == display else { return }
                // "type:Grace Hopper" types an answer first.
                if answer.hasPrefix("type:") {
                    self.answerField?.stringValue = String(answer.dropFirst(5))
                    self.answerView?.string = String(answer.dropFirst(5))
                }
                if answer == "cancel" { self.finish(.cancel, quickly: true) } else { self.okChosen() }
            }
        }
    }

    // MARK: - Going away

    /// It stays while it's being read: pointing at it holds the fade, and
    /// leaving starts it again, a little sooner.
    private func pointer(inside: Bool) {
        guard let display, display.buttons.isEmpty, loaded else { return }
        if inside {
            fadeTask?.cancel()
            fadeTask = nil
        } else {
            fade(after: min(display.fadeAfter, 8))
        }
    }

    private func fade(after seconds: TimeInterval) {
        fadeTask?.cancel()
        fadeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.finish(.dismissed)
        }
    }

    @objc private func okChosen() {
        if display?.field != nil {
            guard !answer.isEmpty else { return }
            finish(.entered(answer), quickly: true)
        } else {
            finish(.ok, quickly: true)
        }
    }
    @objc private func cancelChosen() { finish(.cancel, quickly: true) }
    @objc private func closeChosen() { finish(.dismissed, quickly: true) }

    private func escape() {
        let hasCancel = display?.buttons.contains(.cancel) ?? false
        finish(hasCancel ? .cancel : .dismissed, quickly: true)
    }

    private func finish(_ result: ModuleDisplay.Result, quickly: Bool = false) {
        fadeTask?.cancel()
        fadeTask = nil
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        if let escapeKey {
            escapeKey.release()
            Log.info("display: Esc released")
        }
        escapeKey = nil
        if let panel {
            let web = webView
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = quickly ? 0.15 : 0.6
                panel.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated {
                    panel.orderOut(nil)
                    web?.navigationDelegate = nil
                }
            })
        }
        panel = nil
        webView = nil
        display = nil
        answerField = nil
        answerView = nil
        answerBox = nil
        okButton = nil
        continuation?.resume(returning: result)
        continuation = nil
    }

    /// Esc from anywhere — seen, not taken, and only with Accessibility
    /// access — and Esc or Return once it has keys itself.
    /// Esc, from whatever app is in front: held as a hot key while this is up,
    /// so the app in front doesn't also get it. Should another app hold Esc,
    /// keys typed elsewhere are watched instead — which macOS allows only with
    /// Accessibility or Input Monitoring access — and Esc once it has keys.
    private func watchKeys() {
        escapeKey = EscapeKey { [weak self] in self?.escape() }
        Log.info(escapeKey == nil ? "display: Esc is held by another app; watching keys instead" : "display: holding Esc")
        if escapeKey == nil, let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return }
            MainActor.assumeIsolated { self?.escape() }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            let (isEscape, window) = (event.keyCode == 53, event.windowNumber)
            let taken = MainActor.assumeIsolated { () -> Bool in
                guard isEscape, let self, window == self.panel?.windowNumber else { return false }
                self.escape()
                return true
            }
            return taken ? nil : event
        }) {
            monitors.append(local)
        }
    }

    // MARK: - Links

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // A link chosen opens in the browser; nothing else leaves the page.
        if navigationAction.navigationType == .linkActivated {
            if let url = navigationAction.request.url { NSWorkspace.shared.open(url) }
            decisionHandler(.cancel)
            return
        }
        let first = !loaded && navigationAction.targetFrame?.isMainFrame == true
        let frame = navigationAction.targetFrame?.isMainFrame == false
        decisionHandler(first || frame ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // target="_blank": the browser too, and only when chosen.
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
            NSWorkspace.shared.open(url)
        }
        return nil
    }
}

/// A rounded, outlined box for a tall answer field, drawn as the one-line
/// field is: a dark well with a light edge, blue while it has the keyboard.
final class AnswerBox: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.25).cgColor
        layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
    }

    override func layout() {
        super.layout()
        for view in subviews { view.frame = bounds.insetBy(dx: 1, dy: 1) }
    }
}

/// Floats above everything, on every Space, and takes keys only when clicked:
/// it never activates the app.
final class DisplayPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        // Never shown — it has no title bar — but it names the window to tools.
        title = "KeybowNotes Display"
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// A link or button works on the first click, though the panel isn't key.
final class DisplayWebView: WKWebView {
    /// Told when the pointer comes onto it (true) and leaves it (false).
    var onHover: ((Bool) -> Void)?
    private var following: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The pointer is followed even while the panel isn't key and the app
    /// isn't active — nearly always, as a display never activates it — so
    /// what's pointed at lights up, and `ExplainedReadings` shows its note.
    /// WebKit follows it then only when scroll bars are always shown.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let following { removeTrackingArea(following) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        following = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea === following { onHover?(true) }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea === following { onHover?(false) }
    }
}
