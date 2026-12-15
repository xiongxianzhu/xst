import AppKit
import XstPlatform

enum DockSide { case left, right }

final class ToolWindow: NSPanel {
    weak var dialogConfig: Config?
    var dialog: GlassDialog? { childWindows?.compactMap { $0 as? GlassDialog }.first }
    override var canBecomeKey: Bool { false }
}

// One live material travels with the panel. It sits behind text and never participates in hit testing.
final class ToolSurface: NSView {
    let material: NSView
    var dissolving = false
    override func hitTest(_ point: NSPoint) -> NSView? { dissolving ? nil : super.hitTest(point) }
    init(panel: DockPanel) {
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 18
            glass.contentView = NSView()
            material = glass
        } else {
            let frost = NSVisualEffectView()
            frost.material = .menu
            frost.state = .active
            material = frost
        }
        super.init(frame: panel.bounds)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.masksToBounds = true
        material.frame = bounds.insetBy(dx: -2, dy: -2)
        material.autoresizingMask = [.width, .height]
        material.setAccessibilityElement(false)
        addSubview(material)
        panel.frame = bounds
        panel.autoresizingMask = [.width, .height]
        addSubview(panel)
    }
    required init?(coder: NSCoder) { nil }
    func apply(_ theme: WindowTheme, floating: Bool) {
        appearance = NSAppearance(named: theme.dark ? .darkAqua : .aqua)
        material.isHidden = theme.solid
        if #available(macOS 26, *), let glass = material as? NSGlassEffectView {
            glass.tintColor = theme.accent.withAlphaComponent(theme.dark ? 0.055 : 0.045)
            #if compiler(>=6.4)
                if #available(macOS 27, *) { glass.effectIsInteractive = !theme.solid && xMotionEnabled() }
            #endif
        } else if let frost = material as? NSVisualEffectView {
            frost.blendingMode = floating ? .behindWindow : .withinWindow
        }
    }
    func reveal(floating: Bool) {
        guard let layer else { return }
        layer.removeAnimation(forKey: "xst.tool")
        xRevealContent(self, 0.15)
        guard xMotionEnabled() else { return }
        let transition = CABasicAnimation(keyPath: floating ? "transform.scale" : "transform.translation.x")
        transition.fromValue = floating ? 0.97 : 14.0
        transition.toValue = floating ? 1.0 : 0.0
        transition.duration = 0.18
        transition.timingFunction = paneEase()
        layer.add(transition, forKey: "xst.tool")
    }
}

class DockPanel: NSView {
    var surface: ToolSurface? { superview as? ToolSurface }
    func mount(in workspace: Workspace) {
        let container = ToolSurface(panel: self)
        container.apply(theme, floating: false)
        workspace.addSubview(container)
    }
    override var isFlipped: Bool { true }
    weak var owner: Workspace?
    private(set) var floating: ToolWindow?
    private(set) var side: DockSide = .right
    private(set) var hasTabs = true
    private var floatingSize: NSSize?
    private weak var config: Config?
    private let dock = CircularIconButton()
    private let close = CircularIconButton()
    private let resources = CircularIconButton()
    private let codes = CircularIconButton()
    private let selectedGlass = XSTSelectionGlass(frame: .zero)
    let action = CircularIconButton()
    lazy var scroll = NSScrollView()
    var theme: WindowTheme!
    private var timer: Timer?
    var isOTP: Bool { self is OTPPanel }
    private var preview: DragOverlay?

