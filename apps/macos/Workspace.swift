import AppKit
import XstPlatform

let tabHeight: CGFloat = 32
let tabGap: CGFloat = 4
let tabMargin: CGFloat = 8
let tabBarHeight: CGFloat = 40
let tabPillHeight: CGFloat = 30
let tabFade: TimeInterval = 0.12
let searchHeight: CGFloat = 36
let searchInset: CGFloat = 4
let minimumCommandDuration: TimeInterval = 10
@MainActor func tabHintFont() -> NSFont {
    return NSFont.monospacedDigitSystemFont(ofSize: 11, weight: NSFont.Weight.medium)
}
@MainActor func tabSolidFill() -> Bool {
    let settings: NSWorkspace! = NSWorkspace.shared
    return settings.accessibilityDisplayShouldReduceTransparency || settings.accessibilityDisplayShouldIncreaseContrast
}
@MainActor func terminalLeaves(_ node: NSView?) -> [Terminal] {
    if let terminal = node as? Terminal { return [terminal] }
    return node?.subviews.flatMap(terminalLeaves) ?? []
}
@MainActor func pointerInVisibleRect(_ view: NSView!, _ mouse: NSPoint) -> Bool {
    // A view that does not clip its drawing can have a visibleRect larger than its bounds.
    let hitRect: NSRect = NSIntersectionRect(view.bounds, view.visibleRect)
    return NSPointInRect(view.convert(mouse, from: nil), hitRect)
}
// Split in workspace coordinates (origin at the lower left). Reserve the divider
// before rounding to backing pixels, just as NSSplitView does on release.
@MainActor func paneSlot(
    _ area: NSRect, _ vertical: Bool, _ first: Bool, _ ratio: CGFloat, _ divider: CGFloat, _ scale: CGFloat
) -> NSRect {
    let span: CGFloat = CGFloat(max(0, (vertical ? NSWidth(area) : NSHeight(area)) - divider))
    let length: CGFloat = round(span * ratio * scale) / scale
    var slot = NSRect.zero
    var rest = NSRect.zero
    NSDivideRect(
        area, &slot, &rest, first ? length : span - length,
        vertical ? (first ? NSRectEdge.minX : NSRectEdge.maxX) : (first ? NSRectEdge.maxY : NSRectEdge.minY))
    return slot
}
// Project the target after its sibling is removed, without resizing the live PTYs.
@MainActor func expandedTarget(_ root: NSView, _ target: Terminal, _ frame: NSRect) -> NSRect {
    var node = root
    var area = frame
    while node != target, let split = node as? NSSplitView, split.subviews.count == 2 {
        let a = split.subviews[0]
        let first = a == target || target.isDescendant(of: a)
        let span = (split.isVertical ? split.bounds.width : split.bounds.height) - split.dividerThickness
        let ratio = span > 0 ? (split.isVertical ? a.frame.width : a.frame.height) / span : 0.5
        area = paneSlot(
            area, split.isVertical, first, ratio, split.dividerThickness, split.window?.backingScaleFactor ?? 1)
        node = split.subviews[first ? 0 : 1]
    }
    return area
}
// Match Windows paneProgress: 1 - (1 - t)^3.
@MainActor func paneEase() -> CAMediaTimingFunction? {
    return CAMediaTimingFunction(controlPoints: 1.0 / 3, 1, 2.0 / 3, 1)
}
@MainActor func paneDragName(_ pane: Terminal) -> String {
    if let name = pane.paneTitle, !name.isEmpty { return name }
    if let name = pane.session.remoteHost?["name"] as? String ?? pane.remoteTitle() { return name }
    let path = pane.session.workingDirectory ?? pane.session.initialDirectory ?? ""
    let directory = path == NSHomeDirectory() ? "~" : (path as NSString).lastPathComponent
    let shell = (pane.session.shell as NSString).lastPathComponent
    return directory.isEmpty ? shell : shell + "  " + directory
}
// Animate only the presentation of the final layout. Never resize the PTY per frame.
@MainActor func animatePlacement(_ pane: NSView!, _ previous: NSRect, _ body: NSView!) {
    let final: NSRect = pane.convert(pane.bounds, to: body)
    if NSEqualRects(previous, final) {
        return
    }
    guard let parent = pane.superview, let layer = pane.layer else { return }
    let from: NSRect = parent.convertToLayer(parent.convert(previous, from: body))
    let to: NSRect = parent.convertToLayer(pane.frame)
    let move = CABasicAnimation(keyPath: "position")
    move.isAdditive = true
    move.fromValue = NSValue(point: NSMakePoint(NSMidX(from) - NSMidX(to), NSMidY(from) - NSMidY(to)))
    move.toValue = NSValue(point: NSZeroPoint)
    move.duration = 0.2
    move.timingFunction = paneEase()
    layer.add(move, forKey: "xst.place")
}
// Coalesce session teardown bursts. Give AppKit time
// to release detached views before asking malloc to return free pages.
@MainActor private var scheduled = false
@MainActor func reclaimClosedSessions() {
    if scheduled {
        return
    }
    scheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(400)) { () -> Void in
        scheduled = false
        DispatchQueue.global(qos: .utility).async { () -> Void in
            malloc_zone_pressure_relief(nil, 0)
        }
    }
}
// Tab controls and search actions share a circular fill without changing hit areas.
class CircularIconButton: NSButton {
    var closeIcon: Bool = false
    override var alignmentRectInsets: NSEdgeInsets {
        return NSEdgeInsets()
    }
    override func mouseEntered(with event: NSEvent) {
        self.hover = true
    }
    override func mouseExited(with event: NSEvent) {
        self.hover = false
    }
    override var focusRingType: NSFocusRingType {
        get { .none }
        set { super.focusRingType = .none }
    }
    var hover: Bool {
        get { _hover }
        set { setHover(newValue) }
    }
    private var _hover = false
    private func setHover(_ hover: Bool) {
        if _hover == hover {
            return
        }
        _hover = hover
        self.needsDisplay = true
    }
    override func draw(_ dirty: NSRect) {
        if self.isEnabled && self.window?.isKeyWindow == true
            && (_hover || self.isHighlighted || self.window?.firstResponder == self)
        {
            let size: CGFloat = self.closeIcon ? 20 : 28
            let circle: NSRect = NSMakeRect(NSMidX(self.bounds) - size / 2, NSMidY(self.bounds) - size / 2, size, size)
            let ink: NSColor! = self.contentTintColor ?? NSColor.labelColor
            ink.withAlphaComponent(self.isHighlighted ? 0.22 : 0.16).setFill()
            NSBezierPath(ovalIn: circle).fill()
        }
        super.draw(dirty)
    }
}
// A cached fill per tab, with one shared backdrop under the selected slot.
class TabFill: NSView {
    var tint: NSColor = .clear

    override func hitTest(_ point: NSPoint) -> NSView? {
        return nil
    }
    override func draw(_ dirty: NSRect) {
        let bounds: NSRect = self.bounds
        let radius: CGFloat = NSHeight(bounds) / 2
        let capsule = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        tint.setFill()
        capsule.fill()
    }
}
class TabButton: NSButton {
    var editing = false, unseenCompletion = false, showsHint = false
    var accent: NSColor = .controlAccentColor
    private var _press: NSPoint = .zero
    private var _tracking: Bool = false
    private var _dragging: Bool = false
    private var _current: Bool = false
    private var _fill: TabFill!
    var rename: (() -> Void)!
    var closeTab: (() -> Void)!
    var closeButton: CircularIconButton!
    var titleView: NSTextField!
    var current: Bool {
        get {
            return self._current
        }
        set {
            self._current = newValue
        }
    }
    var slot: NSRect = .zero
    var hoverBounds: NSRect {
        return NSInsetRect(self.bounds, 0, (tabHeight - tabPillHeight) / 2)
    }
    var hint: String!
    var ink: NSColor!
    var fill: TabFill! {
        get {
            return self._fill
        }
        set {
            self._fill = newValue
        }
    }
    var reorder: ((NSEvent?) -> Void)!
    func updateMaterial() {
        let hover: Bool = _hover && NSApp.isActive
        let strength: CGFloat = (hover && !_current) ? 0.44 : 0
        if tabSolidFill() {
            _fill.alphaValue = (_current || hover) ? 1 : 0
            return
        }
        if !xMotionEnabled() || (self.window == nil) {
            _fill.alphaValue = strength
            return
        }
        if _fill.alphaValue == strength {
            return
        }
        NSAnimationContext.runAnimationGroup(
            { (context: NSAnimationContext!) -> Void in
                context.duration = tabFade
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.fill.animator().alphaValue = strength
            }, completionHandler: nil)
    }
    var hover: Bool {
        get { _hover }
        set { setHover(newValue) }
    }
    private var _hover = false
    private func setHover(_ hover: Bool) {
        if _hover == hover {
            return
        }
        _hover = hover
        self.updateMaterial()
        self.updateCloseButton()
        self.needsDisplay = true
    }
    func updateCloseButton() {
        self.closeButton.isHidden = self.editing || !_hover || _dragging || !NSApp.isActive
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        if !self.closeButton.isHidden
            && NSPointInRect(self.convert(point, from: self.superview), self.closeButton.frame)
        {
            return self.closeButton
        }
        let hit: NSView! = super.hitTest(point)
        return (hit == self.titleView && !self.editing) ? self : hit
    }
    @objc func closeFromButton(_ sender: AnyObject!) {
        self.closeTab?()
    }
    override func draw(_ dirty: NSRect) {
        if self.window?.firstResponder == self || self.editing {
            let bounds = self.hoverBounds
            let radius: CGFloat = NSHeight(bounds) / 2
            self.accent.withAlphaComponent(0.22).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        if self.editing {
            return
        }
        if self.unseenCompletion {
            self.ink.setFill()
            NSBezierPath(ovalIn: NSMakeRect(12, floor(NSMidY(self.bounds) - 3), 6, 6)).fill()
        }
        if self.showsHint && self.closeButton.isHidden {
            let small: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key.font: tabHintFont(),
                NSAttributedString.Key.foregroundColor: self.ink.withAlphaComponent(0.78),
            ]
            let size: NSSize = self.hint.size(withAttributes: small)
            self.hint.draw(
                at: NSMakePoint(
                    NSWidth(self.bounds) - 12 - size.width, round((NSHeight(self.bounds) - size.height) / 2)),
                withAttributes: small)
        }
    }
    func cancelTracking() {
        _dragging = false
        _tracking = _dragging
        self.updateCloseButton()
    }
    override var mouseDownCanMoveWindow: Bool {
        return false
    }
    override func mouseDown(with event: NSEvent) {
        _press = event.locationInWindow
        _tracking = event.clickCount == 1
        _dragging = false
        self.sendAction(self.action, to: self.target)
        if event.clickCount == 2 {
            self.rename?()
        }
    }
    override func mouseDragged(with event: NSEvent) {
        if !_tracking {
            return
        }
        let point: NSPoint = event.locationInWindow
        if !_dragging && (paneDragThresholdReached(point.x - _press.x, point.y - _press.y, 1) == 0) {
            return
        }
        _dragging = true
        self.updateCloseButton()
        self.autoscroll(with: event)
        self.reorder?(event)
        self.needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        _tracking = false
        self.needsDisplay = true
        if _dragging {
            _dragging = false
            self.reorder?(event)
            self.updateCloseButton()
            self.needsDisplay = true
        }
    }
}
private func tabPath(_ path: String) -> String {
    let home = NSHomeDirectory()
    if path == home { return "~" }
    let local = path.hasPrefix(home + "/")
    let parts = path.dropFirst(local ? home.count : 0).split(separator: "/")
    guard let last = parts.last else { return "/" }
    let parents = parts.dropLast().map { $0.prefix($0.first == "." ? 2 : 1) + "/" }.joined()
    return (local ? "~/" : "/") + parents + last
}

