import AppKit

class XSTWindow: NSWindow {
    weak var dialogConfig: Config?
    weak var dialogWallpaper: CALayer?

    func refreshDialog(_ theme: WindowTheme) {
        (attachedSheet as? GlassDialog)?.applyTheme(theme, icon: dialogConfig?.values["appIcon"] as? String)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, event.clickCount == 2, attachedSheet == nil {
            let point = event.locationInWindow
            if point.y >= contentLayoutRect.maxY, point.y < frame.height {
                for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
                    if let button = standardWindowButton(kind),
                        NSPointInRect(point, button.convert(button.bounds, to: nil))
                    {
                        return super.sendEvent(event)
                    }
                }
                return performZoom(nil)
            }
        }
        super.sendEvent(event)
    }
}

// One material per window, behind the title bar and all interactive content.
@MainActor
struct WindowSurface {
    let backdrop: NSView
    let veil = NSView()

    init(in window: NSWindow) {
        let bounds = window.contentView?.bounds ?? .zero
        veil.wantsLayer = true
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: bounds.insetBy(dx: -10, dy: -10))
            glass.style = .regular
            glass.cornerRadius = 0
            veil.frame = glass.bounds
            glass.contentView = veil
            backdrop = glass
        } else {
            let frost = NSVisualEffectView(frame: bounds)
            frost.material = .menu
            frost.blendingMode = .behindWindow
            frost.state = .active
            veil.frame = frost.bounds
            veil.autoresizingMask = [.width, .height]
            frost.addSubview(veil)
            backdrop = frost
        }
        backdrop.autoresizingMask = [.width, .height]
        backdrop.setAccessibilityElement(false)
        window.contentView?.addSubview(backdrop, positioned: .below, relativeTo: nil)
    }

    func apply(_ theme: WindowTheme) {
        guard let window = backdrop.window else { return }
        window.appearance = NSAppearance(named: theme.dark ? .darkAqua : .aqua)
        (window as? XSTWindow)?.refreshDialog(theme)
        window.isOpaque = theme.solid
        window.backgroundColor = theme.solid ? theme.background : .clear
        backdrop.isHidden = theme.solid
        let wash =
            theme.background.blended(withFraction: theme.dark ? 0.055 : 0.045, of: theme.accent) ?? theme.background
        veil.layer?.backgroundColor = wash.withAlphaComponent(theme.dark ? 0.42 : 0.5).cgColor
    }
}

@MainActor
struct WindowTheme {
    let background: NSColor
    let foreground: NSColor
    let accent: NSColor
    let dark: Bool
    let solid: Bool

    init(_ colors: Profile) {
        background = xColor(colors["background"] as? String)
        foreground = xColor(colors["foreground"] as? String)
        accent = xColor(colors["accent"] as? String)
        dark =
            0.2126 * background.redComponent + 0.7152 * background.greenComponent + 0.0722 * background.blueComponent
            < 0.48
        let workspace = NSWorkspace.shared
        solid =
            workspace.accessibilityDisplayShouldReduceTransparency
            || workspace.accessibilityDisplayShouldIncreaseContrast
    }

    var terminalTint: NSColor {
        // A neutral shade keeps light themes from washing out over bright desktops.
        let base = dark ? background : background.blended(withFraction: 0.11, of: foreground) ?? background
        let tint = base.blended(withFraction: 0.045, of: accent) ?? base
        return tint.withAlphaComponent(dark ? 0.72 : 0.64)
    }

    var panel: NSColor {
        if solid { return background.blended(withFraction: dark ? 0.075 : 0.045, of: foreground) ?? background }
        return foreground.withAlphaComponent(dark ? 0.075 : 0.055)
    }
}

#if SETTINGS
final class SettingsWindow: XSTWindow {
    weak var hexField: NSTextField?
    weak var settingsSearch: NSSearchField?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let settingsSearch, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
            event.charactersIgnoringModifiers?.lowercased() == "f"
        {
            settingsSearch.selectText(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, let field = hexField, field.currentEditor() != nil,
            !NSPointInRect(field.convert(event.locationInWindow, from: nil), field.visibleRect)
        {
            makeFirstResponder(nil)
        }
        super.sendEvent(event)
    }
}
#endif

#if TERMINAL
import XstPlatform

final class WindowTint: NSView {
    // Keep the transparent content clipped by Core Animation's antialiased curve.
    private static let windowCornerRadius: CGFloat = 12
    let config: Config
    let wallpaper: Wallpaper
    let ground = CALayer()
    private let photo = CALayer()
    private(set) var surface: WindowSurface?