    private(set) var panelWidth: CGFloat = 278
    var detached: Bool { floating != nil }
    init(owner: Workspace, config: Config) {
        self.owner = owner
        self.config = config
        super.init(frame: NSMakeRect(0, 0, 278, 480))
        wantsLayer = true
        layer?.contentsFormat = .RGBA8Uint
        if self is OTPPanel {
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.scrollerStyle = .overlay
            scroll.autohidesScrollers = true
            addSubview(scroll)
        }
        addSubview(selectedGlass)
        for (button, selector) in [
            (resources, #selector(switchTool(_:))), (codes, #selector(switchTool(_:))),
            (action, #selector(primary)), (dock, #selector(toggleDock)),
            (close, #selector(hidePanel)),
        ] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.target = self
            button.action = selector
            button.addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                    owner: button, userInfo: nil))
            addSubview(button)
        }
        theme = WindowTheme(config.colors())
    }
    required init?(coder: NSCoder) { nil }
    func apply(_ config: Config) {
        theme = WindowTheme(config.colors())
        surface?.apply(theme, floating: detached)
        floating?.appearance = NSAppearance(named: theme.dark ? .darkAqua : .aqua)
        floating?.dialog?.applyTheme(theme, icon: config.values["appIcon"] as? String)
        syncControls()
    }
    func icon(_ button: NSButton, _ symbol: String, _ label: String, _ active: Bool = false) {
        let size: CGFloat = button === close ? 11 : 13
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
        button.imageScaling = .scaleProportionallyDown
        button.contentTintColor =
            active
            ? (theme.dark ? theme.accent : theme.accent.blended(withFraction: 0.35, of: theme.foreground))
            : theme.foreground
        button.setAccessibilityLabel(label)
        button.toolTip = label
    }
    func syncControls() {
        icon(
            dock, detached ? (side == .left ? "sidebar.left" : "sidebar.right") : "rectangle.on.rectangle",
            detached
                ? (side == .left ? XText("吸附到左侧", "Dock left") : XText("吸附到右侧", "Dock right"))
                : XText("独立浮层", "Detach panel"))
        icon(close, "xmark", XText("隐藏面板", "Hide panel"))
        icon(resources, "waveform.path.ecg", XText("资源监控", "Resources"), !isOTP)
        icon(codes, isOTP ? "key.fill" : "key", XText("动态口令", "OTP"), isOTP)
        resources.setAccessibilitySelected(!isOTP)
        codes.setAccessibilitySelected(isOTP)
        selectedGlass.applyInk(theme.foreground, accent: theme.accent, dark: theme.dark)
        selectedGlass.isHidden = theme.solid || !hasTabs
        needsDisplay = true
    }
    func shareTabs(_ enabled: Bool) {
        guard hasTabs != enabled else { return }
        hasTabs = enabled
        resources.isHidden = !enabled && isOTP
        codes.isHidden = !enabled && !isOTP
        selectedGlass.isHidden = !enabled || theme.solid
        switchFill.isHidden = !enabled
        needsLayout = true
        window?.invalidateCursorRects(for: self)
    }
    func sharesPosition(with other: DockPanel) -> Bool {
        if let floating { return floating === other.floating }
        return !other.detached && side == other.side
    }
    override func layout() {
        super.layout()
        close.frame = NSMakeRect(bounds.width - 36, 6, 28, 28)
        dock.frame = close.frame.offsetBy(dx: -30, dy: 0)
        action.frame = dock.frame.offsetBy(dx: -30, dy: 0)
        resources.frame = NSMakeRect(10, 6, 30, 28)
        codes.frame = resources.frame.offsetBy(dx: hasTabs ? 31 : 0, dy: 0)
        selectedGlass.frame = (isOTP ? codes : resources).frame
        needsDisplay = true
    }
    private let switchFill = CALayer()
    private let heading = CATextLayer()
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        guard let layer else { return }
        let ink = theme.foreground
        let base = theme.background.blended(withFraction: theme.dark ? 0.055 : 0.025, of: ink) ?? theme.background
        layer.backgroundColor = base.withAlphaComponent(theme.solid ? 1 : theme.dark ? 0.46 : 0.56).cgColor
        if heading.superlayer == nil {
            layer.insertSublayer(switchFill, at: 0)
            layer.addSublayer(heading)
            heading.truncationMode = .end
        }
        heading.contentsScale = window?.backingScaleFactor ?? 2
        let label = isOTP ? XText("动态口令", "OTP") : XText("资源监控", "Resources")
        let title = heading.string as? NSAttributedString
        if title?.string != label || title?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor != ink {
            heading.string = NSAttributedString(
                string: label, attributes: [.font: xInterfaceFont(13, .semibold), .foregroundColor: ink])
        }
        let x: CGFloat = hasTabs ? 82 : 44
        heading.frame = convertToLayer(NSMakeRect(x, 11, min(88, max(0, bounds.width - x - 94)), 20))
        switchFill.backgroundColor =
            (theme.solid ? theme.accent : ink).withAlphaComponent(theme.solid ? 0.2 : 0.075).cgColor
        switchFill.frame = convertToLayer(theme.solid ? selectedGlass.frame : NSMakeRect(8, 4, 65, 32))
        switchFill.cornerRadius = switchFill.bounds.height / 2
    }
    @objc func primary() {}
    @objc func refresh() {}
    func pause() {
        timer?.invalidate()
        timer = nil
    }
    @objc private func hidePanel() {
        guard let owner, floating?.dialog == nil else { return }
        let last = floating?.contentView?.subviews.compactMap { $0 as? ToolSurface }.count == 1
        if let surface, let layer = surface.layer,
            CloseDust.play(self, config: config, glass: [layer], completion: { [self] in
                surface.dissolving = false
                stop()
            })
        {
            surface.dissolving = true
            layer.zPosition = 999
            if last {
                floating?.ignoresMouseEvents = true
                floating?.hasShadow = false
            }
        }
        owner.hideTool(self)
    }
    @objc private func switchTool(_ sender: NSButton) {
        let otp = sender === codes
        if hasTabs && otp != isOTP { owner?.showTool(otp: otp) }
    }
    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.5, target: self, selector: #selector(refresh), userInfo: nil, repeats: true)
        t.tolerance = 0.1
        timer = t
        RunLoop.main.add(t, forMode: .common)
        refresh()
    }
    private func leaveWindow() {
        guard let panel = floating else { return }
        if panel.contentView?.subviews.contains(where: { $0 is ToolSurface }) != true {
            panel.dialog?.cancelOperation(nil)
            panel.orderOut(nil)
        }
        floating = nil
    }

    func stop() {
        pause()
        preview?.removeFromSuperview()
        if surface?.dissolving == true { return }
        surface?.removeFromSuperview()
        leaveWindow()
        removeFromSuperview()
    }
    func place(on edge: DockSide) {
        guard let owner, let surface, floating?.dialog == nil else { return }
        surface.removeFromSuperview()
        leaveWindow()
        side = edge
        surface.autoresizingMask = []
        owner.addSubview(surface)
        syncControls()
        surface.apply(theme, floating: false)
        owner.arrangeTools(prefer: self)
    }
    func detach(joining other: ToolWindow? = nil) {
        guard let owner, let host = owner.window, let surface, floating?.dialog == nil, other?.dialog == nil else {
            return
        }
        let hostRect = window?.convertToScreen(convert(bounds, to: nil)) ?? host.frame
        let area = host.screen?.visibleFrame ?? host.frame
        let size = floatingSize ?? NSMakeSize(panelWidth, max(410, min(660, hostRect.height)))
        var rect = NSRect(origin: .zero, size: size)
        rect.size.width = min(rect.width, area.width)
        rect.size.height = min(rect.height, area.height)
        rect.origin.x = min(max(area.minX, hostRect.minX + (side == .left ? 24 : -24)), area.maxX - rect.width)
        rect.origin.y = min(max(area.minY, hostRect.maxY - rect.height - 20), area.maxY - rect.height)
        surface.removeFromSuperview()
        leaveWindow()
        let panel =
            other
            ?? ToolWindow(
                contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        if other == nil {
            panel.dialogConfig = config
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.contentView?.wantsLayer = true
            panel.contentView?.layer?.cornerRadius = 16
            panel.contentView?.layer?.cornerCurve = .continuous
            panel.contentView?.layer?.masksToBounds = true
        }
        floating = panel
        surface.frame = panel.contentView?.bounds ?? NSRect(origin: .zero, size: rect.size)
        surface.autoresizingMask = [.width, .height]
        panel.contentView?.addSubview(surface)
        panel.appearance = NSAppearance(named: theme.dark ? .darkAqua : .aqua)
        panel.orderFront(nil)
        syncControls()
        surface.apply(theme, floating: true)
        owner.arrangeTools(prefer: self)
    }
    @objc func toggleDock() {
        if detached { place(on: side) } else { detach() }
    }

    private var grip: NSRect {
        let x: CGFloat = hasTabs ? 74 : 42
        return NSMakeRect(x, detached ? 6 : 0, max(0, bounds.width - x - 96), detached ? 34 : 40)
    }
    private typealias Edge = NSCursor.FrameResizePosition
    private var edges: [(NSRect, Edge)] {
        let w = bounds.width
        let h = bounds.height
        if !detached {
            return side == .left ? [(NSMakeRect(w - 6, 0, 6, h), .right)] : [(NSMakeRect(0, 0, 6, h), .left)]
        }
        return [
            (NSMakeRect(0, 0, 9, 9), .topLeft), (NSMakeRect(w - 9, 0, 9, 9), .topRight),
            (NSMakeRect(0, h - 9, 9, 9), .bottomLeft), (NSMakeRect(w - 9, h - 9, 9, 9), .bottomRight),
            (NSMakeRect(9, 0, w - 18, 6), .top), (NSMakeRect(9, h - 6, w - 18, 6), .bottom),
            (NSMakeRect(0, 9, 6, h - 18), .left), (NSMakeRect(w - 6, 9, 6, h - 18), .right),
        ]
    }
    func pointer(at point: NSPoint) -> NSCursor {
        if let (_, edge) = edges.first(where: { $0.0.contains(point) }) {
            return .frameResize(position: edge, directions: .all)
        }
        return grip.contains(point) ? .openHand : .arrow
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(grip, cursor: .openHand)
        for (rect, edge) in edges { addCursorRect(rect, cursor: .frameResize(position: edge, directions: .all)) }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        if bounds.contains(p) && (grip.contains(p) || edges.contains(where: { $0.0.contains(p) })) { return self }
        return super.hitTest(point)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func resize(_ edge: Edge, from start: NSRect, dx: CGFloat, dy: CGFloat) {
        guard let floating else {
            panelWidth = min(420, max(248, start.width + (side == .left ? dx : -dx)))
            owner?.needsLayout = true
            owner?.layoutSubtreeIfNeeded()
            return
        }
        var frame = start
        let left = edge == .left || edge == .topLeft || edge == .bottomLeft
        let top = edge == .top || edge == .topLeft || edge == .topRight
        if edge != .top && edge != .bottom {
            frame.size.width = max(248, start.width + (left ? -dx : dx))
            if left { frame.origin.x = start.maxX - frame.width }
        }
        if edge != .left && edge != .right {
            frame.size.height = max(170, start.height + (top ? dy : -dy))
            if !top { frame.origin.y = start.maxY - frame.height }
        }
        floatingSize = frame.size
        floating.setFrame(frame, display: true)
    }

    // The moving panel can cover the entire destination preview. Show the
    // direction on the panel itself, without intercepting the drag.
    private func dockHint(_ side: DockSide) -> NSView {
        let hint = DragOverlay()
        let fill = theme.accent
        let label = NSTextField(
            labelWithString: side == .left
                ? XText("松开吸附到左侧", "Release to dock left")
                : XText("松开吸附到右侧", "Release to dock right"))
        label.font = xInterfaceFont(12, .semibold)
        label.textColor = fill.contrastingText
        label.sizeToFit()
        let icon = NSImageView()
        icon.image = NSImage(
            systemSymbolName: side == .left ? "sidebar.left" : "sidebar.right",
            accessibilityDescription: nil)
        icon.contentTintColor = label.textColor
        // Use the status/host row, below the cursor and clear of the first OTP action.
        let height: CGFloat = isOTP ? 28 : 32
        hint.frame = NSMakeRect(10, isOTP ? 40 : 41, bounds.width - 20, height)
        let start = floor((hint.bounds.width - label.frame.width - 22) / 2)
        hint.wantsLayer = true
        hint.layer?.cornerRadius = height / 2
        hint.layer?.backgroundColor = fill.cgColor
        icon.frame = NSMakeRect(start, (height - 16) / 2, 16, 16)
        label.setFrameOrigin(NSPoint(x: start + 22, y: (height - label.frame.height) / 2))
        hint.addSubview(icon)
        hint.addSubview(label)
        addSubview(hint, positioned: .above, relativeTo: nil)
        xRevealContent(hint, 0.12)
        return hint
    }

    override func mouseDown(with event: NSEvent) {
        guard let owner, let host = owner.window, let win = window else { return }
        let p = convert(event.locationInWindow, from: nil)
        let edge = edges.first(where: { $0.0.contains(p) })?.1
        guard edge != nil || grip.contains(p) else { return }
        let initial = win.convertPoint(toScreen: event.locationInWindow)
        let frame = win.convertToScreen(convert(bounds, to: nil))
        let cursor = edge.map { NSCursor.frameResize(position: $0, directions: .all) } ?? .closedHand
        var badge: NSView?
        cursor.push()
        defer {
            badge?.removeFromSuperview()
            NSCursor.pop()
            preview?.removeFromSuperview()
            preview = nil
            window?.invalidateCursorRects(for: self)
        }
        var dragging = false
        var snap: DockSide?
        var join: ToolWindow?
        while let next = NSApp.nextEvent(
            matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true)
        {
            if next.type == .leftMouseUp {
                if let snap { place(on: snap) } else if let join { detach(joining: join) }
                break
            }
            let point = next.window?.convertPoint(toScreen: next.locationInWindow) ?? NSEvent.mouseLocation
            let dx = point.x - initial.x
            let dy = point.y - initial.y
            guard dragging || hypot(dx, dy) >= 4 else { continue }
            if let edge {
                resize(edge, from: frame, dx: dx, dy: dy)
            } else {
                if !dragging && (!detached || hasTabs) { detach() }
                cursor.set()
                let x = frame.minX + dx
                let y = frame.maxY + dy - bounds.height
                floating?.setFrameOrigin(NSMakePoint(x, y))
                let pos = owner.convert(host.convertPoint(fromScreen: point), from: nil)
                let sibling = owner.companion(of: self)
                let prior = snap
                let inHost = (owner.bounds.minY...owner.bounds.maxY).contains(pos.y)
                let moving = owner.convert(host.convertFromScreen(floating?.frame ?? frame), from: nil)
                let zone = inHost ? toolDockZone(pos.x, moving.minX, moving.maxX, owner.bounds.width, 1) : ToolDockNone
                snap = zone == ToolDockLeft ? .left : zone == ToolDockRight ? .right : nil
                if snap == nil, let sibling, !sibling.detached, let rect = sibling.surface?.frame,
                    rect.contains(pos), pos.y > rect.maxY - 40
                {
                    snap = sibling.side
                }
                join = nil
                if let other = sibling?.floating, other !== floating, other.frame.contains(point),
                    other.dialog == nil, !inHost || min(abs(pos.x), abs(owner.bounds.width - pos.x)) > 54
                {
                    // Dropping on another floating panel still joins it outside the original edge strip.
                    snap = nil
                    join = other
                }
                if snap != prior {
                    badge?.removeFromSuperview()
                    badge = snap.map(dockHint)
                }
                if snap != nil || join != nil {
                    let parent = join?.contentView ?? owner
                    let rect = snap.map { owner.toolRect(for: self, side: $0) } ?? parent.bounds
                    if preview?.superview !== parent {
                        preview?.removeFromSuperview()
                        let hint = DragOverlay(frame: rect)
                        hint.wantsLayer = true
                        hint.layer?.cornerRadius = 16
                        hint.layer?.backgroundColor = theme.accent.withAlphaComponent(0.36).cgColor
                        parent.addSubview(hint)
                        xRevealContent(hint, 0.12)
                        preview = hint
                    }
                    preview?.frame = rect
                } else {
                    preview?.removeFromSuperview()
                    preview = nil
                }
            }
            dragging = true
        }
    }
}