@MainActor class SessionTab: NSObject {
    // Live PTY callbacks follow the tab when it moves between windows.
    weak var workspace: Workspace?
    var directory: String?, directoryLabel: String?
    var name: String!
    var needsDirectoryCheck: Bool = false
    var unseenCompletion: Bool = false
    var button: TabButton!
    var renamed: Bool = false
    var root: NSView!
    var active: Terminal!
}
// An entry remains after its predecessor exits so the in-place SSH pane still
// closes on exit. Regular SSH tabs retain their final output instead.
@MainActor class PaneReturn: NSObject {
    var previous: Terminal!
}
class PaneSplit: NSSplitView {
    override func setFrameSize(_ size: NSSize) {
        let previous: NSSize = self.bounds.size
        let oldSpan: CGFloat = (self.isVertical ? previous.width : previous.height) - self.dividerThickness
        let span: CGFloat = (self.isVertical ? size.width : size.height) - self.dividerThickness
        let preserve = self.subviews.count == 2 && oldSpan > 0 && span > 0 && oldSpan != span
        let first: NSRect = self.subviews.first?.frame ?? .zero
        let ratio: CGFloat = preserve ? (self.isVertical ? NSWidth(first) : NSHeight(first)) / oldSpan : 0.5
        super.setFrameSize(size)
        if preserve {
            self.layoutSubtreeIfNeeded()
            self.setPosition(span * ((ratio > 0 && ratio < 1) ? ratio : 0.5), ofDividerAt: 0)
        }
    }
}
// Both overlays ignore the pointer so targeting always uses the live split tree.
class DragOverlay: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        return nil
    }
}
class DropPreview: DragOverlay {
    private weak var _target: NSView?
    func showSlot(_ slot: NSRect, target: NSView!) {
        let samePane = _target == target
        if samePane && NSEqualRects(slot, self.frame) {
            return
        }
        _target = target
        let layer: CALayer! = self.layer
        let visible: CALayer! = layer.presentation() ?? layer
        let bounds: CGRect = visible.bounds
        let position: CGPoint = visible.position
        let opacity: CFloat = samePane ? visible.opacity : 0.07
        layer.removeAnimation(forKey: "xst.drop")
        self.frame = slot
        layer.opacity = 0.18
        if !xMotionEnabled() {
            return
        }
        // Start at the visible position on interruption. A different target fades
        // in locally instead of sweeping across unrelated panes.
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = opacity
        fade.toValue = 0.18
        var animations: [CAAnimation] = [fade]
        if samePane {
            let resize = CABasicAnimation(keyPath: "bounds")
            resize.fromValue = NSValue(rect: bounds)
            resize.toValue = NSValue(rect: layer.bounds)
            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = NSValue(point: position)
            move.toValue = NSValue(point: layer.position)
            animations.append(contentsOf: [resize, move])
        }
        let transition = CAAnimationGroup()
        transition.duration = Double(PanePreviewMs) / 1000.0
        for animation in animations {
            animation.duration = transition.duration
        }
        transition.animations = animations
        transition.timingFunction = paneEase()
        layer.add(transition, forKey: "xst.drop")
    }
}
class DragBadge: DragOverlay {
    required init?(coder: NSCoder) { nil }
    init?(name: String!, config: Config!, limit: CGFloat) {
        super.init(frame: NSZeroRect)
        let colors = config.colors()
        let ink = xColor(colors["foreground"] as? String)
        let label = NSTextField(labelWithString: name)
        label.font = xInterfaceFont(13, NSFont.Weight.medium)
        label.textColor = ink
        label.usesSingleLineMode = true
        label.lineBreakMode = NSLineBreakMode.byTruncatingTail
        label.sizeToFit()
        let width = min(min(220, limit - 8), NSWidth(label.frame) + 48)
        self.frame = NSMakeRect(0, 0, width, 30)
        self.wantsLayer = true
        self.layer?.cornerRadius = 15
        let glass = XSTSelectionGlass()
        glass.frame = self.bounds
        glass.applyInk(ink, accent: xColor(colors["accent"] as? String), dark: (config.themeName == "dark"))
        if #available(macOS 26, *), let material = glass.material as? NSGlassEffectView {
            material.style = .regular
        }
        self.addSubview(glass)
        if glass.isHidden {
            self.layer?.backgroundColor =
                xColor(colors["background"] as? String).blended(withFraction: 0.14, of: ink)?.cgColor
        }
        self.layer?.shadowColor = NSColor.black.cgColor
        self.layer?.shadowOpacity = 0.22
        self.layer?.shadowRadius = 6
        self.layer?.shadowOffset = CGSize(width: 0, height: -2)
        let icon = NSImageView(
            image: NSImage(systemSymbolName: "terminal.fill", accessibilityDescription: nil) ?? NSImage())
        icon.frame = NSMakeRect(10, 6, 18, 18)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.contentTintColor = ink
        self.addSubview(icon)
        let height: CGFloat = NSHeight(label.frame)
        label.frame = NSMakeRect(34, round((30 - height) / 2), max(0, width - 46), height)
        self.addSubview(label)
        self.setAccessibilityElement(false)
    }
    func follow(_ point: NSPoint) {
        guard let bounds = superview?.bounds else { return }
        let width: CGFloat = NSWidth(self.frame)
        let height: CGFloat = NSHeight(self.frame)
        var x: CGFloat = point.x + 12
        if x + width + 4 > NSWidth(bounds) {
            x = point.x - width - 12
        }
        var y: CGFloat = point.y - height - 10
        if y < 4 {
            y = point.y + 10
        }
        self.setFrameOrigin(
            NSMakePoint(
                max(4, min(round(x), NSWidth(bounds) - width - 4)), max(4, min(round(y), NSHeight(bounds) - height - 4))
            ))
    }
}
// Keep editor sizing out of NSSplitView's constraints. A long name must never
// push the divider or collapse the adjacent terminal.
class PaneTitleWell: NSBox {
    override func resize(withOldSuperviewSize oldSize: NSSize) {
        self.frame = NSInsetRect((self.superview as? Terminal)?.paneTitleRect ?? .zero, 0, 2)
    }
}
class Workspace: NSView, NSMenuItemValidation {
    private static var nextSound = 0.0, nextBounce = 0.0
    required init?(coder: NSCoder) { nil }
    private var _editingTab: SessionTab!
    private(set) var _titleField: NSTextField!
    private(set) var _paneTitleField: NSTextField!
    private(set) var _paneTitleWell: NSBox!
    private weak var _editingPane: Terminal?
    private var _config: Config!
    private var _shell: String!
    private var _query = ""
    private(set) var _searchBar: NSBox!
    private(set) var _searchWell: XSTSearchWell!
    private(set) var _searchField: NSSearchField!
    private(set) var _matchCount: NSTextField!
    private var _previousMatch: NSButton!
    private(set) var _nextMatch: NSButton!
    private weak var _searchedPane: Terminal?
    private var _searchScheduled: Bool = false
    private(set) var _tabs: [SessionTab] = []
    private var _current: SessionTab!
    private var canDragTab: Bool {
        _tabs.count > 1 || ((window?.delegate as? App)?.windows.count ?? 0) > 1
    }
    private var _body: NSView!
    private(set) var monitor: ResourceMonitor?
    var monitorSession: MonitorHost? { _current?.active?.monitorHost }
    var monitorSessions: [MonitorHost] {
        _tabs.flatMap { terminalLeaves($0.root) }.compactMap(\.monitorHost)
    }
    private(set) var otpPanel: OTPPanel?
    private weak var frontTool: DockPanel?
    private var tools: [DockPanel] { [monitor, otpPanel].compactMap { $0 } }
    func companion(of tool: DockPanel) -> DockPanel? {
        if tool === monitor { return otpPanel }
        return monitor
    }
    // Two minimum-width panels, four 6 pt margins, and a usable terminal between them.
    private static let twoToolWidth: CGFloat = 2 * (248 + 12) + 140
    func toolRect(for tool: DockPanel, side: DockSide) -> NSRect {
        let bar: CGFloat = _strip?.isHidden == false ? tabBarHeight : 0
        var room = max(0, bounds.width - 12)
        if let other = companion(of: tool), !other.detached && other.side != side && bounds.width >= Self.twoToolWidth {
            let budget = bounds.width - 24 - 140
            room = budget - min(other.panelWidth, budget / 2)
        }
        let width = min(tool.panelWidth, room)
        return NSMakeRect(side == .left ? 6 : bounds.width - width - 6, 6, width, max(0, bounds.height - bar - 12))
    }
    func arrangeTools(prefer panel: DockPanel? = nil) {
        let previous = frontTool
        frontTool = panel ?? tools.first(where: { !$0.isHidden }) ?? tools.first
        for tool in tools {
            let other = companion(of: tool)
            let together = other.map { tool.sharesPosition(with: $0) } ?? false
            tool.shareTabs(together)
            tool.isHidden = together && tool !== frontTool
            tool.surface?.isHidden = tool.isHidden
            if tool.isHidden {
                tool.pause()
            } else {
                tool.floating?.title = tool.isOTP ? XText("动态口令", "OTP") : XText("资源监控", "Resources")
                tool.start()
            }
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let tool = frontTool, previous !== tool || panel != nil { tool.surface?.reveal(floating: tool.detached) }
        if let active = _current?.active { window?.makeFirstResponder(active) }
    }
    func hideTool(_ tool: DockPanel) {
        tool.stop()
        if tool === monitor { monitor = nil } else { otpPanel = nil }
        arrangeTools()
    }
    func showTool(otp: Bool) {
        let tool: DockPanel
        if otp {
            let panel = otpPanel ?? OTPPanel(owner: self, config: _config)
            otpPanel = panel
            tool = panel
        } else {
            let panel = monitor ?? ResourceMonitor(owner: self, config: _config)
            monitor = panel
            tool = panel
        }
        if tool.detached {
            tool.window?.orderFront(nil)
        } else if tool.superview == nil {
            tool.mount(in: self)
            if let other = companion(of: tool), !other.detached {
                tool.place(on: other.side)
                return
            }
        }
        arrangeTools(prefer: tool)
    }
    @objc func toggleMonitor(_ sender: AnyObject?) {
        if let monitor { hideTool(monitor) } else { showTool(otp: false) }
    }
    @objc func toggleOTP(_ sender: AnyObject?) {
        if let otpPanel { hideTool(otpPanel) } else { showTool(otp: true) }
    }
    private var _buttons: NSView!
    private(set) var _strip: NSScrollView!
    private(set) var _selectedGlass: XSTSelectionGlass!
    private var _dragTab: SessionTab!
    private var dragPanel: NSPanel?
    private weak var mergeTarget: Workspace?
    private(set) var mergePreview: NSView?
    private var previewIndex: Int?
    private(set) var _panePreview: DropPreview!
    private(set) var _tabPreview: DropPreview!
    private(set) var _paneBadge: DragBadge!
    private(set) var _tabBadge: DragBadge!
    private(set) var _add: CircularIconButton!
    private var _remoteFiles: CircularIconButton!
    private var filesAccessory: NSTitlebarAccessoryViewController?
    private var _fileWindows: NSMapTable<Terminal, SFTPBrowser>!
    private var _paneReturns: NSMapTable<Terminal, PaneReturn>!
    private var _empty: (() -> Void)!
    var empty: (() -> Void)! {
        get {
            return self._empty
        }
        set {
            self._empty = newValue
        }
    }
    init?(config: Config!, shell: String!) {
        super.init(frame: NSMakeRect(0, 0, 840, 480))
        _config = config
        _shell = shell
        _tabs = []
        _body = NSView(frame: self.bounds)
        self.addSubview(_body)
        let notifications: NotificationCenter! = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            notifications.addObserver(self, selector: #selector(tabWindowChanged(_:)), name: name, object: NSApp)
        }
        for name in [
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didMoveNotification,
            NSWindow.didChangeOcclusionStateNotification,
        ] {
            notifications.addObserver(self, selector: #selector(tabWindowChanged(_:)), name: name, object: nil)
        }
    }
    func createTabStrip() {
        _strip = NSScrollView()
        _strip.drawsBackground = false
        _strip.borderType = .noBorder
        _buttons = NSView()
        _strip.documentView = _buttons
        _selectedGlass = XSTSelectionGlass()
        _buttons.addSubview(_selectedGlass)
        let clip: NSClipView! = _strip.contentView
        clip.postsBoundsChangedNotifications = true
        self.addSubview(_strip)
        _add = CircularIconButton(
            image: NSImage(systemSymbolName: "plus", accessibilityDescription: nil) ?? NSImage(), target: self,
            action: #selector(newTab(_:)))
        _add.isBordered = false
        self.addSubview(_add)
        _remoteFiles = CircularIconButton(
            image: NSImage(systemSymbolName: "folder", accessibilityDescription: nil) ?? NSImage(), target: self,
            action: #selector(openRemoteFiles(_:)))
        _remoteFiles.isBordered = false
        _remoteFiles.isHidden = true
        self.addSubview(_remoteFiles)
        let tracking: NSTrackingArea.Options = [
            NSTrackingArea.Options.activeInKeyWindow, NSTrackingArea.Options.mouseMoved,
            NSTrackingArea.Options.mouseEnteredAndExited, NSTrackingArea.Options.enabledDuringMouseDrag,
        ]
        clip.addTrackingArea(
            NSTrackingArea(rect: NSZeroRect, options: tracking.union(.inVisibleRect), owner: self, userInfo: nil))
        _add.addTrackingArea(
            NSTrackingArea(rect: NSMakeRect(0, 0, tabHeight, tabHeight), options: tracking, owner: self, userInfo: nil))
        _remoteFiles.addTrackingArea(
            NSTrackingArea(rect: NSZeroRect, options: tracking.union(.inVisibleRect), owner: self, userInfo: nil))
        let notifications: NotificationCenter! = NotificationCenter.default
        notifications.addObserver(
            self, selector: #selector(tabHoverChanged(_:)), name: NSView.boundsDidChangeNotification, object: clip)
    }
    override func layout() {
        super.layout()
        let bar: CGFloat = ((_strip == nil) || _strip.isHidden) ? 0 : tabBarHeight
        let docked = tools.filter { !$0.isHidden && !$0.detached }
        var left: CGFloat = 0
        var right = bounds.width
        for tool in docked {
            let rect = toolRect(for: tool, side: tool.side)
            tool.surface?.frame = rect
            if tool.side == .left { left = rect.maxX + 6 } else { right = rect.minX - 6 }
        }
        if docked.count == 2 && bounds.width < Self.twoToolWidth,
            let secondary = docked.first(where: { $0 !== frontTool })
        {
            // Two panels at their minimum widths no longer fit. Keep both accessible.
            DispatchQueue.main.async { [weak self, weak secondary] in
                guard let self, let secondary, self.bounds.width < Self.twoToolWidth, !secondary.detached,
                    !secondary.isHidden,
                    let other = self.companion(of: secondary), !other.detached, !other.isHidden
                else { return }
                secondary.detach()
            }
        }
        if bounds.width < 620 || right - left < 140 { left = 0; right = bounds.width }
        _body.frame = NSMakeRect(left, 0, right - left, max(0, bounds.height - bar))
        _remoteFiles?.isHidden = _current?.active?.hasFileTarget != true
        _remoteFiles?.isEnabled = _current?.active?.canOpenFiles == true
        guard let _strip, let _add, let _remoteFiles else {
            _current?.root?.frame = _body.bounds
            layoutSearchBar()
            return
        }
        let fileWidth: CGFloat = _remoteFiles.isHidden ? 0 : tabHeight + tabMargin
        _strip.frame = NSMakeRect(
            0, NSMaxY(_body.frame), max(0, NSWidth(self.bounds) - tabHeight - tabGap - tabMargin - fileWidth), bar)
        if filesAccessory == nil {
            _remoteFiles.frame = NSMakeRect(
                bar == 0 ? bounds.width - tabHeight - tabMargin : NSMaxX(_strip.frame) + tabGap,
                bar == 0 ? bounds.height - tabHeight : NSMaxY(_body.frame) + tabGap, tabHeight, tabHeight)
            _add.frame = NSOffsetRect(_remoteFiles.frame, fileWidth, 0)
        }
        self.layoutTabFrames()
        _current?.root?.frame = _body.bounds
        self.layoutSearchBar()
    }
    func layoutSearchBar() {
        if _searchBar == nil {
            return
        }
        let width: CGFloat = CGFloat(min(330, max(0, NSWidth(_body.bounds) - 8)))
        var gap: CGFloat = (_current.root is NSSplitView) ? 14 : searchInset
        for pane in terminalLeaves(_current.root) {
            if pane.paneTitle?.isEmpty == false
                && NSMaxY(pane.convert(pane.bounds, to: _body)) >= NSMaxY(_body.bounds) - 1
            {
                gap = 30
            }
        }
        _searchBar.frame = NSMakeRect(
            NSMaxX(_body.frame) - width - searchInset, NSMaxY(_body.frame) - gap - searchHeight, width, searchHeight)
    }
    func viewingCurrentTab() -> Bool {
        guard let window else { return false }
        return NSApp.isActive && window.isKeyWindow == true && window.isOnActiveSpace && window.isVisible == true
            && !window.isMiniaturized && (window.attachedSheet == nil)
    }
    func updateCompletionIndicator(_ tab: SessionTab!) {
        let name = tab.name ?? "xst"
        if tab == _current {
            self.window?.title = tab.unseenCompletion ? "●  ".appending(name) : name
        }
        let button = tab.button
        if button == nil {
            return
        }
        let detail: String! = tab.directory ?? name
        let status = XText("命令已结束", "Command finished")
        button?.unseenCompletion = tab.unseenCompletion
        button?.toolTip = tab.unseenCompletion ? String(format: "%@\n%@", detail, status) : detail
        button?.setAccessibilityLabel(
            tab.unseenCompletion ? String(format: XText("%@，%@", "%@, %@"), name, status) : name)
        button?.needsDisplay = true
    }
    func commandFinishedInTab(_ tab: SessionTab!, duration: TimeInterval) {
        let mode = _config.values["commandCompletionAlert"] as? String
        if duration < minimumCommandDuration || (tab == nil) || !_tabs.contains(tab) || mode == "off"
            || (tab == _current && self.viewingCurrentTab())
        {
            return
        }
        if !tab.unseenCompletion {
            tab.unseenCompletion = true
            self.updateCompletionIndicator(tab)
        }
        let background: Bool = !NSApp.isActive
        let sound: Bool = mode == "sound"
        if !background && !sound {
            return
        }
        // Each tab keeps its mark when several commands finish together. Coalesce system feedback.

        let now: TimeInterval = ProcessInfo.processInfo.systemUptime
        if background && now >= Self.nextBounce {
            Self.nextBounce = now + 2
            NSApp.requestUserAttention(.informationalRequest)
        }
        if sound && now >= Self.nextSound {
            Self.nextSound = now + 2
            NSSound.beep()
        }
    }
    func refreshTabs() {
        guard _current != nil else { return }
        let compact = _tabs.count == 1 && !_current.renamed && _editingTab == nil
        (window as? TerminalWindow)?.updateTabGrip(visible: compact && canDragTab)
        if _strip == nil && (!compact || _current.active.hasFileTarget) { createTabStrip() }
        _remoteFiles?.contentTintColor = xColor(_config.colors()["foreground"] as? String)
        _remoteFiles?.toolTip = XText("打开此连接的 SFTP 文件", "Open SFTP files for this connection")
        _remoteFiles?.setAccessibilityLabel(_remoteFiles?.toolTip)
        if let window = window as? TerminalWindow, let files = _remoteFiles {
            if compact && _current.active.hasFileTarget {
                if filesAccessory == nil {
                    files.removeFromSuperview()
                    files.frame = NSMakeRect(0, 0, 32, 28)
                    let accessory = NSTitlebarAccessoryViewController()
                    accessory.layoutAttribute = .right
                    accessory.view = files
                    filesAccessory = accessory
                    window.addTitlebarAccessoryViewController(accessory)
                }
            } else if let accessory = filesAccessory {
                if let index = window.titlebarAccessoryViewControllers.firstIndex(of: accessory) {
                    window.removeTitlebarAccessoryViewController(at: index)
                }
                filesAccessory = nil
                addSubview(files)
            }
        }
        if compact {
            self.updateCompletionIndicator(_current)
            if _strip != nil {
                _strip.isHidden = true
                _add.isHidden = true
                self.syncTabHover()
                self.needsLayout = true
            }
            self.layoutSubtreeIfNeeded()
            return
        }
        _strip.isHidden = false
        _add.isHidden = false
        _add.contentTintColor = xColor(_config.colors()["foreground"] as? String)
        _add.toolTip = XText("新标签页", "New Tab")
        _add.setAccessibilityLabel(_add.toolTip)
        let colors = _config.colors()
        let background = xColor(colors["background"] as? String)
        let ink = xColor(colors["foreground"] as? String)
        let accent = xColor(colors["accent"] as? String)
        let dark: Bool = (_config.themeName == "dark")
        let solid = tabSolidFill()
        let base: NSColor! = background.blended(withFraction: dark ? 0.13 : 0.1, of: ink)
        let tint: NSColor! = base.blended(withFraction: 0.065, of: accent)
        _selectedGlass.applyInk(ink, accent: accent, dark: dark)
        let jumps = xTabJumpCommands()
        for tab in _tabs {
            var b: TabButton! = tab.button
            if b == nil {
                b = TabButton(title: tab.name, target: self, action: #selector(clickTab(_:)))
                tab.button = b
                b.titleView = NSTextField(labelWithString: tab.name)
                b.titleView.alignment = NSTextAlignment.center
                b.titleView.isBordered = false
                b.titleView.isBezeled = false
                b.titleView.drawsBackground = false
                b.titleView.focusRingType = .none
                b.titleView.usesSingleLineMode = true
                b.titleView.setAccessibilityLabel(XText("标签标题", "Tab title"))
                b.addSubview(b.titleView)
                b.closeButton = CircularIconButton(
                    image: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil) ?? NSImage(), target: b,
                    action: #selector(TabButton.closeFromButton(_:)))
                b.closeButton.isBordered = false
                b.closeButton.isHidden = true
                b.closeButton.closeIcon = true
                b.closeButton.image = b.closeButton.image?.withSymbolConfiguration(
                    NSImage.SymbolConfiguration(pointSize: 10, weight: NSFont.Weight.semibold))
                b.addSubview(b.closeButton)
                b.closeTab = { [weak workspace = self, weak owner = tab] in
                    workspace?.requestClose(owner, fromButton: true)
                }
                b.wantsLayer = true
                b.rename = { [weak workspace = self] in
                    workspace?.renameTab(nil)
                }
                b.reorder = { [weak workspace = self, weak owner = tab] event in
                    workspace?.reorderTab(owner, atEvent: event)
                }
                b.fill = TabFill()
                b.fill.wantsLayer = true
                b.fill.alphaValue = 0
                b.fill.setAccessibilityElement(false)
                _buttons.addSubview(b.fill, positioned: .above, relativeTo: _selectedGlass)
                _buttons.addSubview(b)
            }
            b.titleView.lineBreakMode = tab.renamed ? .byTruncatingTail : .byTruncatingMiddle
            b.title = tab.name
            let closeTitle = String(format: XText("关闭标签页“%@”", "Close tab “%@”"), tab.name)
            b.closeButton.toolTip = closeTitle
            b.closeButton.setAccessibilityLabel(closeTitle)
            b.closeButton.contentTintColor = ink
            b.isBordered = false
            b.current = (tab == _current)
            b.focusRingType = .none
            b.ink = ink
            b.accent = accent
            b.fill.tint =
                solid ? tint.blended(withFraction: b.current ? 0.12 : 0, of: ink) ?? ink : ink.withAlphaComponent(0.16)
            b.fill.needsDisplay = true
            b.updateMaterial()
            b.font = xInterfaceFont(13, b.current ? NSFont.Weight.semibold : NSFont.Weight.regular)
            b.titleView.font = b.font
            b.titleView.textColor = b.current ? ink : ink.withAlphaComponent(0.86)
            if !b.editing {
                b.titleView.stringValue = b.title
            }
            b.tag = _tabs.firstIndex(of: tab) ?? 0
            self.updateCompletionIndicator(tab)
            b.setAccessibilityValue(b.current)
            let index: Int = b.tag
            let jump = index < 8 ? jumps[Int(index)] : tab == _tabs.last ? jumps.last : nil
            let binding = jump.map { xBinding($0, _config.values["shortcuts"]) } ?? [:]
            b.hint = (binding["key"] as? String)?.isEmpty == false ? xKeyLabel(binding) : ""
        }
        self.layoutTabFrames()
        self.needsLayout = true
        self.layoutSubtreeIfNeeded()
    }
    func syncTabHover() {
        guard _strip != nil, let window else { return }
        // Both buttons and the tab background use the same pointer position.
        var mouse: NSPoint = NSZeroPoint
        var hovered: TabButton! = nil
        var overAdd = false
        var overFiles = false
        if (_dragTab == nil) && _strip != nil && !_strip.isHidden && NSApp.isActive && window.isKeyWindow == true
            && window.isVisible == true && (window.attachedSheet == nil)
        {
            mouse = window.mouseLocationOutsideOfEventStream
            overAdd = pointerInVisibleRect(_add, mouse)
            overFiles = !_remoteFiles.isHidden && _remoteFiles.isEnabled && pointerInVisibleRect(_remoteFiles, mouse)
            if !overAdd && pointerInVisibleRect(_buttons, mouse) {
                var hit: NSView! = _buttons.hitTest(_buttons.superview?.convert(mouse, from: nil) ?? mouse)
                while hit != nil && hit != _buttons && !(hit is TabButton) {
                    hit = hit.superview
                }
                if hit is TabButton {
                    hovered = hit as? TabButton
                }
            }
            if (overAdd || overFiles || (hovered != nil))
                && NSWindow.windowNumber(at: window.convertPoint(toScreen: mouse), belowWindowWithWindowNumber: 0)
                    != window.windowNumber
            {
                overAdd = false
                overFiles = false
                hovered = nil
            }
        }
        _add.hover = overAdd
        if filesAccessory == nil { _remoteFiles.hover = overFiles }
        let opacity: CGFloat = ((hovered != nil) && hovered == _current.button) ? 1 : 0.9
        // Never fade the current glass out when changing tabs.
        if _selectedGlass.alphaValue != opacity {
            if xMotionEnabled() && !_selectedGlass.isHidden {
                NSAnimationContext.runAnimationGroup(
                    { (context: NSAnimationContext!) -> Void in
                        context.duration = tabFade
                        self._selectedGlass.animator().alphaValue = opacity
                    }, completionHandler: nil)
            } else {
                _selectedGlass.alphaValue = opacity
            }
        }
        for tab in _tabs {
            guard let button = tab.button else { continue }
            button.hover = (button == hovered)
            let close = button.closeButton
            close?.hover = button.hover && close?.isHidden == false && pointerInVisibleRect(close, mouse)
        }
    }
    @objc func tabHoverChanged(_ note: Notification!) {
        self.syncTabHover()
    }
    @objc func tabWindowChanged(_ note: Notification!) {
        if note.object as AnyObject? !== NSApp && note.object as AnyObject? !== self.window {
            return
        }
        if note.name == NSWindow.didResignKeyNotification || note.name == NSApplication.didResignActiveNotification {
            self.cancelTabDrag()
        }
        if _current?.unseenCompletion == true && self.viewingCurrentTab() {
            _current.unseenCompletion = false
            self.updateCompletionIndicator(_current)
        }
        self.syncTabHover()
    }
    override func mouseEntered(with event: NSEvent) {
        self.syncTabHover()
    }
    override func mouseExited(with event: NSEvent) {
        self.syncTabHover()
    }
    override func mouseMoved(with event: NSEvent) {
        self.syncTabHover()
    }
    func layoutTabFrames() {
        if (_strip == nil) || _strip.isHidden || (_tabs.count == 0) {
            return
        }
        var x = tabMargin
        let space: CGFloat = NSWidth(_strip.bounds) - 2 * tabMargin + tabGap
        let visible: CGFloat = CGFloat(min(_tabs.count, Int(max(1, floor(space / (104 + tabGap))))))
        // Round slot edges rather than each width so the last tab reaches the margin.
        let pitch = max(104 + tabGap, space / visible)
        let scale: CGFloat = self.window?.backingScaleFactor ?? 1
        var index: UInt = 0
        for t in _tabs {
            index += 1
            let next: CGFloat = tabMargin + round(CGFloat(index) * pitch * scale) / scale
            let width = next - x - tabGap
            t.button.slot = NSMakeRect(x, tabGap, width, tabHeight)
            t.button.closeButton.frame = NSMakeRect(width - 32, 2, 28, 28)
            t.button.frame = t.button.slot
            t.button.fill.frame = NSInsetRect(t.button.slot, 0, (tabHeight - tabPillHeight) / 2)
            let title: NSTextField! = t.button.titleView
            let hintWidth: CGFloat = CGFloat(
                ceil(t.button.hint.size(withAttributes: [NSAttributedString.Key.font: tabHintFont()]).width))
            t.button.showsHint = hintWidth > 0 && hintWidth + 20 <= (width - 40) / 2
            let inset: CGFloat = t.button.showsHint ? max(32, hintWidth + 20) : 32
            let height: CGFloat = CGFloat(ceil(title.intrinsicContentSize.height))
            title.frame = NSMakeRect(
                inset, floor((NSHeight(t.button.bounds) - height) / 2), max(0, width - 2 * inset), height)
            x = next
        }
        _buttons.frame = NSMakeRect(0, 0, x - tabGap + tabMargin, tabBarHeight)
        // Keep a single backdrop at the selected slot, including while reordering.
        let moved: Bool = !NSEqualRects(_selectedGlass.frame, _current.button.fill.frame)
        if moved {
            _selectedGlass.frame = _current.button.fill.frame
        }
        if moved && (_dragTab == nil) && _current?.button != nil {
            _buttons.scrollToVisible(NSInsetRect(_current.button.slot, -tabMargin, 0))
        }
        self.syncTabHover()
    }
    @objc func jumpToTab(_ sender: NSMenuItem!) {
        let index: Int = (sender.tag == 9) ? Int(_tabs.count) - 1 : sender.tag - 1
        if index >= 0 && index < Int(_tabs.count) {
            self.showTab(_tabs[index])
        }
    }
    @discardableResult func cancelTabDrag() -> Bool {
        (window as? TerminalWindow)?.cancelTabGrip()
        if _dragTab == nil {
            return false
        }
        _dragTab.button?.cancelTracking()
        dragPanel?.orderOut(nil)
        dragPanel = nil
        mergeTarget?.clearMergePreview()
        mergeTarget = nil
        _dragTab = nil
        _tabBadge?.removeFromSuperview()
        _tabBadge = nil
        _tabPreview?.removeFromSuperview()
        _tabPreview = nil
        self.syncTabHover()
        return true
    }
    func reorderTab(_ tab: SessionTab!, atEvent event: NSEvent!) {
        guard let from = _tabs.firstIndex(of: tab) else { return }
        guard tab === _current, canDragTab, let window else {
            cancelTabDrag()
            return
        }
        let drop = event.type == NSEvent.EventType.leftMouseUp
        if drop && _dragTab != tab {
            return
        }
        if _dragTab == nil {
            _dragTab = tab
            _tabBadge = DragBadge(name: tab.name, config: _config, limit: NSWidth(self.bounds))
            // Keep the source window key and let mouse events pass through the badge.
            let panel = NSPanel(contentRect: _tabBadge.bounds, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.ignoresMouseEvents = true
            panel.level = .floating
            panel.appearance = window.effectiveAppearance
            panel.contentView?.addSubview(_tabBadge)
            dragPanel = panel
            xRevealContent(_tabBadge, Double(PaneLiftMs) / 1000.0)
            self.syncTabHover()
        }
        let point: NSPoint = event.locationInWindow
        let screen = window.convertPoint(toScreen: point)
        let outside = !window.frame.contains(screen)
        if !drop, let panel = dragPanel {
            let area = NSScreen.screens.first { $0.frame.contains(screen) }?.visibleFrame ?? window.screen?.visibleFrame ?? window.frame
            let size = panel.frame.size
            let x = screen.x + size.width + 12 > area.maxX ? screen.x - size.width - 12 : screen.x + 12
            let y = screen.y - size.height - 10 < area.minY ? screen.y + 10 : screen.y - size.height - 10
            panel.setFrameOrigin(NSMakePoint(x, y))
            if !panel.isVisible { panel.orderFront(nil) }
        }
        if outside {
            _tabPreview?.removeFromSuperview()
            _tabPreview = nil
            let app = window.delegate as? App
            if drop {
                cancelTabDrag()
                app?.finishTabDrag(tab, from: self, screenPoint: screen)
            } else {
                let target = app?.tabTarget(at: screen, from: window)
                if mergeTarget !== target { mergeTarget?.clearMergePreview() }
                mergeTarget = target
                target?.previewMerge(tab, at: screen)
            }
            return
        }
        mergeTarget?.clearMergePreview()
        mergeTarget = nil
        var to = from
        if let strip = _strip, !strip.isHidden, pointerInVisibleRect(strip.contentView, point) {
            let x: CGFloat = _buttons.convert(point, from: nil).x
            var i: UInt = 0
            while i < _tabs.count {
                defer {
                    i += 1
                }
                if x < NSMaxX(_tabs[Int(i)].button.slot) + tabGap / 2 || i == _tabs.count - 1 {
                    to = Int(i)
                    break
                }
            }
        }
        if !drop {
            if to == from {
                _tabPreview?.removeFromSuperview()
                _tabPreview = nil
                return
            }
            let slot: NSRect = _tabs[Int(to)].button.fill.frame
            if _tabPreview == nil {
                _tabPreview = DropPreview(frame: slot)
                _tabPreview.setAccessibilityElement(false)
                _tabPreview.wantsLayer = true
                _tabPreview.layer?.cornerRadius = tabPillHeight / 2
                _tabPreview.layer?.backgroundColor = tab.button.accent.cgColor
                _buttons.addSubview(_tabPreview, positioned: .above, relativeTo: _selectedGlass)
            }
            _tabPreview.showSlot(slot, target: _buttons)
            return
        }
        cancelTabDrag()
        guard from != to else { return }
        let moving = Array(_tabs[min(from, to)...max(from, to)])
        let slots = moving.map { $0.button.frame }
        let glass: NSRect = _selectedGlass.frame
        _tabs.remove(at: from)
        _tabs.insert(tab, at: to)
        self.refreshTabs()
        if !xMotionEnabled() {
            return
        }
        var i: UInt = 0
        while i < moving.count {
            defer {
                i += 1
            }
            let button: TabButton! = moving[Int(i)].button
            animatePlacement(button, slots[Int(i)], _buttons)
            animatePlacement(button.fill, NSInsetRect(slots[Int(i)], 0, (tabHeight - tabPillHeight) / 2), _buttons)
        }
        animatePlacement(_selectedGlass, glass, _buttons)
    }
    // Move a tab without stopping its PTY or rebuilding its split hierarchy.
    @discardableResult
    func takeTab(_ tab: SessionTab) -> Bool {
        guard canDragTab, let index = _tabs.firstIndex(of: tab) else { return false }
        cancelTabDrag()
        if tab == _editingTab { finishRename(true) }
        if tab == _current {
            finishPaneTitle(true)
            if _tabs.count == 1 && _searchBar != nil { closeSearch(nil) }
        }
        _tabs.remove(at: index)
        tab.button?.fill?.removeFromSuperview()
        tab.button?.removeFromSuperview()
        tab.button = nil
        if _tabs.isEmpty {
            _current = nil
            tab.root.removeFromSuperview()
        } else if tab == _current {
            showTab(_tabs[min(index, _tabs.count - 1)])
        } else {
            refreshTabs()
        }
        return true
    }

    func closeWhenEmpty() {
        if _tabs.isEmpty { _empty?() }
    }

    func adoptTab(_ tab: SessionTab, at index: Int? = nil) {
        guard !_tabs.contains(tab) else { return }
        if let source = tab.workspace, source !== self {
            // Include hidden shells underneath nested SSH panes.
            for leaf in terminalLeaves(tab.root) {
                var current: Terminal? = leaf
                while let pane = current {
                    if let browser = source._fileWindows?.object(forKey: pane) {
                        if _fileWindows == nil { _fileWindows = NSMapTable.weakToStrongObjects() }
                        _fileWindows.setObject(browser, forKey: pane)
                        source._fileWindows.removeObject(forKey: pane)
                    }
                    guard let link = source._paneReturns?.object(forKey: pane) else { break }
                    if _paneReturns == nil { _paneReturns = NSMapTable.weakToStrongObjects() }
                    _paneReturns.setObject(link, forKey: pane)
                    source._paneReturns.removeObject(forKey: pane)
                    current = link.previous
                }
            }
        }
        tab.workspace = self
        _tabs.insert(tab, at: max(0, min(index ?? _tabs.count, _tabs.count)))
        tab.directoryLabel = nil
        showTab(tab)
        updateDirectory(tab)
    }

    func tabInsertionIndex(screenPoint: NSPoint) -> Int {
        guard let window else { return _tabs.count }
        let point = window.convertPoint(fromScreen: screenPoint)
        if let strip = _strip, !strip.isHidden {
            guard pointerInVisibleRect(strip, point) else { return _tabs.count }
            let x = _buttons.convert(point, from: nil).x
            return _tabs.firstIndex { x < $0.button.frame.midX } ?? _tabs.count
        }
        let local = convert(point, from: nil)
        return local.y >= bounds.maxY - tabBarHeight && local.x < bounds.midX ? 0 : _tabs.count
    }

    private func clearMergePreview() {
        mergePreview?.removeFromSuperview()
        mergePreview = nil
        previewIndex = nil
    }

    // Preview the resulting tab order without laying out or resizing the live PTYs.
    private func previewMerge(_ tab: SessionTab, at point: NSPoint) {
        let index = tabInsertionIndex(screenPoint: point)
        guard previewIndex != index else { return }
        clearMergePreview()
        let row = DragOverlay(frame: NSMakeRect(0, bounds.maxY - tabBarHeight, bounds.width, tabBarHeight))
        row.wantsLayer = true
        row.setAccessibilityElement(false)
        let theme = WindowTheme(_config.colors())
        row.layer?.backgroundColor = theme.background.cgColor
        let width = bounds.width - 2 * tabMargin + tabGap
        let count = min(_tabs.count + 1, max(2, Int(width / 108)))
        let start = min(max(0, index - count / 2), _tabs.count + 1 - count)
        let step = width / CGFloat(count)
        for i in start..<(start + count) {
            let incoming = i == index
            let entry = incoming ? tab : _tabs[i < index ? i : i - 1]
            let pill = TabFill(frame: NSMakeRect(tabMargin + CGFloat(i - start) * step, 5, step - tabGap, tabPillHeight))
            pill.tint = incoming ? theme.accent.withAlphaComponent(0.32) : theme.panel
            let title = NSTextField(labelWithString: entry.name)
            title.font = xInterfaceFont(13, incoming ? .semibold : .regular)
            title.textColor = theme.foreground
            title.alignment = .center
            title.lineBreakMode = .byTruncatingMiddle
            title.frame = pill.bounds.insetBy(dx: 8, dy: floor((tabPillHeight - title.intrinsicContentSize.height) / 2))
            pill.addSubview(title)
            row.addSubview(pill)
        }
        addSubview(row, positioned: .above, relativeTo: nil)
        mergePreview = row
        previewIndex = index
    }

    func showTab(_ tab: SessionTab!) {
        self.cancelTabDrag()
        self.finishPaneTitle(true)
        if _editingTab != nil {
            self.finishRename(true)
        }
        let target = tab.active
        let outgoing: NSView! = (_current != tab) ? _current?.root : nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if _current != tab {
            _current = tab
            tab.root.frame = _body.bounds
            _body.addSubview(tab.root)
        }
        // Transfer keyboard ownership before AppKit removes the old responder or hides the tab strip.
        self.window?.initialFirstResponder = target
        self.window?.makeFirstResponder(target)
        if self.viewingCurrentTab() {
            tab.unseenCompletion = false
        }
        self.refreshTabs()
        if self.window?.firstResponder != target {
            self.window?.makeFirstResponder(target)
        }
        // Commit the incoming grid and the selection together, without an empty frame.
        if let outgoing {
            tab.root.layoutSubtreeIfNeeded()
            for pane in terminalLeaves(tab.root) {
                pane.prepareVisibleFrame()
            }
            outgoing.removeFromSuperview()
        }
        CATransaction.commit()
    }
    @objc func clickTab(_ b: NSButton!) {
        let index = b.tag
        if index < _tabs.count && _tabs[Int(index)].button == b {
            self.showTab(_tabs[Int(index)])
        }
    }
    // Refresh even when a custom title suppresses automatic directory labels.
    private func refreshLogin(_ pane: Terminal, in tab: SessionTab) {
        let changed = pane.refreshLogin { [weak tab, weak pane] in
            guard let tab, let workspace = tab.workspace, let pane else { return }
            workspace.refreshLogin(pane, in: tab)
            if tab.active === pane { workspace.updateDirectory(tab) }
        }
        guard changed else { return }
        _fileWindows?.object(forKey: pane)?.close()
        _fileWindows?.removeObject(forKey: pane)
        if _current?.active === pane { refreshTabs() }
        monitor?.refresh()
    }
    func updateDirectory(_ tab: SessionTab!) {
        guard let tab, _tabs.contains(tab) else { return }
        refreshLogin(tab.active, in: tab)
        if tab.renamed || tab == _editingTab { return }
        let session = tab.active.session
        let remote = session.remoteHost?["name"] as? String ?? tab.active.remoteTitle()
        let program = remote == nil ? session.foregroundProgram : nil
        let path = program?.directory ?? session.workingDirectory ?? session.initialDirectory ?? NSHomeDirectory()
        let shell = session.shell.isEmpty ? (_shell ?? "xst") : session.shell
        let command = program?.name ?? (shell as NSString).lastPathComponent
        var base = remote ?? "\(command) \(tabPath(path))"
        if base.isEmpty { base = "xst" }
        if tab.directory == path && tab.directoryLabel == base { return }
        tab.directoryLabel = base
        // Keep suffixes stable when dragging. Only disambiguate names in this window.
        var taken = Set<String>()
        for t in _tabs {
            if t != tab, let name = t.name { taken.insert(name) }
        }
        var name = base
        var n: UInt = 2
        while taken.contains(name) {
            defer {
                n += 1
            }
            name = String(format: "%@ · %lu", base, UInt(n))
        }
        if tab.name != name || tab.directory != path {
            tab.directory = path
            tab.name = name
            self.refreshTabs()
        }
    }
    func scheduleDirectoryCheck(_ tab: SessionTab!) {
        if (tab == nil) || tab.needsDirectoryCheck {
            return
        }
        tab.needsDirectoryCheck = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(400)) {
            [weak owner = tab] in
            let entry = owner
            entry?.needsDirectoryCheck = false
            entry?.workspace?.updateDirectory(entry)
        }
    }
    func newPaneForTab(_ tab: SessionTab!) -> Terminal {
        let session = Session()
        let pane = Terminal(config: _config, session: session)
        pane.autoresizingMask = [NSView.AutoresizingMask.width, NSView.AutoresizingMask.height]
        pane.paneDrag = { [weak view = pane, weak owner = tab] event in
            owner?.workspace?.dragPane(view, event: event)
        }
        pane.renamePane = { [weak view = pane, weak owner = tab] in
            owner?.workspace?.editPaneTitle(view)
        }
        pane.addContextItems = { [weak view = pane, weak owner = tab] menu in
            owner?.workspace?.addContextItems(menu, pane: view)
        }
        pane.commandFinished = { [weak owner = tab] duration in
            owner?.workspace?.commandFinishedInTab(owner, duration: duration)
        }
        pane.focused = { [weak view = pane, weak owner = tab] in
            let workspace = owner?.workspace
            if (owner != nil) && view?.window != nil {
                // Split creation and removal can set tab.active before AppKit switches focus.
                let showingFiles = workspace?._remoteFiles?.isHidden == false
                owner?.active = view
                workspace?.monitor?.refresh()
                if showingFiles != (view?.hasFileTarget == true) {
                    workspace?.refreshTabs()
                }
                workspace?.bindSearchPane()
                view?.window?.initialFirstResponder = view
            }
            workspace?.scheduleDirectoryCheck(owner)
        }
        session.output = { [weak view = pane, weak owner = tab] bytes in
            view?.consume(bytes as Data)
            if owner?.active == view {
                owner?.workspace?.scheduleDirectoryCheck(owner)
            }
        }
        session.ended = { [weak view = pane, weak owner = tab] in
            owner?.workspace?.sessionEnded(view, tab: owner)
        }
        return pane
    }
    @discardableResult func start(_ pane: Terminal!) -> String? {
        return self.start(pane, shell: _shell)
    }
    @discardableResult func start(_ pane: Terminal!, shell: String!) -> String? {
        // A local tab can open before the settings helper's file change reaches the watcher.
        if pane.session.remoteHost == nil { _config.reload() }
        let error: String! = pane.session.start(shell, cols: pane.cols, rows: pane.rows, terminalProxy: _config.terminalProxy)
        if pane.session.remoteHost != nil {
            self.needsLayout = true
        }
        if let error {
            pane.consume(
                String(format: XText("无法启动 %@：%@", "Could not start %@: %@"), shell, error).data(
                    using: String.Encoding.utf8) ?? Data())
        }
        return error
    }
    func insertTabAfterCurrent(_ tab: SessionTab!) {
        tab.workspace = self
        let index = _current.flatMap { _tabs.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        _tabs.insert(tab, at: index)
    }
    @objc func newTab(_ sender: AnyObject!) {
        self.openRemoteHost(nil)
    }
    func openRemoteHost(_ profile: Profile?) {
        let tab = SessionTab()
        let source = _current?.active?.session
        tab.directory = source?.workingDirectory ?? source?.initialDirectory ?? NSHomeDirectory()
        let pane = self.newPaneForTab(tab)
        pane.session.remoteHost = profile
        pane.session.initialDirectory = tab.directory
        tab.root = pane
        tab.active = pane
        self.insertTabAfterCurrent(tab)
        self.updateDirectory(tab)
        self.showTab(tab)
        self.start(pane)
    }
    @objc func openRemoteFiles(_ sender: AnyObject!) {
        guard let pane = _current?.active, let window else { return }
        refreshLogin(pane, in: _current)
        guard pane.canOpenFiles else { return }
        let profile = pane.session.remoteHost
        let path = pane.session.controlPath
        if let path, !FileManager.default.fileExists(atPath: path) {
            let alert = GlassDialog(XText("请先在此标签页完成 SSH 登录。", "Finish signing in to SSH in this tab first."))
            alert.present(on: window)
            return
        }
        if _fileWindows == nil { _fileWindows = NSMapTable.weakToStrongObjects() }
        var browser = _fileWindows?.object(forKey: pane)
        if browser == nil {
            if let profile, let path {
                browser = SFTPBrowser(
                    config: _config, name: profile["name"] as? String, host: sshDestination(profile),
                    port: profile["port"] as? UInt ?? 0,
                    identityFile: (profile["identityFile"] as? NSString)?.expandingTildeInPath, controlPath: path)
            } else if let login = pane.commandLogin {
                browser = SFTPBrowser(
                    config: _config, name: nil, host: login.destination, port: UInt(login.port),
                    identityFile: nil, controlPath: nil, login: login)
            }
            _fileWindows.setObject(browser, forKey: pane)
        }
        guard let browser else { return }
        browser.showWindow(nil)
        browser.window?.makeKeyAndOrderFront(nil)
    }
    func replace(_ old: NSView!, with replacement: NSView!, inTab tab: SessionTab!) {
        // NSSplitView manages its children with constraints. A promoted root is frame-sized by _body.
        if tab.root === old { replacement.translatesAutoresizingMaskIntoConstraints = true }
        replacement.frame = old.frame
        replacement.autoresizingMask = [NSView.AutoresizingMask.width, NSView.AutoresizingMask.height]
        if old.superview != nil {
            old.superview?.replaceSubview(old, with: replacement)
        }
        if tab.root == old {
            tab.root = replacement
        }
    }
    func addContextItems(_ menu: NSMenu!, pane: Terminal!) {
        menu.addItem(NSMenuItem.separator())
        let rename: NSMenuItem! = menu.addItem(
            withTitle: XText("设置分屏标题…", "Set Pane Title…"), action: #selector(renameContextPane(_:)), keyEquivalent: "")
        rename.target = self
        rename.representedObject = pane
        let directions: [(String, NSRectEdge)] = [
            (XText("向左分屏", "Split Left"), .minX), (XText("向右分屏", "Split Right"), .maxX),
            (XText("向上分屏", "Split Up"), .maxY), (XText("向下分屏", "Split Down"), .minY),
        ]
        for (title, edge) in directions {
            let item = menu.command(title, #selector(splitContextPane(_:)), target: self)
            item.tag = Int(edge.rawValue)
            item.representedObject = pane
        }
        menu.addItem(NSMenuItem.separator())
        let title = XText("连接 SSH 主机", "Connect to SSH Host")
        let hosts = NSMenu(title: title)
        xStyleMenu(hosts)
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = hosts
        for (group, profiles) in groupedHosts(_config.remoteHosts) {
            let menu = group.isEmpty ? hosts : NSMenu(title: group)
            if !group.isEmpty {
                xStyleMenu(menu)
                hosts.addItem(withTitle: group, action: nil, keyEquivalent: "").submenu = menu
            }
            for profile in profiles {
                let item = menu.addItem(
                    withTitle: profile["name"] as? String ?? "", action: #selector(connectContextPane(_:)),
                    keyEquivalent: "")
                item.toolTip = sshDestination(profile)
                item.target = self
                item.representedObject = [pane, profile["id"]]
            }
        }
        if hosts.numberOfItems == 0 {
            hosts.addItem(withTitle: XText("暂无已保存的主机", "No saved hosts"), action: nil, keyEquivalent: "").isEnabled =
                false
        }
        menu.command(XText("动态口令", "OTP"), #selector(toggleOTP(_:)), target: self)
        menu.command(XText("资源监控", "Resource Monitor"), #selector(toggleMonitor(_:)), target: self)
        menu.command(XText("设置", "Settings"), #selector(App.settings(_:)), target: NSApp.delegate)
        menu.addItem(NSMenuItem.separator())
        let close: NSMenuItem! = menu.addItem(
            withTitle: XText("关闭当前终端", "Close This Terminal"), action: #selector(closeContextPane(_:)),
            keyEquivalent: "")
        close.target = self
        close.representedObject = pane
    }
    func containsCurrentPane(_ pane: Terminal!) -> Bool {
        return pane != nil && _current?.root != nil && (pane == _current.root || pane.isDescendant(of: _current.root))
    }
    @objc func renameContextPane(_ item: NSMenuItem!) {
        self.editPaneTitle(item.representedObject as? Terminal)
    }
    func applyPaneTitleColors() {
        if _paneTitleWell == nil {
            return
        }
        let colors = _config.colors()
        let ink = xColor(colors["foreground"] as? String)
        let base = xColor(colors["background"] as? String).blended(withFraction: 0.12, of: ink) ?? ink
        _paneTitleWell.fillColor = base.blended(withFraction: 0.075, of: xColor(colors["accent"] as? String)) ?? base
        _paneTitleField.textColor = ink
    }
    func editPaneTitle(_ pane: Terminal!) {
        if !self.containsCurrentPane(pane) {
            return
        }
        self.finishPaneTitle(true)
        if _searchBar != nil {
            self.closeSearch(nil)
        }
        self.window?.makeFirstResponder(pane)
        _editingPane = pane
        _paneTitleWell = PaneTitleWell(frame: NSInsetRect(pane.paneTitleRect, 0, 2))
        _paneTitleWell.boxType = .custom
        _paneTitleWell.titlePosition = .noTitle
        _paneTitleWell.borderWidth = 0
        _paneTitleWell.cornerRadius = 12
        _paneTitleWell.contentViewMargins = NSZeroSize
        _paneTitleField = NSTextField(string: pane.paneTitle ?? "")
        _paneTitleField.isBordered = false
        _paneTitleField.isBezeled = false
        _paneTitleField.drawsBackground = false
        _paneTitleField.focusRingType = .none
        _paneTitleField.usesSingleLineMode = true
        _paneTitleField.font = xInterfaceFont(12, NSFont.Weight.medium)
        self.applyPaneTitleColors()
        _paneTitleField.placeholderString = XText("分屏标题", "Pane title")
        _paneTitleField.setAccessibilityLabel(_paneTitleField.placeholderString)
        _paneTitleField.delegate = self
        _paneTitleField.alignment = NSTextAlignment.center
        pane.addSubview(_paneTitleWell, positioned: .above, relativeTo: nil)
        let content: NSView! = _paneTitleWell.contentView
        content.addSubview(_paneTitleField)
        let height: CGFloat = CGFloat(ceil(_paneTitleField.intrinsicContentSize.height))
        _paneTitleField.frame = NSMakeRect(
            10, floor((NSHeight(content.bounds) - height) / 2), max(1, NSWidth(content.bounds) - 20), height)
        _paneTitleField.autoresizingMask = NSView.AutoresizingMask.width
        pane.layoutSubtreeIfNeeded()
        self.window?.makeFirstResponder(_paneTitleField)
        let editor: NSText! = _paneTitleField.currentEditor()
        editor.selectedRange = NSMakeRange(0, editor.string.utf16.count)
    }
    func finishPaneTitle(_ save: Bool) {
        if _paneTitleField == nil {
            return
        }
        let pane = _editingPane
        let field = _paneTitleField
        let text: String! = (field?.currentEditor()?.string ?? field?.stringValue)?.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines)
        _paneTitleField = nil
        _editingPane = nil
        field?.delegate = nil
        field?.abortEditing()
        _paneTitleWell?.removeFromSuperview()
        _paneTitleWell = nil
        if save {
            pane?.paneTitle = text
        }
        self.layoutSearchBar()
    }
    @objc func splitContextPane(_ item: NSMenuItem!) {
        let pane = item.representedObject as? Terminal
        if !self.containsCurrentPane(pane) {
            return
        }
        let vertical = item.tag == Int(NSRectEdge.minX.rawValue) || item.tag == Int(NSRectEdge.maxX.rawValue)
        self.splitPane(
            pane, vertical: vertical,
            before: item.tag == Int(NSRectEdge.minX.rawValue) || item.tag == Int(NSRectEdge.maxY.rawValue))
    }
    @objc func closeContextPane(_ item: NSMenuItem!) {
        let pane = item.representedObject as? Terminal
        if self.containsCurrentPane(pane) {
            requestClose(_current, pane: pane)
        }
    }
    @objc func connectContextPane(_ item: NSMenuItem!) {
        guard let target = item.representedObject as? [Any] else { return }
        let original = target.first as? Terminal
        if !self.containsCurrentPane(original) {
            return
        }
        _config.reload()
        for profile in _config.remoteHosts {
            if profile["id"] as? String != target.last as? String {
                continue
            }
            self.window?.makeFirstResponder(original)
            let remote = self.newPaneForTab(_current)
            remote.session.remoteHost = profile
            remote.session.initialDirectory = original?.session.workingDirectory ?? original?.session.initialDirectory
            if _paneReturns == nil {
                _paneReturns = NSMapTable.weakToStrongObjects()
            }
            let link = PaneReturn()
            link.previous = original
            _paneReturns.setObject(link, forKey: remote)
            _fileWindows?.object(forKey: original)?.close()
            self.replaceTerminal(original, with: remote, tab: _current)
            let error = self.start(remote)
            if let error {
                self.sessionEnded(remote, tab: _current)
                let alert = GlassDialog(XText("无法启动 SSH", "Could not start SSH"), detail: error)
                if let window { alert.present(on: window) }
            }
            return
        }
    }
    func replaceTerminal(_ old: Terminal!, with replacement: Terminal!, tab: SessionTab!) {
        if _editingPane == old {
            self.finishPaneTitle(true)
        }
        replacement.paneTitle = old.paneTitle
        let active = tab.active == old
        let window: NSWindow! = (tab == _current && active) ? self.window : nil
        let focused = window?.firstResponder == old
        if focused {
            window?.makeFirstResponder(nil)
        }
        self.replace(old, with: replacement, inTab: tab)
        if active {
            tab.active = replacement
            window?.initialFirstResponder = replacement
            if focused {
                window?.makeFirstResponder(replacement)
            }
            if tab == _current {
                self.bindSearchPane()
            }
            self.updateDirectory(tab)
        }
        self.refreshTabs()
        self.layoutSubtreeIfNeeded()
    }
    func sessionEnded(_ pane: Terminal!, tab: SessionTab!) {
        if (pane == nil) || (tab == nil) || !_tabs.contains(tab) {
            return
        }
        let link: PaneReturn! = _paneReturns?.object(forKey: pane)
        for case let child as PaneReturn in _paneReturns?.objectEnumerator()?.allObjects ?? [] {
            if child.previous == pane {
                child.previous = link?.previous
                _paneReturns?.removeObject(forKey: pane)
                self.stopPane(pane)
                return
            }
        }
        if let link {
            _paneReturns?.removeObject(forKey: pane)
            let previous = link.previous
            if previous != nil {
                previous?.applyConfig()
                self.replaceTerminal(pane, with: previous, tab: tab)
                self.stopPane(pane)
            } else {
                self.removePane(pane, fromTab: tab)
            }
        } else if pane.session.remoteHost != nil {
            self.needsLayout = true
            pane.consume(
                XText("\r\n[SSH 连接已结束]\r\n", "\r\n[SSH connection closed]\r\n").data(using: String.Encoding.utf8)
                    ?? Data())
        } else {
            self.removePane(pane, fromTab: tab)
        }
    }
    func insertPane(_ pane: Terminal!, beside original: Terminal!, vertical: Bool, before: Bool) {
        let span: CGFloat = vertical ? NSWidth(original.bounds) : NSHeight(original.bounds)
        var split: NSSplitView! = original.superview as? NSSplitView
        if split == _current.root && split.subviews.count == 1 {
            split.isVertical = vertical
        } else {
            split = PaneSplit()
            split.isVertical = vertical
            split.dividerStyle = .thin
            self.window?.makeFirstResponder(nil)
            self.replace(original, with: split, inTab: _current)
            split.addSubview(original)
        }
        split.addSubview(pane, positioned: before ? .below : .above, relativeTo: original)
        split.adjustSubviews()
        split.layoutSubtreeIfNeeded()
        split.setPosition((span - split.dividerThickness) / 2, ofDividerAt: 0)
    }
    func splitPane(_ original: Terminal!, vertical: Bool, before: Bool) {
        let span: CGFloat = vertical ? original.bounds.size.width : original.bounds.size.height
        if span < (vertical ? 140 : 85) {
            NSSound.beep()
            return
        }
        let pane = self.newPaneForTab(_current)
        pane.session.remoteHost = original.session.remoteHost
        pane.session.detachedHost = original.session.detachedHost
        pane.session.initialDirectory = original.session.workingDirectory ?? original.session.initialDirectory
        self.insertPane(pane, beside: original, vertical: vertical, before: before)
        _current.active = pane
        self.window?.initialFirstResponder = pane
        self.window?.makeFirstResponder(pane)
        self.start(pane)
    }
    func clearPaneDrag() {
        _panePreview?.removeFromSuperview()
        _panePreview = nil
        _paneBadge?.removeFromSuperview()
        _paneBadge = nil
    }
    func dragPane(_ pane: Terminal!, event: NSEvent!) {
        if (event == nil) || (pane == nil) || pane != _current.active || self.window?.firstResponder != pane {
            self.clearPaneDrag()
            return
        }
        let p: NSPoint = _body.convert(event.locationInWindow, from: nil)
        let drop = event.type == NSEvent.EventType.leftMouseUp
        if !drop {
            if _paneBadge == nil {
                _paneBadge = DragBadge(name: paneDragName(pane), config: _config, limit: NSWidth(_body.bounds))
                _body.addSubview(_paneBadge, positioned: .above, relativeTo: nil)
                xRevealContent(_paneBadge, Double(PaneLiftMs) / 1000.0)
            }
            _paneBadge.follow(p)
        }
        var target: Terminal! = nil
        if !(_searchBar != nil && pointerInVisibleRect(_searchBar, event.locationInWindow)) {
            for candidate in terminalLeaves(_current.root) {
                if candidate != pane && pointerInVisibleRect(candidate, event.locationInWindow) {
                    target = candidate
                    break
                }
            }
        }
        if drop {
            self.clearPaneDrag()
        } else if target == nil {
            _panePreview?.removeFromSuperview()
            _panePreview = nil
        }
        guard let target else { return }
        let rect = target.convert(target.bounds, to: _body)
        guard let parent = pane.superview as? NSSplitView, parent.subviews.count == 2 else { return }
        let sibling: NSView! = parent.subviews[(parent.subviews[0] == pane) ? 1 : 0]
        var area = rect
        if target == sibling || target.isDescendant(of: sibling) {
            area = expandedTarget(sibling, target, parent.convert(parent.bounds, to: _body))
        }
        let x: CGFloat = (p.x - NSMinX(rect)) / NSWidth(rect)
        let y: CGFloat = (NSMaxY(rect) - p.y) / NSHeight(rect)
        let zone: PaneDrop = paneDropZone(x * NSWidth(area), y * NSHeight(area), NSWidth(area), NSHeight(area))
        let vertical = zone == PaneLeft || zone == PaneRight
        let before = zone == PaneLeft || zone == PaneTop
        if !drop {
            var slot =
                (zone == PaneSwap)
                ? rect : paneSlot(rect, vertical, before, 0.5, 0, self.window?.backingScaleFactor ?? 1)
            // Highlight the hovered pane itself. Its final size can change after pruning.
            slot = NSInsetRect(slot, min(4, NSWidth(slot) / 8), min(4, NSHeight(slot) / 8))
            if _panePreview == nil {
                _panePreview = DropPreview(frame: slot)
                _panePreview.setAccessibilityElement(false)
                _panePreview.wantsLayer = true
                _panePreview.layer?.cornerRadius = 8
                _panePreview.layer?.backgroundColor = xColor(_config.colors()["accent"] as? String).cgColor
                _body.addSubview(_panePreview, positioned: .below, relativeTo: _paneBadge)
            }
            _panePreview.showSlot(slot, target: target)
            return
        }
        let placements = (xMotionEnabled() ? terminalLeaves(_current.root) : []).map { view in
            view.layer?.removeAnimation(forKey: "xst.place")
            return (view, view.convert(view.bounds, to: _body))
        }
        if zone != PaneSwap && target.superview == parent {
            parent.isVertical = vertical
            if (parent.subviews.first == pane) != before {
                parent.subviews = before ? [pane, target] : [target, pane]
            }
            // Reorient siblings in place so both live terminal surfaces stay attached.
            parent.adjustSubviews()
            parent.layoutSubtreeIfNeeded()
            let span: CGFloat = vertical ? NSWidth(parent.bounds) : NSHeight(parent.bounds)
            parent.setPosition((span - parent.dividerThickness) / 2, ofDividerAt: 0)
        } else if zone == PaneSwap {
            self.window?.makeFirstResponder(nil)
            let slot = NSView()
            self.replace(pane, with: slot, inTab: _current)
            self.replace(target, with: pane, inTab: _current)
            // Keep the slots in place even when both views belong to the same split.
            self.replace(slot, with: target, inTab: _current)
        } else {
            self.window?.makeFirstResponder(nil)
            pane.removeFromSuperview()
            sibling.removeFromSuperview()
            self.replace(parent, with: sibling, inTab: _current)
            self.insertPane(pane, beside: target, vertical: vertical, before: before)
        }
        self.layoutSubtreeIfNeeded()
        self.layoutSearchBar()
        self.window?.initialFirstResponder = pane
        self.window?.makeFirstResponder(pane)
        for (view, origin) in placements {
            view.prepareVisibleFrame()
            animatePlacement(view, origin, _body)
        }
    }
    func searchCursorAtWindowPoint(_ point: NSPoint) -> NSCursor? {
        for tool in tools where !tool.isHidden && !tool.detached && pointerInVisibleRect(tool, point) {
            return tool.pointer(at:tool.convert(point,from:nil))
        }
        if (_searchBar == nil) || !pointerInVisibleRect(_searchBar, point) {
            return nil
        }
        let local: NSPoint = _searchField.convert(point, from: nil)
        if NSPointInRect(local, _searchField.searchTextBounds) && !NSPointInRect(local, _searchField.cancelButtonBounds)
        {
            return NSCursor.iBeam
        }
        return NSCursor.arrow
    }
    func searchButton(_ symbol: String!, label: String!, action: Selector) -> CircularIconButton {
        let button = CircularIconButton(
            image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(), target: self,
            action: action)
        button.addTrackingArea(
            NSTrackingArea(
                rect: NSZeroRect,
                options: [
                    NSTrackingArea.Options.activeInKeyWindow, NSTrackingArea.Options.inVisibleRect,
                    NSTrackingArea.Options.mouseEnteredAndExited,
                ], owner: button, userInfo: nil))
        button.isBordered = false
        button.bezelStyle = .accessoryBarAction
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return button
    }
    @objc func findOutput(_ sender: AnyObject!) {
        if _searchBar == nil {
            _searchBar = NSBox()
            _searchBar.boxType = .custom
            _searchBar.titlePosition = .noTitle
            _searchBar.borderWidth = 0
            _searchBar.cornerRadius = searchHeight / 2
            _searchBar.fillColor = NSColor.windowBackgroundColor
            _searchBar.contentViewMargins = NSMakeSize(0, 0)
            _searchWell = XSTSearchWell(frame: NSMakeRect(0, 0, 180, searchHeight - 2 * searchInset))
            _searchField = _searchWell.field
            _searchField.placeholderString = XText("搜索输出", "Find in output")
            _searchField.setAccessibilityLabel(_searchField.placeholderString)
            _searchField.delegate = self
            _searchField.stringValue = _query
            _matchCount = NSTextField(labelWithString: "0/0")
            _matchCount.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: NSFont.Weight.regular)
            _matchCount.setAccessibilityLabel(XText("当前匹配 / 匹配总数", "Current match / total matches"))
            _previousMatch = self.searchButton(
                "chevron.up", label: XText("上一项", "Previous match"), action: #selector(findPrevious(_:)))
            _nextMatch = self.searchButton(
                "chevron.down", label: XText("下一项", "Next match"), action: #selector(findNext(_:)))
            let close = self.searchButton(
                "xmark", label: XText("关闭搜索", "Close search"), action: #selector(closeSearch(_:)))
            let stack = NSStackView(
                views: [_searchWell, _matchCount, _previousMatch, _nextMatch, close].compactMap { $0 })
            stack.spacing = 4
            stack.translatesAutoresizingMaskIntoConstraints = false
            _searchField.setContentHuggingPriority(.init(rawValue: 1), for: .horizontal)
            _searchField.setContentCompressionResistancePriority(.init(rawValue: 1), for: .horizontal)
            guard let content = _searchBar.contentView else { return }
            content.addSubview(stack)
            self.addSubview(_searchBar, positioned: .above, relativeTo: nil)
            self.layoutSearchBar()
            NSLayoutConstraint.activate([
                _searchWell.heightAnchor.constraint(equalToConstant: searchHeight - 2 * searchInset),
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: searchInset),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -searchInset),
                stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            ])
            xRevealContent(_searchBar, 0.12)
        }
        self.bindSearchPane()
        self.window?.makeFirstResponder(_searchField)
        _searchField.selectText(nil)
        if let window { searchCursorAtWindowPoint(window.mouseLocationOutsideOfEventStream)?.set() }
    }
    func updateMatches(_ step: CInt) {
        if _searchBar == nil {
            return
        }
        var current: UInt32 = 0
        let total = _searchedPane?.search(_query, step: step, current: &current) ?? 0
        _matchCount.stringValue = String(format: "%u/%u", current, total)
        _nextMatch.isEnabled = total > 0
        _previousMatch.isEnabled = _nextMatch.isEnabled
    }
    func bindSearchPane() {
        if (_searchBar == nil) || _searchedPane == _current.active {
            return
        }
        var current: UInt32 = 0
        _searchedPane?.searchNeedsRefresh = nil
        _ = _searchedPane?.search("", step: 0, current: &current)
        _searchedPane = _current.active
        _searchedPane?.searchNeedsRefresh = { [weak weakOwner = self] in
            weakOwner?.scheduleSearchRefresh()
        }
        self.updateMatches(0)
    }
    func scheduleSearchRefresh() {
        if _searchScheduled || _query.isEmpty {
            return
        }
        _searchScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80)) { () -> Void in
            self._searchScheduled = false
            self.updateMatches(0)
        }
    }
    func controlTextDidChange(_ note: Notification) {
        guard let field = note.object as? NSSearchField, field === _searchField else { return }
        _query = field.stringValue
        self.updateMatches(0)
    }
    @objc func closeSearch(_ sender: AnyObject!) {
        var current: UInt32 = 0
        _searchedPane?.searchNeedsRefresh = nil
        _ = _searchedPane?.search("", step: 0, current: &current)
        _searchedPane = nil
        self.window?.makeFirstResponder(_current.active)
        _searchBar?.removeFromSuperview()
        _searchBar = nil
        _searchWell = nil
        _searchField = nil
        _matchCount = nil
        _nextMatch = nil
        _previousMatch = _nextMatch
    }
    @objc func findNext(_ sender: AnyObject!) {
        self.updateMatches(1)
    }
    @objc func findPrevious(_ sender: AnyObject!) {
        self.updateMatches(-1)
    }
    var layoutURL: URL { _config.layoutURL }
    private func sessionDescription(_ pane: Terminal) -> Profile {
        let session = pane.session
        var leaf: Profile = [
            "shell": session.shell.isEmpty ? _shell ?? xDefaultShell() : session.shell,
            "directory": session.workingDirectory ?? session.initialDirectory ?? NSHomeDirectory(),
        ]
        if let profile = session.remoteHost {
            if session.detachedHost { leaf["profile"] = profile }
            else { leaf["remoteHost"] = profile["id"] }
        }
        return leaf
    }
    private func describePane(_ node: NSView) throws -> Profile {
        if let pane = node as? Terminal {
            var leaf = sessionDescription(pane)
            var layers = [Profile]()
            var current = pane
            while let previous = _paneReturns?.object(forKey: current)?.previous {
                layers.append(sessionDescription(previous))
                current = previous
            }
            if !layers.isEmpty { leaf["underneath"] = Array(layers.reversed()) }
            if let title = pane.paneTitle, !title.isEmpty { leaf["title"] = title }
            return leaf
        }
        guard let split = node as? NSSplitView, let first = split.subviews.first else {
            throw CocoaError(.fileWriteUnknown)
        }
        if split.subviews.count == 1 { return try describePane(first) }
        let span = (split.isVertical ? split.bounds.width : split.bounds.height) - split.dividerThickness
        let ratio = span > 0 ? (split.isVertical ? first.frame.width : first.frame.height) / span : 0.5
        return [
            "vertical": split.isVertical, "ratio": ratio, "first": try describePane(first),
            "second": try describePane(split.subviews[1]),
        ]
    }
    @objc func saveLayout(_ sender: Any?) {
        guard let tab = _current, let active = terminalLeaves(tab.root).firstIndex(of: tab.active) else { return }
        do {
            let layout: Profile = [
                "version": 1, "platform": "macos", "root": try describePane(tab.root), "name": tab.renamed ? tab.name ?? "" : "",
                "active": active,
            ]
            _ = try SavedLayout(layout)
            let data = try jsonData(layout)
            guard data.count <= SavedLayout.maximumBytes else {
                throw NSError(domain: "xst", code: 4, userInfo: [NSLocalizedDescriptionKey:
                    XText("布局文件超过 4 MB。", "The layout exceeds 4 MB.")])
            }
            try data.write(to: layoutURL, options: .atomic)
        } catch { GlassDialog.show(error, on: window) }
    }
    func restoreSavedLayout() throws {
        try _config.migrateLayout()
        let data = try Data(contentsOf: layoutURL, options: .mappedIfSafe)
        guard data.count <= SavedLayout.maximumBytes else { throw CocoaError(.fileReadTooLarge) }
        let layout = try SavedLayout(JSONSerialization.jsonObject(with: data))
        _config.reload()
        let tab = SessionTab()
        let shells = Set(xShells() + [xDefaultShell()])
        var starts = [(Terminal, String, Terminal?)]()
        func build(_ node: SavedLayout.Node, frame: NSRect) throws -> NSView {
            switch node {
            case let .pane(title, sessions):
                var previous: Terminal?
                for spec in sessions {
                    let pane = newPaneForTab(tab)
                    pane.paneTitle = title
                    pane.frame = frame
                    if let id = spec.hostID {
                        guard let host = _config.remoteHosts.first(where: {
                            UUID(uuidString: $0["id"] as? String ?? "") == id
                        }) else {
                            throw NSError(domain: "xst", code: 2, userInfo: [NSLocalizedDescriptionKey:
                                XText("布局引用的 SSH 主机已移除或不可用。", "An SSH host referenced by this layout is missing or unavailable.")])
                        }
                        pane.session.remoteHost = host
                    } else if let snapshot = spec.snapshot {
                        pane.session.remoteHost = snapshot
                        pane.session.detachedHost = true
                    }
                    if let host = pane.session.remoteHost, let issue = xRemoteHostError(host) {
                        throw NSError(domain: "xst", code: 3, userInfo: [NSLocalizedDescriptionKey: issue])
                    }
                    pane.session.initialDirectory = layout.isLocal && spec.directory.hasPrefix("/") ? spec.directory : NSHomeDirectory()
                    starts.append((pane, layout.isLocal && shells.contains(spec.shell) ? spec.shell : _shell, previous))
                    previous = pane
                }
                guard let previous else { throw CocoaError(.fileReadCorruptFile) }
                return previous
            case let .split(vertical, ratio, first, second):
                let split = PaneSplit(frame: frame)
                split.autoresizingMask = [.width, .height]
                split.isVertical = vertical
                split.dividerStyle = .thin
                let span = (vertical ? frame.width : frame.height) - split.dividerThickness
                let (a, b) = split.bounds.divided(atDistance: max(0, span * ratio), from: vertical ? .minXEdge : .minYEdge)
                split.addSubview(try build(first, frame: a))
                split.addSubview(try build(second, frame: b))
                split.adjustSubviews()
                split.setPosition(span * ratio, ofDividerAt: 0)
                return split
            }
        }
        tab.root = try build(layout.root, frame: _body.bounds)
        tab.active = terminalLeaves(tab.root)[layout.active]
        tab.name = layout.name
        tab.renamed = !layout.name.isEmpty
        insertTabAfterCurrent(tab)
        showTab(tab)
        layoutSubtreeIfNeeded()
        for (pane, shell, previous) in starts {
            if let previous {
                if _paneReturns == nil { _paneReturns = NSMapTable.weakToStrongObjects() }
                let link = PaneReturn()
                link.previous = previous
                _paneReturns.setObject(link, forKey: pane)
            }
            start(pane, shell: shell)
        }
        updateDirectory(tab)
    }
    @objc func restoreLayout(_ sender: Any?) {
        do { try restoreSavedLayout() } catch { GlassDialog.show(error, on: window) }
    }
    func adjustFontSize(_ delta: Int) {
        let size = (_config.values["font"] as? Profile)?["size"] as? Int ?? 14
        let next = max(9, min(36, size + delta))
        if next != size {
            _config.setValueAt(["font", "size"], value: next)
        }
    }
    @objc func increaseFont(_ sender: AnyObject!) {
        self.adjustFontSize(1)
    }
    @objc func decreaseFont(_ sender: AnyObject!) {
        self.adjustFontSize(-1)
    }
    @objc func splitRight(_ sender: AnyObject!) {
        self.splitPane(_current.active, vertical: true, before: false)
    }
    @objc func splitDown(_ sender: AnyObject!) {
        self.splitPane(_current.active, vertical: false, before: false)
    }
    func moveTab(_ step: Int) {
        let n = _tabs.count
        let i = _tabs.firstIndex(of: _current) ?? 0
        if n != 0 {
            self.showTab(_tabs[(i + n + step) % n])
        }
    }
    @objc func nextTab(_ sender: AnyObject!) {
        self.moveTab(1)
    }
    @objc func previousTab(_ sender: AnyObject!) {
        self.moveTab(-1)
    }
    func movePane(_ step: Int) {
        let panes = terminalLeaves(_current.root)
        guard let i = panes.firstIndex(of: _current.active) else { return }
        window?.makeFirstResponder(panes[(i + panes.count + step) % panes.count])
    }
    @objc func nextPane(_ sender: AnyObject!) {
        self.movePane(1)
    }
    @objc func previousPane(_ sender: AnyObject!) {
        self.movePane(-1)
    }
    @objc func renameTab(_ sender: AnyObject!) {
        if _current == nil {
            return
        }
        if _titleField == nil {
            _editingTab = _current
            if _editingTab.button == nil {
                self.refreshTabs()
            }
            _editingTab.button.editing = true
            _editingTab.button.updateCloseButton()
            _titleField = _current.button.titleView
            _titleField.isEditable = true
            _titleField.delegate = self
            NotificationCenter.default.addObserver(
                self, selector: #selector(renameWindowResigned(_:)), name: NSWindow.didResignKeyNotification,
                object: self.window)
            self.refreshTabs()
        }
        self.window?.makeFirstResponder(_titleField)
        let editor: NSText! = _titleField.currentEditor()
        editor.selectedRange = NSMakeRange(0, editor.string.utf16.count)
    }
    func finishRename(_ save: Bool) {
        if _titleField == nil {
            return
        }
        let field = _titleField
        let tab = _editingTab
        let name: String! = (field?.currentEditor()?.string ?? field?.stringValue)?.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines)
        _editingTab = nil
        _titleField = nil
        field?.delegate = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: field?.window)
        if save, let name, name != tab?.name {
            tab?.renamed = !name.isEmpty
            tab?.directoryLabel = nil
            if !name.isEmpty { tab?.name = name }
        }
        field?.abortEditing()
        field?.isEditable = false
        field?.isSelectable = false
        tab?.button.editing = false
        tab?.button.updateCloseButton()
        self.updateDirectory(tab)
        self.refreshTabs()
    }
    @objc func renameWindowResigned(_ note: Notification!) {
        self.finishRename(true)
    }
    func controlTextDidEndEditing(_ note: Notification) {
        if let field = note.object as? NSTextField, field === _paneTitleField {
            self.finishPaneTitle(true)
        }
        if let field = note.object as? NSTextField, field === _titleField {
            self.finishRename(true)
        }
    }
    func control(_ control: NSControl, textView editor: NSTextView, doCommandBy action: Selector) -> Bool {
        if control == _paneTitleField && !editor.hasMarkedText()
            && (action == #selector(insertNewline(_:)) || action == #selector(cancelOperation(_:)))
        {
            let pane = _editingPane
            self.finishPaneTitle(action == #selector(insertNewline(_:)))
            if self.containsCurrentPane(pane) {
                self.window?.makeFirstResponder(pane)
            }
            return true
        }
        if control == _searchField && !editor.hasMarkedText() {
            if action == #selector(cancelOperation(_:)) {
                self.closeSearch(nil)
            } else if action == #selector(moveUp(_:)) {
                self.findPrevious(nil)
            } else if action == #selector(moveDown(_:)) {
                self.findNext(nil)
            } else if action == #selector(insertNewline(_:)) {
                self.window?.makeFirstResponder(_current.active)
            } else {
                return false
            }
            return true
        }
        if control != _titleField
            || (action != #selector(insertNewline(_:)) && action != #selector(cancelOperation(_:)))
        {
            return false
        }
        if editor.hasMarkedText() {
            return false
        }
        self.finishRename(action == #selector(insertNewline(_:)))
        self.window?.makeFirstResponder(_current.active)
        return true
    }
    func stopPane(_ pane: Terminal!) {
        if _editingPane == pane {
            self.finishPaneTitle(false)
        }
        pane.renamePane = nil
        self.clearPaneDrag()
        pane.paneDrag = nil
        let previous: Terminal! = _paneReturns?.object(forKey: pane)?.previous
        _paneReturns?.removeObject(forKey: pane)
        if let previous {
            self.stopPane(previous)
        }
        _fileWindows?.object(forKey: pane)?.close()
        _fileWindows?.removeObject(forKey: pane)
        pane.session.ended = nil
        pane.session.output = nil
        pane.focused = nil
        pane.addContextItems = nil
        pane.commandFinished = nil
        pane.session.stop()
        reclaimClosedSessions()
    }
    func runningPrograms(in panes: [Terminal]? = nil) -> [String] {
        guard _config.values["confirmRunningPrograms"] as? Bool != false else { return [] }
        var programs = [String]()
        for leaf in panes ?? _tabs.flatMap({ terminalLeaves($0.root) }) {
            var current: Terminal? = leaf
            while let pane = current {
                let session = pane.session
                let names = session.runningPrograms
                if !names.isEmpty {
                    let directory = session.workingDirectory.map { ($0 as NSString).lastPathComponent } ?? ""
                    for name in names {
                        let context = name == "ssh" ? pane.commandLogin?.destination : pane.paneTitle ?? directory
                        programs.append(session.remoteHost == nil && context?.isEmpty == false
                            ? name + " · " + (context ?? "") : name)
                    }
                }
                current = _paneReturns?.object(forKey: pane)?.previous
            }
        }
        return programs
    }

    static func confirmClose(_ programs: [String], on window: NSWindow, quitting: Bool = false,
                             completion: @escaping (Bool) -> Void) {
        guard window.attachedSheet == nil else { completion(false); return }
        let title = quitting ? XText("确定退出 xst 吗？", "Quit xst?") : XText("确定关闭终端吗？", "Close terminal?")
        let detail = XText("关闭可能会中断以下程序。", "Closing may interrupt these programs.")
            + "\n\n" + programs.joined(separator: "\n")
        let alert = GlassDialog(title, detail: detail)
        alert.dissolvesOnDismiss = false
        alert.addButton(withTitle: XText("取消", "Cancel"))
        alert.addButton(withTitle: quitting ? XText("仍然退出", "Quit Anyway") : XText("仍然关闭", "Close Anyway"))
        alert.present(on: window) { completion($0 == .alertSecondButtonReturn) }
    }

    private func requestClose(_ tab: SessionTab?, pane: Terminal? = nil, fromButton: Bool = false) {
        guard let tab, _tabs.contains(tab) else { return }
        let programs = runningPrograms(in: pane.map { [$0] } ?? terminalLeaves(tab.root))
        func close() {
            guard _tabs.contains(tab) else { return }
            if let pane {
                guard terminalLeaves(tab.root).contains(pane) else { return }
                removePane(pane, fromTab: tab)
            } else {
                if fromButton, let button = tab.button, _tabs.count > 1 {
                    CloseDust.play(button, config: _config)
                }
                removeTab(tab)
            }
        }
        guard !programs.isEmpty else { return close() }
        guard let window else { return }
        Self.confirmClose(programs, on: window) { if $0 { close() } }
    }

    func removeTab(_ tab: SessionTab!) {
        if tab == _editingTab {
            self.finishRename(false)
        }
        guard let i = _tabs.firstIndex(of: tab) else { return }
        for pane in terminalLeaves(tab.root) {
            self.stopPane(pane)
        }
        self.cancelTabDrag()
        tab.button?.fill?.removeFromSuperview()
        tab.button?.removeFromSuperview()
        _tabs.remove(at: i)
        if _tabs.count == 0 {
            for panel in tools { panel.stop() }
            monitor = nil
            otpPanel = nil
            tab.root.removeFromSuperview()
            _current = nil
            _empty?()
            return
        }
        if tab == _current {
            self.showTab(_tabs[min(i, _tabs.count - 1)])
        } else {
            self.refreshTabs()
        }
    }
    func removePane(_ pane: Terminal!, fromTab tab: SessionTab!) {
        if (pane == nil) || (tab == nil) || !_tabs.contains(tab) {
            return
        }
        if tab.root == pane || (pane.superview == tab.root && tab.root.subviews.count == 1) {
            self.removeTab(tab)
            return
        }
        guard let parent = pane.superview as? NSSplitView, parent.subviews.count == 2 else { return }
        let sibling: NSView! = parent.subviews[(parent.subviews[0] == pane) ? 1 : 0]
        let target: Terminal! = (tab.active == pane) ? terminalLeaves(sibling).first : tab.active
        let window: NSWindow! = (tab == _current) ? self.window : nil
        if tab.root == parent {
            tab.active = target
            window?.initialFirstResponder = target
            window?.makeFirstResponder(target)
            self.stopPane(pane)
            pane.removeFromSuperview()
            // Keep the surviving terminal views and their rendering layers attached as the split expands.
            parent.adjustSubviews()
            sibling.frame = parent.bounds
            return
        }
        let responder: NSResponder! = window?.firstResponder
        if (responder is NSView) && (responder as? NSView)?.isDescendant(of: parent) == true {
            window?.makeFirstResponder(nil)
        }
        self.stopPane(pane)
        sibling.removeFromSuperview()
        self.replace(parent, with: sibling, inTab: tab)
        tab.active = target
        self.layoutSubtreeIfNeeded()
        window?.initialFirstResponder = target
        window?.makeFirstResponder(target)
    }
    @objc func closePane(_ sender: AnyObject!) {
        requestClose(_current, pane: _current?.active)
    }
    @objc func closeTab(_ sender: AnyObject!) {
        requestClose(_current)
    }
    func applyConfig() {
        for panel in tools { panel.apply(_config) }
        for case let browser as SFTPBrowser in _fileWindows?.objectEnumerator()?.allObjects ?? [] {
            browser.applyConfig()
        }
        self.applyPaneTitleColors()
        for tab in _tabs {
            if _config.values["commandCompletionAlert"] as? String == "off" {
                tab.unseenCompletion = false
            }
            self.updateDirectory(tab)
        }
        for tab in _tabs {
            for pane in terminalLeaves(tab.root) {
                pane.applyConfig()
            }
        }
        if _current != nil {
            self.refreshTabs()
        }
    }
    func stop() {
        clearMergePreview()
        for panel in tools { panel.stop() }
        monitor = nil
        otpPanel = nil
        self.cancelTabDrag()
        self.finishRename(false)
        for tab in _tabs {
            for pane in terminalLeaves(tab.root) {
                self.stopPane(pane)
            }
        }
        _tabs.removeAll()
        _current = nil
    }
    func sessionMenu() -> NSMenu {
        let menu = NSMenu(title: XText("会话", "Session"))
        xStyleMenu(menu)
        for entry in xSessionCommands() {
            let mi: NSMenuItem! = menu.addItem(
                withTitle: entry.title, action: NSSelectorFromString(entry.action), keyEquivalent: entry.key)
            mi.keyEquivalentModifierMask = entry.modifiers
            mi.target = self
        }
        return menu
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if self.window?.isKeyWindow != true || self.window?.attachedSheet != nil || (_current == nil) {
            return false
        }
        if item.action == #selector(toggleOTP(_:)) {
            item.state = otpPanel == nil ? .off : .on
            return true
        }
        if item.action == #selector(toggleMonitor(_:)) {
            item.state = monitor == nil ? .off : .on
            return true
        }
        if item.action == #selector(openRemoteFiles(_:)) {
            return _current.active.canOpenFiles
        }
        if item.action == #selector(findNext(_:)) || item.action == #selector(findPrevious(_:)) {
            return _searchBar != nil && _nextMatch.isEnabled
        }
        if item.action == #selector(jumpToTab(_:)) {
            return item.tag == 9 || (item.tag > 0 && item.tag <= Int(_tabs.count))
        }
        if item.action == #selector(previousTab(_:)) || item.action == #selector(nextTab(_:)) {
            return _tabs.count > 1
        }
        if item.action == #selector(previousPane(_:)) || item.action == #selector(nextPane(_:)) {
            return terminalLeaves(_current.root).count > 1
        }
        return true
    }
}
extension Workspace: NSSearchFieldDelegate {}