    init(window: NSWindow, config: Config, wallpaper: Wallpaper) {
        self.config = config
        self.wallpaper = wallpaper
        super.init(frame: window.contentView?.bounds ?? .zero)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.cornerRadius = Self.windowCornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        window.contentView = self
        (window as? XSTWindow)?.dialogWallpaper = photo

        // Keep the wallpaper at the exact window size. The glass extends past its edges.
        let canvas = NSView(frame: bounds)
        canvas.autoresizingMask = [.width, .height]
        canvas.wantsLayer = true
        canvas.setAccessibilityElement(false)
        addSubview(canvas)
        ground.frame = canvas.bounds
        ground.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        ground.masksToBounds = true
        ground.allowsGroupOpacity = true
        photo.frame = ground.bounds
        photo.autoresizingMask = ground.autoresizingMask
        photo.contentsGravity = .resizeAspectFill
        ground.addSublayer(photo)
        canvas.layer?.addSublayer(ground)
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { updateBackground() }

    func updateBackground() {
        guard let window else { return }
        let theme = WindowTheme(config.colors())
        let opacity = theme.solid ? 1 : (config.values["opacity"] as? NSNumber)?.floatValue ?? 1
        let useGlass = opacity > 0 && opacity < 1
        if useGlass && surface == nil { surface = WindowSurface(in: window) }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let material = surface?.backdrop {
            material.isHidden = !useGlass
            material.appearance = NSAppearance(named: theme.dark ? .darkAqua : .aqua)
            // Keep background text blurred at typical opacity. Fade to clear below 50%.
            material.alphaValue = min(1, CGFloat(opacity) * 2)
        }
        ground.backgroundColor = (useGlass ? theme.terminalTint : theme.background).cgColor
        ground.opacity = opacity
        photo.contents = wallpaper.image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        photo.opacity = (config.values["backgroundImageOpacity"] as? NSNumber)?.floatValue ?? 0.22
        (window as? XSTWindow)?.refreshDialog(theme)
    }

    // Expose the existing blurred desktop only inside a live glass sheet.
    // A fully opaque terminal must never reveal the desktop.
    func setGlassRegion(_ region: CGRect?, radius: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let region, !region.isEmpty, surface?.backdrop.isHidden == false,
            ground.opacity > 0, ground.opacity < 1
        else {
            ground.mask = nil
            return
        }
        let path = CGMutablePath()
        path.addRect(ground.bounds)
        path.addRoundedRect(in: region, cornerWidth: radius, cornerHeight: radius)
        let mask = ground.mask as? CAShapeLayer ?? CAShapeLayer()
        mask.frame = ground.bounds
        mask.fillRule = .evenOdd
        mask.path = path
        if ground.mask !== mask { ground.mask = mask }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

private final class TabGrip: CircularIconButton {
    private var press: NSPoint?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }
    override func mouseDown(with event: NSEvent) {
        press = event.locationInWindow
    }
    override func mouseDragged(with event: NSEvent) {
        guard let press, let workspace = (window as? TerminalWindow)?.workspace,
            workspace._tabs.count == 1, let tab = workspace._tabs.first else { return }
        let point = event.locationInWindow
        guard isHighlighted || paneDragThresholdReached(point.x - press.x, point.y - press.y, 1) != 0 else { return }
        isHighlighted = true
        workspace.reorderTab(tab, atEvent: event)
    }
    override func mouseUp(with event: NSEvent) {
        defer { cancelDrag() }
        guard isHighlighted, let workspace = (window as? TerminalWindow)?.workspace,
            workspace._tabs.count == 1, let tab = workspace._tabs.first else { return }
        workspace.reorderTab(tab, atEvent: event)
    }
    func cancelDrag() {
        press = nil
        isHighlighted = false
    }
}

final class TerminalWindow: XSTWindow {
    var workspace: Workspace?
    var tint: WindowTint?
    var releaseAccessory: NSTitlebarAccessoryViewController?
    private var gripAccessory: NSTitlebarAccessoryViewController?
    var tabGrip: NSView? { gripAccessory?.view }

    func cancelTabGrip() {
        (tabGrip as? TabGrip)?.cancelDrag()
    }

    func updateTabGrip(visible: Bool) {
        guard visible else {
            guard let gripAccessory else { return }
            cancelTabGrip()
            if let index = titlebarAccessoryViewControllers.firstIndex(of: gripAccessory) {
                removeTitlebarAccessoryViewController(at: index)
            }
            self.gripAccessory = nil
            return
        }
        if gripAccessory == nil {
            let grip = TabGrip(frame: NSMakeRect(0, 0, 32, 28))
            grip.isBordered = false
            grip.imagePosition = .imageOnly
            grip.image = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: nil)
            grip.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
                .mouseEnteredAndExited], owner: grip, userInfo: nil))
            let accessory = NSTitlebarAccessoryViewController()
            accessory.layoutAttribute = .right
            accessory.view = grip
            gripAccessory = accessory
            addTitlebarAccessoryViewController(accessory)
        }
        let hint = XText("拖到另一个窗口合并标签页", "Drag to another window to merge tabs")
        tabGrip?.toolTip = hint
        tabGrip?.setAccessibilityLabel(hint)
        if let config = dialogConfig {
            (tabGrip as? TabGrip)?.contentTintColor = xColor(config.colors()["foreground"] as? String)
        }
    }

    @objc func selectFromWindowMenu(_ sender: Any?) {
        deminiaturize(nil)
        makeKeyAndOrderFront(nil)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, event.clickCount == 2, let tabGrip,
            pointerInVisibleRect(tabGrip, event.locationInWindow) { return }
        if event.type == .keyDown, event.keyCode == 53 {
            cancelTabGrip()
            if workspace?.cancelTabDrag() == true { return }
        }
        super.sendEvent(event)
        guard isKeyWindow else { return }
        // Resolve the topmost control after AppKit dispatches tracking events.
        switch event.type {
        case .mouseMoved, .cursorUpdate, .mouseEntered, .leftMouseUp, .flagsChanged:
            let point = event.type == .flagsChanged ? mouseLocationOutsideOfEventStream : event.locationInWindow
            if let cursor = workspace?.searchCursorAtWindowPoint(point) {
                cursor.set()
            } else if event.type == .flagsChanged, let contentView, let parent = contentView.superview,
                let terminal = contentView.hitTest(parent.convert(point, from: nil)) as? Terminal
            {
                terminal.updateDirectoryCursor(event.modifierFlags)
            }
        default: break
        }
    }
}

