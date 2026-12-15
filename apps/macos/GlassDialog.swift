import AppKit

// Keep AppKit's sheet ownership and keyboard routing, but draw the entire panel in xst.
@MainActor
final class GlassDialog: NSPanel {
    private final class ActionButton: NSButton {
        var theme: WindowTheme?
        private var hover = false
        override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
        override var acceptsFirstResponder: Bool { isEnabled }

        init(_ title: String) {
            super.init(frame: .zero)
            self.title = title
            font = xInterfaceFont(13, .medium)
            isBordered = false
            focusRingType = .none
            setAccessibilityLabel(title)
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self))
        }
        required init?(coder: NSCoder) { nil }

        override func mouseEntered(with event: NSEvent) {
            hover = true
            needsDisplay = true
        }
        override func mouseExited(with event: NSEvent) {
            hover = false
            needsDisplay = true
        }
        override func becomeFirstResponder() -> Bool {
            defer { needsDisplay = true }
            return super.becomeFirstResponder()
        }
        override func resignFirstResponder() -> Bool {
            defer { needsDisplay = true }
            return super.resignFirstResponder()
        }
        override func draw(_ dirtyRect: NSRect) {
            guard let theme else { return }
            let primary = keyEquivalent == "\r"
            let focused = window?.firstResponder === self
            let active = isEnabled && (focused || hover || isHighlighted)
            let accent = hasDestructiveAction ? NSColor.systemRed : theme.accent
            let fill: NSColor
            let ink: NSColor
            if primary && isEnabled && !hasDestructiveAction {
                let amount: CGFloat =
                    (theme.dark ? 0.08 : 0.32) + (isHighlighted ? 0.24 : focused ? 0.16 : hover ? 0.09 : 0)
                fill = theme.accent.blended(withFraction: amount, of: theme.foreground) ?? theme.accent
                ink = fill.contrastingText
            } else {
                let opacity: CGFloat = !isEnabled ? 0.05 : isHighlighted ? 0.32 : focused ? 0.26 : 0.16
                fill =
                    active || hasDestructiveAction
                    ? accent.withAlphaComponent(opacity)
                    : theme.foreground.withAlphaComponent(!isEnabled ? 0.05 : theme.dark ? 0.11 : 0.07)
                ink = theme.foreground.withAlphaComponent(isEnabled ? 1 : 0.45)
            }
            fill.setFill()
            let radius = bounds.height / 2
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? xInterfaceFont(13, .medium),
                .foregroundColor: ink,
            ]
            let size = title.size(withAttributes: attrs)
            title.draw(
                at: NSPoint(x: floor(bounds.midX - size.width / 2), y: floor(bounds.midY - size.height / 2)),
                withAttributes: attrs)
        }
    }

    private(set) var wallpaperLayer: CALayer?
    private(set) var hostBlur: NSView?
    private weak var ownerWindow: XSTWindow?
    var dissolvesOnDismiss = true
    private weak var animationConfig: Config?
    private func beginDissolve(completion: (() -> Void)? = nil) -> Bool {
        guard dissolvesOnDismiss, animationConfig?.values["closeParticles"] as? Bool != false,
            let root = contentView, let host = sheetParent ?? parent else { return false }
        // Sample the foreground only. AppKit continues drawing the live glass.
        let backdrop = surface.backdrop.layer
        let hidden = backdrop?.isHidden ?? false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer {
            backdrop?.isHidden = hidden
            CATransaction.commit()
        }
        backdrop?.isHidden = true
        let layers = [root.layer, sheetBacking?.layer, hostBlur?.layer].compactMap { $0 }
        guard !layers.isEmpty else { return false }
        // Fill the terminal's glass cutout progressively as the sheet retreats.
        var restore: CALayer?
        #if TERMINAL
        if let blur = hostBlur, let tint = host.contentView as? WindowTint, let cutout = tint.ground.mask {
            let fill = CALayer()
            fill.frame = blur.frame
            fill.cornerRadius = Self.radius
            fill.backgroundColor = NSColor.white.cgColor
            cutout.addSublayer(fill)
            restore = fill
        }
        #endif
        let started = CloseDust.play(root, config: animationConfig, host: host, glass: layers,
                                     restore: restore, completion: completion)
        if !started { restore?.removeFromSuperlayer() }
        return started
    }
    private var finishChild: ((NSApplication.ModalResponse) -> Void)?
    private static let radius: CGFloat = 24
    private static let blurRadius: CGFloat = 5
    private(set) var surface: WindowSurface!
    private let heading = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let mark = NSImageView()
    private let branded: Bool
    private(set) var buttons: [NSButton] = []
    var accessoryView: NSView?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(_ title: String, detail text: String = "", branded: Bool = false) {
        self.branded = branded
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 240), styleMask: [.borderless, .docModalWindow],
            backing: .buffered,
            defer: false)
        self.title = title
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        if let contentView { prepareSheet(contentView) }
        surface = WindowSurface(in: self)
        if #available(macOS 26, *), let glass = surface.backdrop as? NSGlassEffectView {
            glass.style = .clear
        }
        mark.setAccessibilityElement(false)
        mark.imageScaling = .scaleProportionallyUpOrDown
        heading.stringValue = title
        heading.font = xInterfaceFont(18, .semibold)
        detail.stringValue = text
        detail.font = xInterfaceFont(13, .regular)
        detail.isSelectable = true
        for field in [heading, detail] {
            field.alignment = .center
            field.lineBreakMode = .byWordWrapping
            field.maximumNumberOfLines = 0
        }
    }

    private var sheetBacking: NSVisualEffectView? {
        contentView?.superview?.subviews.compactMap { $0 as? NSVisualEffectView }.first { $0 !== contentView }
    }

    // AppKit snapshots the sheet inside beginSheet. Create the document-modal
    // frame up front and clip both surfaces before that first frame.
    private func prepareSheet(_ root: NSView) {
        clipPanel(root)
        guard let backing = sheetBacking else { return }
        if #available(macOS 26, *) { clipPanel(backing) } else { backing.isHidden = true }
    }

    private func clipPanel(_ view: NSView) {
        view.wantsLayer = true
        view.layer?.cornerRadius = Self.radius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
    }

    @discardableResult func addButton(withTitle title: String) -> NSButton {
        let button = ActionButton(title)
        button.tag = NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + buttons.count
        button.target = self
        button.action = #selector(choose(_:))
        if buttons.isEmpty {
            button.keyEquivalent = "\r"
            button.keyEquivalentModifierMask = []
        }
        buttons.append(button)
        return button
    }

    @objc private func choose(_ sender: NSButton) {
        guard sender.isEnabled else { return }
        dismiss(with: .init(rawValue: sender.tag), animated: true)
    }
    override func cancelOperation(_ sender: Any?) {
        dismiss(with: .cancel)
    }

    private enum Phase { case opening, presented, closing }
    private var phase = Phase.opening

    // AppKit animates the sheet independently of its parent. The stationary
    // blur and terminal cutout must only exist while the sheet is at rest.
    private func transition(_ change: () -> Void) {
        guard !xMotionEnabled() else { return change() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            change()
        }
    }

    func dismiss(with response: NSApplication.ModalResponse, animated: Bool = false) {
        guard phase != .closing, finishChild != nil || sheetParent != nil else { return }
        phase = .closing
        if animated && beginDissolve(completion: { [weak self] in
            self?.alphaValue = 0
            self?.finishDismissal(response, dissolved: true)
        }) {
            ignoresMouseEvents = true
            animationBehavior = .none
        } else {
            finishDismissal(response, dissolved: false)
        }
    }

    private func finishDismissal(_ response: NSApplication.ModalResponse, dissolved: Bool) {
        if let finish = finishChild {
            finishChild = nil
            finish(response)
            return
        }
        guard let host = sheetParent else { return }
        removeHostBlur()
        if dissolved {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                host.endSheet(self, returnCode: response)
            }
        } else {
            sheetBacking?.alphaValue = 1
            transition { host.endSheet(self, returnCode: response) }
        }
    }

    override func performClose(_ sender: Any?) { dismiss(with: .cancel, animated: true) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            cancelOperation(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // Only carry the wallpaper through the sheet dimmer, never the terminal grid.
    private func updateWallpaper(_ theme: WindowTheme) {
        guard !theme.solid, let host = ownerWindow, let source = host.dialogWallpaper,
            let image = source.contents, source.opacity > 0, (source.superlayer?.opacity ?? 1) > 0,
            let size = host.contentView?.bounds.size,
            let root = contentView, let layer = root.layer
        else {
            wallpaperLayer?.removeFromSuperlayer()
            wallpaperLayer = nil
            return
        }
        // Limit the contribution of bright wallpaper to keep text legible.
        let strength = min(0.28, source.opacity * (source.superlayer?.opacity ?? 1))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let photo = wallpaperLayer ?? CALayer()
        if wallpaperLayer == nil {
            photo.contentsGravity = source.contentsGravity
            if let blur = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 6]) {
                photo.filters = [blur]
            }
            layer.insertSublayer(photo, at: 0)
            wallpaperLayer = photo
        }
        positionWallpaper(photo, in: root.bounds, hostSize: size)
        photo.contents = image
        photo.opacity = strength
        layer.backgroundColor = theme.background.withAlphaComponent(CGFloat(strength) * 2.5).cgColor
    }

    private func positionWallpaper(_ photo: CALayer, in bounds: CGRect, hostSize size: CGSize) {
        photo.frame = CGRect(
            x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
            width: size.width, height: size.height)
    }

    // Keep the live window behind a sheet visible as light and colour only.
    // Filter the covered region on its own side of the window boundary.
    private func updateHostBlur(_ theme: WindowTheme) {
        guard !theme.solid, wallpaperLayer == nil, phase == .presented, let host = ownerWindow,
            let canvas = host.contentView
        else {
            removeHostBlur()
            return
        }
        if hostBlur != nil {
            positionHostBlur()
            return
        }
        guard let blur = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: Self.blurRadius]) else {
            return
        }
        let view = NSView()
        view.setAccessibilityElement(false)
        clipPanel(view)
        view.backgroundFilters = [blur]
        canvas.addSubview(view, positioned: .above, relativeTo: nil)
        hostBlur = view
        NotificationCenter.default.addObserver(
            self, selector: #selector(positionHostBlur), name: NSWindow.didMoveNotification, object: self)
        positionHostBlur()
    }

    @objc private func positionHostBlur() {
        guard let view = hostBlur, let canvas = view.superview, let host = ownerWindow, sheetParent === host else {
            return
        }
        // AppKit pins tall sheets to the top of small windows rather than centering them.
        view.frame = canvas.convert(host.convertFromScreen(frame), from: nil)
        #if TERMINAL
        (canvas as? WindowTint)?.setGlassRegion(view.frame, radius: Self.radius)
        #endif
    }

    private func removeHostBlur() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: self)
        #if TERMINAL
        (hostBlur?.superview as? WindowTint)?.setGlassRegion(nil, radius: Self.radius)
        #endif
        hostBlur?.removeFromSuperview()
        hostBlur = nil
    }

    @objc private func hostResized() {
        positionHostBlur()
        guard let photo = wallpaperLayer, let bounds = contentView?.bounds,
            let size = ownerWindow?.contentView?.bounds.size
        else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        positionWallpaper(photo, in: bounds, hostSize: size)
        CATransaction.commit()
    }

    @available(macOS 26, *)
    private func configureTransmission(_ theme: WindowTheme, backing: NSVisualEffectView) {
        updateHostBlur(theme)
        backing.alphaValue = hostBlur == nil ? 1 : 0.18
        if let glass = surface.backdrop as? NSGlassEffectView, let root = contentView {
            let outset: CGFloat = hostBlur == nil ? 2 : 1
            glass.frame = root.bounds.insetBy(dx: -outset, dy: -outset)
            glass.cornerRadius = Self.radius + outset
            #if compiler(>=6.4)
            if #available(macOS 27, *) { glass.effectIsInteractive = hostBlur != nil && xMotionEnabled() }
            #endif
        }
    }

    func applyTheme(_ theme: WindowTheme, icon: String?) {
        surface.apply(theme)
        let wash = theme.background.blended(withFraction: 0.04, of: theme.accent) ?? theme.background
        // The panel has rounded, transparent corners even in solid mode.
        isOpaque = false
        backgroundColor = .clear
        contentView?.layer?.backgroundColor = theme.solid ? theme.background.cgColor : nil
        updateWallpaper(theme)
        // Changing the window background resets AppKit's sheet material.
        if finishChild != nil {
            sheetBacking?.isHidden = true
            if #available(macOS 26, *), let glass = surface.backdrop as? NSGlassEffectView, let root = contentView {
                glass.style = .regular
                glass.frame = root.bounds.insetBy(dx: -2, dy: -2)
                glass.cornerRadius = Self.radius + 2
                glass.tintColor = theme.accent.withAlphaComponent(0.05)
            }
            surface.veil.layer?.backgroundColor = wash.withAlphaComponent(theme.dark ? 0.4 : 0.48).cgColor
        } else if #available(macOS 26, *), let backing = sheetBacking {
            configureTransmission(theme, backing: backing)
            backing.isHidden = theme.solid
            backing.material = .hudWindow
            backing.blendingMode = .behindWindow
            backing.state = .active
            surface.veil.layer?.backgroundColor = wash.withAlphaComponent(theme.dark ? 0.16 : 0.12).cgColor
        }
        heading.textColor = theme.foreground
        detail.textColor = theme.foreground.withAlphaComponent(theme.solid ? 1 : 0.8)
        if branded { mark.image = xAppIcon(icon, 64) }
        for case let button as ActionButton in buttons {
            button.theme = theme
            button.needsDisplay = true
        }
        func tint(_ view: NSView) {
            if let field = view as? XSTCapsuleField {
                field.theme = theme
            } else if let box = view as? NSBox, let secure = box.contentView?.subviews.first as? NSSecureTextField {
                secure.textColor = theme.foreground
                box.fillColor = theme.foreground.withAlphaComponent(0.09)
            } else if let label = view as? NSTextField, !label.isEditable && label.textColor != .systemRed {
                label.textColor = theme.foreground
            }
            if !(view is NSControl) { for child in view.subviews { tint(child) } }
        }
        if let accessoryView { tint(accessoryView) }
    }

    func present(
        on host: NSWindow?, focus: NSView? = nil, completionHandler: ((NSApplication.ModalResponse) -> Void)? = nil
    ) {
        guard let root = contentView else { return }
        if buttons.isEmpty { addButton(withTitle: XText("好", "OK")) }
        ownerWindow = host as? XSTWindow
        if let host {
            NotificationCenter.default.addObserver(
                self, selector: #selector(hostResized), name: NSWindow.didResizeNotification, object: host)
        } else {
            finishChild = { [weak self] response in
                NSApp.stopModal(withCode: response)
                self?.orderOut(nil)
            }
        }
        var config = ownerWindow?.dialogConfig
        #if TERMINAL
            if let tool = host as? ToolWindow { config = tool.dialogConfig }
        #endif
        animationConfig = config
        let mode = (host?.effectiveAppearance ?? NSApp.effectiveAppearance).bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
        let colors = config?.colors() ?? xThemePresets(mode)["Codex"] ?? [:]
        let margin: CGFloat = 24
        let widths = buttons.map {
            max(84, ceil($0.title.size(withAttributes: [.font: $0.font ?? xInterfaceFont(13, .medium)]).width) + 32)
        }
        let rowWidth = widths.reduce(0, +) + CGFloat(buttons.count - 1) * 8
        let maxWidth = min(500, (host?.screen?.visibleFrame.width ?? 720) - 64)
        let column = rowWidth + 2 * margin > maxWidth
        let width = max(380, (accessoryView?.frame.width ?? 0) + 2 * margin, column ? 0 : rowWidth + 2 * margin)
        let inner = width - 2 * margin
        var y: CGFloat = 20
        var x = (width - rowWidth) / 2
        for (button, w) in zip(buttons, widths).reversed() {
            button.frame = NSRect(x: column ? margin : x, y: y, width: column ? inner : w, height: 34)
            root.addSubview(button)
            if column { y += 42 } else { x += w + 8 }
        }
        y += column ? 12 : 54
        if let accessoryView {
            accessoryView.setFrameOrigin(NSPoint(x: (width - accessoryView.frame.width) / 2, y: y))
            root.addSubview(accessoryView)
            y += accessoryView.frame.height + 14
        }
        for label in [detail, heading] where !label.stringValue.isEmpty {
            label.preferredMaxLayoutWidth = inner
            let height = ceil(
                label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner, height: 10000)).height ?? 20)
            let limit: CGFloat = label === heading ? 80 : 160
            if height > limit {
                let scroll = NSScrollView(frame: NSRect(x: margin, y: y, width: inner, height: limit))
                scroll.hasVerticalScroller = true
                scroll.scrollerStyle = .overlay
                scroll.borderType = .noBorder
                scroll.drawsBackground = false
                label.alignment = .natural
                label.preferredMaxLayoutWidth = inner - 14
                let documentHeight = ceil(
                    label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner - 14, height: 10000)).height
                        ?? height)
                label.frame = NSRect(x: 0, y: 0, width: inner - 14, height: documentHeight)
                scroll.documentView = label
                root.addSubview(scroll)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: label.isFlipped ? 0 : documentHeight - limit))
                y += limit
            } else {
                label.frame = NSRect(x: margin, y: y, width: inner, height: height)
                root.addSubview(label)
                y += height
            }
            y += 8
        }
        if branded {
            mark.frame = NSRect(x: (width - 64) / 2, y: y + 4, width: 64, height: 64)
            root.addSubview(mark)
            y += 72
        }
        setContentSize(NSSize(width: width, height: y + 16))
        let theme = WindowTheme(colors)
        applyTheme(theme, icon: config?.values["appIcon"] as? String)
        initialFirstResponder = focus ?? buttons.first
        guard let host else {
            phase = .presented
            hasShadow = true
            center()
            return
        }
        #if TERMINAL
            if let tool = host as? ToolWindow, let canvas = tool.contentView {
                // AppKit's document-modal dimmer is rectangular on a borderless panel.
                // Keep the shade inside the rounded host and give the form its own live glass.
                let shade = NSView(frame: canvas.bounds)
                shade.wantsLayer = true
                shade.autoresizingMask = [.width, .height]
                shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.21).cgColor
                shade.setAccessibilityElement(false)
                canvas.addSubview(shade)
                finishChild = { [weak self, weak tool] response in
                    if let self {
                        NotificationCenter.default.removeObserver(
                            self, name: NSWindow.didResizeNotification, object: tool)
                        tool?.removeChildWindow(self)
                        self.orderOut(nil)
                    }
                    shade.removeFromSuperview()
                    completionHandler?(response)
                }
                let region = tool.screen?.visibleFrame ?? tool.frame
                let x = min(max(region.minX, tool.frame.midX - frame.width / 2), region.maxX - frame.width)
                let top = min(max(region.minY + frame.height, tool.frame.midY + frame.height / 2), region.maxY)
                setFrameTopLeftPoint(NSPoint(x: x, y: top))
                tool.addChildWindow(self, ordered: .above)
                phase = .presented
                applyTheme(theme, icon: config?.values["appIcon"] as? String)
                makeKeyAndOrderFront(nil)
                if let field = focus as? NSTextField {
                    field.selectText(nil)
                } else {
                    makeFirstResponder(focus ?? buttons.first)
                }
                xRevealContent(root, 0.15)
                return
            }
        #endif
        transition {
            host.beginSheet(self) { [self] result in
                NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: host)
                orderOut(nil)
                removeHostBlur()
                completionHandler?(result)
            }
        }
        guard phase == .opening else { return }
        phase = .presented
        if #available(macOS 26, *), let backing = sheetBacking {
            configureTransmission(theme, backing: backing)
        }
    }

    static func show(_ error: Error, on host: NSWindow?) {
        guard let host else { return }
        let reason = (error as NSError).localizedRecoverySuggestion ?? ""
        GlassDialog(error.localizedDescription, detail: reason).present(on: host)
    }
}

extension NSColor {
    var contrastingText: NSColor {
        guard let rgb = usingColorSpace(.sRGB) else { return .labelColor }
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance =
            0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.179 ? .black : .white
    }
}