extension App {
    private func downloadRing(_ fraction: Double) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            let track = NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5))
            track.lineWidth = 2.5
            NSColor.black.withAlphaComponent(0.25).setStroke()
            track.stroke()
            NSColor.black.setStroke()
            if fraction >= 1 {
                track.stroke()
            } else if fraction > 0 {
                let arc = NSBezierPath()
                arc.appendArc(
                    withCenter: NSPoint(x: 8, y: 8), radius: 6.5,
                    startAngle: 90, endAngle: 90 - 360 * fraction, clockwise: true)
                arc.lineWidth = track.lineWidth
                arc.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    func refreshReleaseButtons() {
        let image =
            updates.downloadPercent.map { downloadRing($0.doubleValue / 100) }
            ?? NSImage(
                systemSymbolName: updates.availabilitySymbol, accessibilityDescription: nil)
        for window in windows {
            guard updates.availableTag != nil else {
                if let accessory = window.releaseAccessory,
                    let index = window.titlebarAccessoryViewControllers.firstIndex(of: accessory)
                {
                    window.removeTitlebarAccessoryViewController(at: index)
                }
                window.releaseAccessory = nil
                continue
            }
            if window.releaseAccessory == nil, let image {
                let accessory = NSTitlebarAccessoryViewController()
                let button = NSButton(image: image, target: updates, action: #selector(Updates.showAvailableRelease))
                button.isBordered = false
                button.frame = NSRect(x: 0, y: 0, width: 32, height: 24)
                accessory.view = button
                accessory.layoutAttribute = .right
                window.addTitlebarAccessoryViewController(accessory)
                window.releaseAccessory = accessory
            }
            guard let button = window.releaseAccessory?.view as? NSButton else { continue }
            button.contentTintColor = xColor(config.colors()["accent"] as? String)
            button.image = image
            button.toolTip = updates.availabilityText
            button.setAccessibilityLabel(button.toolTip)
        }
    }
}
#endif
