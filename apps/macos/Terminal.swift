import AppKit
import CoreText
import XstPlatform

private let terminalPadding: CGFloat = 12
private let searchMask = UInt32(XST_SEARCH_CURRENT | XST_SEARCH_MATCH)
private struct ASCIIRun {
    var glyphs = [CGGlyph](repeating: 0, count: 128)
    var positions = [CGPoint](repeating: .zero, count: 128)
    var count = 0
    var first = 0
    var foreground: UInt32 = 0
    var bold = false
}

@MainActor private func drawCellText(
    _ c: CGContext, _ s: String, _ font: NSFont, _ color: NSColor, _ origin: CGPoint, _ cell: CGRect,
    _ cache: NSCache<NSString, CTLine>?
) {
    guard let ch = s.utf16.first else { return }
    let line: CTLine
    if let cached = cache?.object(forKey: s as NSString) {
        line = cached
    } else {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
        cache?.setObject(line, forKey: s as NSString)
    }
    var pt = origin
    let icon = ch >= 0xe000 && ch <= 0xf8ff && !(ch >= 0xe0b0 && ch <= 0xe0d7)
    c.saveGState()
    if icon && !cell.isEmpty {
        let ink: CGRect = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let room = cell.insetBy(dx: 0.5, dy: 0.5)
        if !ink.isEmpty && !room.isEmpty && !room.contains(ink.offsetBy(dx: pt.x, dy: pt.y)) {
            let factor = min(1, min(room.size.width / ink.size.width, room.size.height / ink.size.height))
            let x = room.midX - factor * ink.midX
            let y = max(room.minY - factor * ink.minY, min(pt.y, room.maxY - factor * ink.maxY))
            c.translateBy(x: x, y: y)
            c.scaleBy(x: factor, y: factor)
            pt = CGPoint.zero
        }
    }
    c.setFillColor(color.cgColor)
    c.textPosition = pt
    CTLineDraw(line, c)
    c.restoreGState()
}
private func copyBytes(_ ctx: UnsafeMutableRawPointer?, _ p: UnsafePointer<UInt8>?, _ count: Int) {
    guard let ctx, let p else { return }
    Unmanaged<NSMutableData>.fromOpaque(ctx).takeUnretainedValue().append(p, length: count)
}
private let extendedPalette: [NSColor] = (16..<256).map { i in
    let levels: [CGFloat] = [0, 95, 135, 175, 215, 255]
    let j = i - 16
    let k = CGFloat(8 + (i - 232) * 10)
    let r = i < 232 ? levels[j / 36] : k
    let g = i < 232 ? levels[j / 6 % 6] : k
    let b = i < 232 ? levels[j % 6] : k
    return NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1)
}
private struct RowExtent {
    var columns = 0
    let start: UInt64
    let low: UInt64
    let high: UInt64
}
class TerminalSurface: NSView {
    weak var terminal: Terminal?
    override var isOpaque: Bool {
        return false
    }
    override var wantsUpdateLayer: Bool {
        return true
    }
    override func updateLayer() {
        self.terminal?.paintTerminal()
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        return nil
    }
    override var acceptsFirstResponder: Bool {
        return false
    }
}
// Keep inline composition independent of terminal texture updates.
class MarkedTextView: NSView {
    weak var terminal: Terminal?
    override var isOpaque: Bool {
        return false
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        return nil
    }
    override func draw(_ dirty: NSRect) {
        if let context = NSGraphicsContext.current?.cgContext { terminal?.drawMarkedTextInContext(context) }
    }
}
// Only the cell-sized block needs text; bars and underlines are solid compositor layers.
class HistoryScroller: NSControl {
    private var _grab: CGFloat = 0.0
    private var _position: CDouble = 0.0
    var trackingKnob: Bool = false
    var knobProportion: CGFloat = 0.0
    var ink: NSColor!
    override var isFlipped: Bool {
        return true
    }
    override var acceptsFirstResponder: Bool {
        return false
    }
    override var doubleValue: Double {
        get { _position }
        set {
            _position = max(0, min(1, newValue))
            needsDisplay = true
        }
    }
    func knobRect() -> NSRect {
        let height: CGFloat = NSHeight(self.bounds)
        let thumb = min(height, CGFloat(max(28, round(height * self.knobProportion))))
        return NSMakeRect(floor((NSWidth(self.bounds) - 7) / 2), round((height - thumb) * _position), 7, thumb)
    }
    override func draw(_ dirty: NSRect) {
        let knob: NSRect = self.knobRect()
        let rail: NSRect = NSMakeRect(NSMinX(knob), 0, NSWidth(knob), NSHeight(self.bounds))
        self.ink.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: rail, xRadius: 3.5, yRadius: 3.5).fill()
        self.ink.withAlphaComponent(0.76).setFill()
        NSBezierPath(roundedRect: knob, xRadius: 3.5, yRadius: 3.5).fill()
    }
    override func mouseDown(with event: NSEvent) {
        self.trackingKnob = true
        self.layer?.removeAnimation(forKey: "fade")
        let knob: NSRect = self.knobRect()
        let y: CGFloat = self.convert(event.locationInWindow, from: nil).y
        _grab = (y >= NSMinY(knob) && y <= NSMaxY(knob)) ? y - NSMinY(knob) : NSHeight(knob) / 2
        self.mouseDragged(with: event)
    }
    override func mouseDragged(with event: NSEvent) {
        let travel: CGFloat = NSHeight(self.bounds) - NSHeight(self.knobRect())
        if travel <= 0 {
            return
        }
        self.doubleValue = (self.convert(event.locationInWindow, from: nil).y - _grab) / travel
        self.sendAction(self.action, to: self.target)
    }
    override func mouseUp(with event: NSEvent) {
        self.trackingKnob = false
        (self.superview as? Terminal)?.scrollWheelDidEndTracking()
    }
    override func scrollWheel(with event: NSEvent) {
        self.superview?.scrollWheel(with: event)
    }
}
class Terminal: NSView, @MainActor NSTextInputClient, NSMenuItemValidation {
    required init?(coder: NSCoder) { nil }
    private let _config: Config
    let session: Session
    private enum Grip { case idle, pressed, dragging }
    private var _gripState = Grip.idle
    private(set) var rows = 24
    private var _grid: OpaquePointer!
    private var _font: NSFont!
    private var _bold: NSFont!
    private var _symbols: NSFont!
    private var _glyphLines = [NSCache<NSString, CTLine>?](repeating: nil, count: 2)
    private var _searchedSymbols: Bool = false
    private var _appliedFont: NSDictionary!
    private var _appliedTheme: NSDictionary!
    private var _appliedCursor: NSDictionary!
    private var _palette: [NSColor]!
    private var _ascii = Array(repeating: [CGGlyph](repeating: 0, count: 95), count: 2)
    private var _asciiRight = Array(repeating: [CGFloat](repeating: 0, count: 95), count: 2)
    private var _run = ASCIIRun()
    private var _fg: NSColor!
    private var _bg: NSColor!
    private var _cursor: NSColor!
    private(set) var _cw: CGFloat = 0.0
    private(set) var _ch: CGFloat = 0.0
    private var _baseline: CGFloat = 0.0
    private var _advance: CGFloat = 0.0
    private var _barMid: CGFloat = 0.0
    private var _scrollRemainder: CGFloat = 0.0
    private(set) var _scroller: HistoryScroller!
    private var _firstSlot: Int = 0
    private var _paintedSelection: Bool = false
    private(set) var _hasFocus: Bool = false
    private var _force: Bool = false
    private var _suspended: Bool = false
    private var _liveResize: Bool = false
    private(set) var _rowLayers: [CALayer] = []
    private(set) var _renderer: TerminalSurface!
    private(set) var _caret: CALayer!
    private(set) var _markedView: MarkedTextView!
    private var _inputAnchorOnScreen: NSRect = .zero
    var _anchor: UInt64 = 0
    var _head: UInt64 = 0
    private var _paintOrigin: UInt64 = 0
    private var _selectionTimer: Timer!
    private var _selecting: Bool = false
    private var _paneGrip: CAShapeLayer!
    private var _paneCaption: CATextLayer!
    private var _gripOrigin: NSPoint = .zero
    private var _dragPoint: NSPoint = .zero
    private var _paintingRow: Int = 0
    private(set) var _blink: DispatchSourceTimer!
    private var _sshPID: pid_t = 0
    private var sshExit: DispatchSourceProcess?
    private(set) var commandLogin: CommandLogin?
    var hasFileTarget: Bool { session.remoteHost != nil || commandLogin != nil }
    var canOpenFiles: Bool { session.remoteHost == nil ? commandLogin != nil : session.controlPath?.isEmpty == false }
    private var _sshHost: String!
    private var _marked = ""
    private var _selection: NSRange = NSRange()
    private var _rowContext: CGContext!
    var focused: (() -> Void)?
    var paneDrag: ((NSEvent?) -> Void)?
    var renamePane: (() -> Void)?
    var commandFinished: ((TimeInterval) -> Void)?
    var searchNeedsRefresh: (() -> Void)?
    private(set) var cols = 80
    // Drag callbacks begin after the movement threshold. A nil event cancels the preview.
    var paneTitle: String? {
        didSet {
            guard oldValue != paneTitle else { return }
            _force = true
            updateSize()
        }
    }
    var paneTitleRect: NSRect {
        let width: CGFloat = CGFloat(min(220, max(1, NSWidth(self.bounds) - 2 * terminalPadding)))
        return NSMakeRect(floor((NSWidth(self.bounds) - width) / 2), NSMaxY(self.bounds) - 28, width, 28)
    }
    var addContextItems: ((NSMenu?) -> Void)?
    init(config cfg: Config, session: Session) {
        _config = cfg
        self.session = session
        super.init(frame: NSMakeRect(0, 0, 800, 480))
        self.registerForDraggedTypes([.fileURL])
        self.addTrackingArea(
            NSTrackingArea(
                rect: NSZeroRect,
                options: [
                    NSTrackingArea.Options.activeInKeyWindow, NSTrackingArea.Options.inVisibleRect,
                    NSTrackingArea.Options.mouseEnteredAndExited, NSTrackingArea.Options.cursorUpdate,
                    NSTrackingArea.Options.mouseMoved,
                ], owner: self, userInfo: nil))
        _grid = xst_new(UInt32(cols), UInt32(rows))
        _marked = ""
        self.applyConfig()
    }
    isolated deinit {
        _blink?.cancel()
        xst_free(_grid)
    }
    func attachRenderer() {
        if _renderer != nil || self.window == nil || self.window?.isMiniaturized == true || NSApp.isHidden {
            return
        }
        _renderer = TerminalSurface(frame: self.bounds)
        _renderer.autoresizingMask = [NSView.AutoresizingMask.width, NSView.AutoresizingMask.height]
        _renderer.terminal = self
        _renderer.wantsLayer = true
        _renderer.layer?.masksToBounds = true
        _renderer.layerContentsRedrawPolicy = .duringViewResize
        _rowLayers = []
        self.addSubview(_renderer)
        _force = true
        _renderer?.needsDisplay = true
    }
    func detachRenderer() {
        _paneGrip = nil
        _paneCaption = nil
        _markedView?.removeFromSuperview()
        _markedView = nil
        _caret?.removeFromSuperlayer()
        _caret = nil
        _rowLayers = []
        _glyphLines[0] = nil
        _glyphLines[1] = nil
        _renderer?.terminal = nil
        _renderer?.removeFromSuperview()
        _renderer = nil
    }
    override func becomeFirstResponder() -> Bool {
        if !super.becomeFirstResponder() {
            return false
        }
        _hasFocus = true
        focused?()
        self.resetBlink()
        return true
    }
    func cancelPaneDrag() {
        let dragging = _gripState == .dragging
        _gripState = .idle
        if !dragging {
            return
        }
        paneDrag?(nil)
        NSCursor.arrow.set()
    }
    override func resignFirstResponder() -> Bool {
        if !super.resignFirstResponder() {
            return false
        }
        _hasFocus = false
        self.cancelPaneDrag()
        self.endSelectionDrag()
        if !_marked.isEmpty {
            self.inputContext?.discardMarkedText()
            self.unmarkText()
        }
        self.resetBlink()
        return true
    }
    override var mouseDownCanMoveWindow: Bool {
        return false
    }
    override func acceptsFirstMouse(for event: NSEvent!) -> Bool {
        return true
    }
    var topInset: CGFloat {
        return self.paneTitle?.isEmpty == false ? 28 : terminalPadding
    }
    func boundaryAtPoint(_ p: NSPoint) -> UInt64 {
        let row = max(0, min(rows - 1, Int(floor((bounds.height - topInset - p.y) / _ch))))
        let col = max(0, min(cols, Int(round((p.x - terminalPadding) / _cw))))
        return xst_viewport_origin(_grid) + UInt64(row * (cols + 1) + col)
    }
    var openWebLink: (URL) -> Void = { url in
        if !NSWorkspace.shared.open(url) { NSSound.beep() }
    }
    private func linkAtWindowPoint(_ location: NSPoint) -> URL? {
        let point: NSPoint = self.convert(location, from: nil)
        let row: Int = Int(floor((NSHeight(self.bounds) - self.topInset - point.y) / _ch))
        let col: Int = Int(floor((point.x - terminalPadding) / _cw))
        if row < 0 || col < 0 || row >= rows || col >= cols {
            return nil
        }
        if let raw = xst_web_at(_grid, UInt32(row), UInt32(col)) {
            guard let url = URL(string: String(cString: raw)), url.host?.isEmpty == false,
                ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return url
        }
        guard session.remoteHost == nil, let path = xst_directory_at(_grid, UInt32(row), UInt32(col)) else { return nil }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }
    func paneGripRect() -> NSRect {
        if let paneTitle, !paneTitle.isEmpty {
            return self.paneTitleRect
        }
        let parent: NSView! = self.superview
        if (paneDrag == nil) || !(parent is NSSplitView) || parent.subviews.count < 2
            || NSWidth(self.bounds) < 4 * terminalPadding
            || NSHeight(self.bounds) < 2 * terminalPadding
        {
            return NSZeroRect
        }
        let half: CGFloat = CGFloat(min(32, NSMidX(self.bounds) - terminalPadding))
        return NSMakeRect(NSMidX(self.bounds) - half, NSMaxY(self.bounds) - terminalPadding, half * 2, terminalPadding)
    }
    func updatePaneGrip() {
        let grip: NSRect = self.paneGripRect()
        if let paneTitle, !paneTitle.isEmpty {
            _paneGrip?.isHidden = true
            if _paneCaption == nil {
                _paneCaption = CATextLayer()
                _paneCaption.alignmentMode = CATextLayerAlignmentMode.center
                _paneCaption.truncationMode = CATextLayerTruncationMode.end
                _renderer.layer?.addSublayer(_paneCaption)
            }
            _paneCaption.isHidden = false
            _paneCaption.contentsScale = self.window?.backingScaleFactor ?? 1
            _paneCaption.frame = _renderer.convertToLayer(NSInsetRect(grip, 4, 6))
            if _force || (_paneCaption.string as? NSAttributedString)?.string != paneTitle {
                _paneCaption.string = NSAttributedString(
                    string: paneTitle,
                    attributes: [
                        NSAttributedString.Key.font: xInterfaceFont(12, NSFont.Weight.medium),
                        NSAttributedString.Key.foregroundColor: _fg as NSColor,
                    ])
            }
            return
        }
        _paneCaption?.isHidden = true
        if NSIsEmptyRect(grip) {
            _paneGrip?.isHidden = true
            return
        }
        if _paneGrip == nil {
            _paneGrip = CAShapeLayer()
            _paneGrip.bounds = CGRect(x: 0, y: 0, width: 16, height: 4)
            let path: CGMutablePath = CGMutablePath()
            for i in -1...1 {
                path.addEllipse(in: CGRect(x: CGFloat(i) * 6 + 6.5, y: 0.5, width: 3, height: 3))
            }
            _paneGrip.path = path
            _renderer.layer?.addSublayer(_paneGrip)
        }
        _paneGrip.isHidden = false
        _paneGrip.contentsScale = self.window?.backingScaleFactor ?? 1
        _paneGrip.position = _renderer.convertToLayer(NSMakePoint(NSMidX(grip), NSMidY(grip)))
        _paneGrip.fillColor = _fg.withAlphaComponent(0.62).cgColor
    }
    func updateDirectoryCursor(_ flags: NSEvent.ModifierFlags) {
        guard let window else { return }
        let location = window.mouseLocationOutsideOfEventStream
        let point = convert(location, from: nil)
        if _gripState == .dragging || paneGripRect().contains(point) {
            (_gripState == .dragging ? NSCursor.closedHand : NSCursor.openHand).set()
            return
        }
        let command = window.isKeyWindow && flags.contains(.command)
        if _cw > 0 && _ch > 0 {
            let row = command ? Int32(floor((bounds.height - topInset - point.y) / _ch)) : -1
            let col = command ? Int32(floor((point.x - terminalPadding) / _cw)) : -1
            if xst_directory_hover(_grid, row, col) { _renderer?.needsDisplay = true }
        }
        (command && linkAtWindowPoint(location) != nil ? NSCursor.pointingHand : NSCursor.iBeam).set()
    }
    override func mouseExited(with event: NSEvent) {
        if xst_directory_hover(_grid, -1, -1) {
            _renderer?.needsDisplay = true
        }
    }
    override func mouseEntered(with event: NSEvent) {
        self.updateDirectoryCursor(event.modifierFlags)
    }
    override func cursorUpdate(with event: NSEvent) {
        self.updateDirectoryCursor(event.modifierFlags)
    }
    override func mouseMoved(with event: NSEvent) {
        self.updateDirectoryCursor(event.modifierFlags)
    }
    override func mouseDown(with event: NSEvent) {
        self.window?.makeFirstResponder(self)
        if NSPointInRect(self.convert(event.locationInWindow, from: nil), self.paneGripRect()) {
            if event.clickCount == 2 {
                renamePane?()
                return
            }
            if !(self.superview is NSSplitView) || (self.superview?.subviews.count ?? 0) < 2 {
                return
            }
            _gripOrigin = event.locationInWindow
            _gripState = .pressed
            return
        }
        if event.modifierFlags.contains(.command), let link = linkAtWindowPoint(event.locationInWindow) {
            if !link.isFileURL {
                openWebLink(link)
                return
            }
            var directory: ObjCBool = false
            if session.foregroundSSH == 0, FileManager.default.fileExists(atPath: link.path, isDirectory: &directory),
                directory.boolValue
            {
                guard let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") else {
                    return NSSound.beep()
                }
                NSWorkspace.shared.open(
                    [link], withApplicationAt: finder,
                    configuration: NSWorkspace.OpenConfiguration()
                ) { [weak self] _, error in
                    if let error { DispatchQueue.main.async { GlassDialog.show(error, on: self?.window) } }
                }
                return
            }
        }
        let extend = event.modifierFlags.contains(.shift)
        if extend && (_anchor == 0) && (_head == 0) {
            _anchor = xst_viewport_origin(_grid)
        }
        _dragPoint = self.convert(event.locationInWindow, from: nil)
        _head = self.boundaryAtPoint(_dragPoint)
        _selecting = true
        if !extend {
            _anchor = _head
            if event.clickCount == 2 {
                let point: NSPoint = self.convert(event.locationInWindow, from: nil)
                let row: Int = Int(floor((NSHeight(self.bounds) - self.topInset - point.y) / _ch))
                let col: Int = Int(floor((point.x - terminalPadding) / _cw))
                var start: UInt32 = 0
                var end: UInt32 = 0
                if row >= 0 && row < rows && col >= 0 && col < cols
                    && xst_word_range(_grid, UInt32(row), UInt32(col), &start, &end)
                {
                    _anchor = xst_viewport_origin(_grid) + UInt64(start)
                    _head = xst_viewport_origin(_grid) + UInt64(end)
                }
            }
        }
        _force = true
        _renderer?.needsDisplay = true
    }
    @objc func hideScroller() {
        if _scroller?.trackingKnob == true {
            return
        }
        _scroller?.removeFromSuperview()
        _scroller = nil
    }
    func scrollWheelDidEndTracking() {
        guard _scroller != nil else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(hideScroller), object: nil)
        if _scroller?.trackingKnob == true {
            return
        }
        let animate: Bool = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.beginTime =
                (_scroller?.layer?.convertTime(CACurrentMediaTime(), from: nil) ?? CACurrentMediaTime()) + 1.0
            fade.duration = 0.18
            fade.fillMode = CAMediaTimingFillMode.forwards
            fade.isRemovedOnCompletion = false
            _scroller.layer?.add(fade, forKey: "fade")
        }
        self.perform(
            #selector(hideScroller), with: nil, afterDelay: animate ? 1.18 : 1.0, inModes: [RunLoop.Mode.common])
    }
    func updateScroller() {
        var offset: UInt32 = 0
        let history: UInt32 = xst_scroll_position(_grid, &offset)
        if history == 0 {
            self.hideScroller()
            return
        }
        _scroller.knobProportion = CGFloat(rows) / CGFloat(rows + Int(history))
        _scroller.doubleValue = 1.0 - Double(offset) / Double(history)
        _scroller.ink = _fg
        _scroller.needsDisplay = true
    }
    @objc func trackHistory(_ sender: HistoryScroller!) {
        var offset: UInt32 = 0
        let history: UInt32 = xst_scroll_position(_grid, &offset)
        let delta: Int = lround((1 - sender.doubleValue) * Double(history)) - Int(offset)
        if let value = Int32(exactly: delta) {
            self.scrollLines(value)
        }
        self.updateScroller()
    }
    func showScroller() {
        var offset: UInt32 = 0
        if (self.window == nil) || (xst_scroll_position(_grid, &offset) == 0) {
            return
        }
        if _scroller == nil {
            _scroller = HistoryScroller(
                frame: NSMakeRect(NSWidth(self.bounds) - 12, 3, 12, max(1, NSHeight(self.bounds) - 6)))
            _scroller.wantsLayer = true
            _scroller.layer?.zPosition = 1
            _scroller.setAccessibilityRole(NSAccessibility.Role.scrollBar)
            _scroller.autoresizingMask = [NSView.AutoresizingMask.minXMargin, NSView.AutoresizingMask.height]
            _scroller.target = self
            _scroller.action = #selector(trackHistory(_:))
            _scroller.isEnabled = true
            _scroller.setAccessibilityLabel(XText("滚动历史输出", "Scroll terminal history"))
            self.addSubview(_scroller, positioned: .above, relativeTo: nil)
        }
        self.updateScroller()
        self.scrollWheelDidEndTracking()
    }
    func search(_ text: String!, step: CInt, current: UnsafeMutablePointer<UInt32>!) -> UInt32 {
        let query = Data((text ?? "").utf8)
        let total: UInt32 = query.withUnsafeBytes {
            xst_search(_grid, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, step, current)
        }
        _force = true
        _renderer?.needsDisplay = true
        if _scroller != nil {
            self.updateScroller()
        }
        return total
    }
    func findText(_ text: String!, backward: Bool) -> Bool {
        let query = Data((text ?? "").utf8)
        var start: UInt32 = 0
        var end: UInt32 = 0
        let origin: UInt64 = xst_viewport_origin(_grid)
        let boundary: UInt64 = backward ? min(_anchor, _head) : max(_anchor, _head)
        let from: UInt32 = (boundary > origin) ? UInt32(clamping: boundary - origin) : 0
        guard
            query.withUnsafeBytes({
                xst_find(_grid, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, from, backward, &start, &end)
            })
        else {
            return false
        }
        _anchor = xst_viewport_origin(_grid) + UInt64(start)
        _head = xst_viewport_origin(_grid) + UInt64(end)
        _force = true
        _renderer?.needsDisplay = true
        if _scroller != nil {
            self.updateScroller()
        }
        return true
    }
    func scrollLines(_ lines: Int32) {
        if xst_scroll(_grid, lines) {
            if _selecting || _anchor != _head {
                _force = true
            }
            if _selecting {
                _head = self.boundaryAtPoint(_dragPoint)
            } else {
                _head = 0
                _anchor = _head
            }
            _renderer?.needsDisplay = true
            self.resetBlink()
        }
    }
    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began {
            _scrollRemainder = 0
        }
        let delta: CGFloat = event.scrollingDeltaY
        if delta == 0 {
            return
        }
        let lines = event.hasPreciseScrollingDeltas ? delta / max(1, _ch) : delta * 3
        _scrollRemainder += lines
        let whole = Int32(_scrollRemainder)
        _scrollRemainder -= CGFloat(whole)
        if whole != 0 { scrollLines(whole) }
        self.showScroller()
    }
    func returnToPrompt() {
        _scrollRemainder = 0
        self.scrollLines(Int32.min)
        if _scroller != nil {
            self.hideScroller()
        }
    }
    func stopSelectionTimer() {
        _selectionTimer?.invalidate()
        _selectionTimer = nil
    }
    func endSelectionDrag() {
        self.stopSelectionTimer()
        _selecting = false
    }
    func selectionScrollStep() -> CInt {
        let edge = min(_ch, NSHeight(self.bounds) / 4)
        let up: CGFloat = _dragPoint.y - (NSMaxY(self.bounds) - edge)
        let down: CGFloat = NSMinY(self.bounds) + edge - _dragPoint.y
        if up <= 0 && down <= 0 {
            return 0
        }
        let lines: CInt = CInt(min(8, 1 + floor(max(up, down) / max(1, _ch))))
        return (up > 0) ? lines : -lines
    }
    @objc func scrollSelection(_ timer: Timer!) {
        let before: UInt64 = xst_viewport_origin(_grid)
        self.scrollLines(self.selectionScrollStep())
        if before == xst_viewport_origin(_grid) {
            self.stopSelectionTimer()
        } else {
            self.showScroller()
        }
    }
    override func mouseDragged(with event: NSEvent) {
        if _gripState == .pressed {
            let position: NSPoint = event.locationInWindow
            if paneDragThresholdReached(position.x - _gripOrigin.x, position.y - _gripOrigin.y, 1) == 0 {
                return
            }
            _gripState = .dragging
            NSCursor.closedHand.set()
        }
        if _gripState == .dragging {
            paneDrag?(event)
            return
        }
        if !_selecting {
            return
        }
        _dragPoint = self.convert(event.locationInWindow, from: nil)
        _head = self.boundaryAtPoint(_dragPoint)
        if selectionScrollStep() == 0 {
            self.stopSelectionTimer()
        } else if _selectionTimer == nil {
            _selectionTimer = Timer(
                timeInterval: 0.05, target: self, selector: #selector(scrollSelection(_:)), userInfo: nil, repeats: true
            )
            RunLoop.main.add(_selectionTimer, forMode: RunLoop.Mode.common)
        }
        _force = true
        _renderer?.needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        if _gripState != .idle {
            let dragging = _gripState == .dragging
            _gripState = .idle
            if !dragging {
                return
            }
            NSCursor.arrow.set()
            paneDrag?(event)
            return
        }
        self.endSelectionDrag()
    }
    private static let prompt = try? NSRegularExpression(
        pattern: #"^\s*\[?[A-Za-z0-9_.-]+@([A-Za-z0-9_.-]{1,255})(?:[ :][^#$%]*)?\]?[#$%](?:\s|$)"#)
    func refreshLogin(onExit: @escaping @MainActor () -> Void) -> Bool {
        guard session.remoteHost == nil else { return false }
        let pid = session.foregroundSSH
        guard pid != _sshPID else { return false }
        sshExit?.cancel()
        sshExit = nil
        _sshPID = pid
        let previous = commandLogin
        commandLogin = pid == 0 ? nil : session.login(forPID: pid)
        _sshHost = commandLogin?.destination.components(separatedBy: "@").last
        if commandLogin != nil {
            // A background split can lose its SSH client without printing a new prompt.
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [weak self] in
                guard self?._sshPID == pid else { return }
                onExit()
            }
            sshExit = source
            source.resume()
        }
        return previous !== commandLogin
    }

    func remoteTitle() -> String? {
        guard _sshPID != 0 else { return nil }
        let bytes = NSMutableData()
        xst_prompt_line(_grid, Unmanaged.passUnretained(bytes).toOpaque(), copyBytes)
        let line = String(decoding: bytes as Data, as: UTF8.self)
        if let match = Self.prompt?.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) {
            _sshHost = (line as NSString).substring(with: match.range(at: 1))
        }
        return _sshHost ?? "SSH"
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        xStyleMenu(menu)
        menu.addItem(withTitle: XText("拷贝", "Copy"), action: #selector(copy(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: XText("粘贴", "Paste"), action: #selector(paste(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: XText("全选", "Select All"), action: #selector(selectAll(_:)), keyEquivalent: "").target = self
        if self.addContextItems != nil {
            self.addContextItems?(menu)
        }
        return menu
    }
    override func selectAll(_ sender: Any?) {
        endSelectionDrag()
        xst_select_all(_grid, &_anchor, &_head)
        _force = true
        _renderer?.needsDisplay = true
    }
    @objc func copy(_ sender: AnyObject!) {
        self.copyToBoard(NSPasteboard.general)
    }
    func selectionText() -> String? {
        let bytes = NSMutableData()
        xst_history_selection(_grid, _anchor, _head, Unmanaged.passUnretained(bytes).toOpaque(), copyBytes)
        return String(data: bytes as Data, encoding: String.Encoding.utf8)
    }
    func copyToBoard(_ board: NSPasteboard!) {
        if _anchor == _head {
            return
        }
        if let text = selectionText(), !text.isEmpty {
            board.clearContents()
            board.setString(text, forType: .string)
        }
    }
    @objc func paste(_ sender: AnyObject!) {
        self.pasteFromBoard(NSPasteboard.general)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return sender.draggingPasteboard.canReadObject(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? NSDragOperation.copy : []
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        return self.insertFilePathsFromBoard(sender.draggingPasteboard)
    }
    func insertFilePathsFromBoard(_ board: NSPasteboard!) -> Bool {
        guard
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            !urls.isEmpty
        else { return false }
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-:"))
        var paths = [String]()
        for url in urls {
            let path = url.path
            guard url.isFileURL, path.hasPrefix("/"), path.rangeOfCharacter(from: .controlCharacters) == nil else {
                return false
            }
            var escaped = ""
            for part in path {
                if let first = part.unicodeScalars.first, !plain.contains(first) { escaped += "\\" }
                escaped.append(part)
            }
            paths.append(escaped)
        }
        guard window?.makeFirstResponder(self) == true else { return false }
        pasteText(paths.joined(separator: " "))
        return true
    }
    func bracketedPasteEnabled() -> Bool {
        var x: UInt32 = 0
        var y: UInt32 = 0
        return (xst_cursor(_grid, &x, &y) & 4) != 0
    }
    func pasteFromBoard(_ board: NSPasteboard!) {
        let text: String! = board.string(forType: .string)
        self.pasteText(text)
    }
    func pasteText(_ input: String?) {
        guard var text = input, !text.isEmpty else { return }
        if !_marked.isEmpty {
            self.inputContext?.discardMarkedText()
            self.unmarkText()
        }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        // Clipboard text is data. Never let pasted escape bytes terminate the bracketed payload.
        text = text.replacingOccurrences(of: "\u{1b}", with: "")
        if self.bracketedPasteEnabled() {
            text = String(format: "\u{1b}[200~%@\u{1b}[201~", text)
        } else {
            text = text.replacingOccurrences(of: "\n", with: "\r")
        }
        self.sendText(text)
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(copy(_:)) {
            return _anchor != _head
        }
        if item.action == #selector(paste(_:)) {
            return NSPasteboard.general.availableType(from: [.string]) != nil
        }
        return true
    }
    override var isOpaque: Bool {
        return false
    }
    override var acceptsFirstResponder: Bool {
        return true
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if _grid != nil {
            self.applyConfig()
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        _suspended = false
        if self.window == nil {
            _liveResize = false
            self.cancelPaneDrag()
            self.endSelectionDrag()
            self.hideScroller()
            _hasFocus = false
            self.detachRenderer()
        }
        NotificationCenter.default.removeObserver(self)
        if self.window != nil {
            if _advance > 0 {
                self.updateSize()
            }
            NotificationCenter.default.addObserver(
                self, selector: #selector(inputWindowMoved(_:)), name: NSWindow.didMoveNotification, object: self.window
            )
            for name in [
                NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                NSWindow.didChangeOcclusionStateNotification,
            ] {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(focusChanged(_:)), name: name, object: self.window)
            }
        }
        self.attachRenderer()
        self.resetBlink()
    }
    @objc func inputWindowMoved(_ note: Notification!) {
        self.updateInputAnchor()
    }
    @objc func releaseInactiveStorage() {
        if (self.window == nil) || self.window?.isMiniaturized == true || NSApp.isHidden
            || self.window?.occlusionState.contains(.visible) != true
        {
            _suspended = true
            self.detachRenderer()
        }
    }
    @objc func focusChanged(_ n: Notification!) {
        if self.window?.isKeyWindow != true {
            self.cancelPaneDrag()
            self.endSelectionDrag()
            if xst_directory_hover(_grid, -1, -1) {
                _renderer?.needsDisplay = true
            }
        }
        NSObject.cancelPreviousPerformRequests(
            withTarget: self, selector: #selector(releaseInactiveStorage), object: nil)
        if !NSApp.isHidden && self.window?.isMiniaturized == false
            && self.window?.occlusionState.contains(.visible) == true
        {
            _suspended = false
            self.attachRenderer()
            _renderer?.needsDisplay = true
        } else {
            self.perform(#selector(releaseInactiveStorage), with: nil, afterDelay: 0.4)
        }
        self.resetBlink()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        _force = true
        if _advance > 0 {
            self.updateSize()
        }
        _renderer?.needsDisplay = true
    }
    func cursorRectAtX(_ left: CGFloat, bottom: CGFloat) -> CGRect {
        let shape = _appliedCursor["shape"] as? String
        if shape == "underline" {
            return CGRect(x: left, y: bottom, width: _cw, height: 2)
        }
        let scale: CGFloat = self.window?.backingScaleFactor ?? 1
        let height = min(_ch - 2, CGFloat(ceil((_font.pointSize + 1) * scale)) / scale)
        let low = min(_ch - height - 1, CGFloat(max(1, round((_barMid - height / 2) * scale) / scale)))
        let width: CGFloat = CGFloat(shape == "block" ? max(1, round(_cw * 0.82 * scale) / scale) : 2)
        return CGRect(x: left, y: bottom + low, width: width, height: height)
    }
    func drawCursorGlyph(_ context: CGContext) {
        guard _appliedCursor?["shape"] as? String == "block", let caret = _caret, _grid != nil else { return }
        var x: UInt32 = 0
        var y: UInt32 = 0
        xst_cursor(_grid, &x, &y)
        var bytes = Data()
        withUnsafeMutablePointer(to: &bytes) { buffer in
            xst_cell(_grid, x, y, buffer) { ctx, _, pointer, count, _, _ in
                guard let ctx, let pointer else { return }
                ctx.assumingMemoryBound(to: Data.self).pointee.append(pointer, count: count)
            }
        }
        let bottom = -cursorRectAtX(0, bottom: 0).minY
        let l = 0.2126 * _cursor.redComponent + 0.7152 * _cursor.greenComponent + 0.0722 * _cursor.blueComponent
        context.saveGState()
        context.clip(to: caret.bounds)
        drawCellText(
            context, String(decoding: bytes, as: UTF8.self), _font, l > 0.5 ? .black : .white,
            CGPoint(x: 0, y: bottom + _baseline), CGRect(x: 0, y: bottom, width: _cw, height: _ch), nil)
        context.restoreGState()
    }
    func inputCell() -> NSRect {
        var x: UInt32 = 0
        var y: UInt32 = 0
        xst_cursor(_grid, &x, &y)
        return NSMakeRect(
            terminalPadding + CGFloat(x) * _cw, NSMaxY(self.bounds) - self.topInset - CGFloat(y + 1) * _ch, _cw, _ch)
    }
    func caretFrameInRenderer() -> CGRect {
        let cell: NSRect = _renderer.convert(self.inputCell(), from: self)
        return _renderer.convertToLayer(self.cursorRectAtX(NSMinX(cell), bottom: NSMinY(cell)))
    }
    func updateInputAnchor() {
        if (_grid == nil) || self.window?.firstResponder != self {
            return
        }
        guard let anchor = window?.convertToScreen(convert(inputCell(), to: nil)) else { return }
        if !NSEqualRects(anchor, _inputAnchorOnScreen) {
            _inputAnchorOnScreen = anchor
            self.inputContext?.invalidateCharacterCoordinates()
        }
    }
    func drawMarkedTextInContext(_ c: CGContext) {
        c.clear(_markedView.bounds)
        let width: CGFloat = CGFloat(
            ceil(_marked.size(withAttributes: [NSAttributedString.Key.font: _font as NSFont]).width))
        c.setFillColor(_bg.cgColor)
        c.fill(CGRect(x: 0, y: 0, width: width, height: _ch))
        drawCellText(c, _marked, _font, _fg, CGPoint(x: 0, y: _baseline), CGRect.zero, nil)
        c.setFillColor(_cursor.cgColor)
        c.fill(CGRect(x: 0, y: 0, width: width, height: 1))
    }
    func updateMarkedView() {
        if _marked.isEmpty || (_renderer == nil) || !_hasFocus || self.window?.isKeyWindow != true {
            _markedView?.removeFromSuperview()
            _markedView = nil
            return
        }
        if _markedView == nil {
            _markedView = MarkedTextView()
            _markedView.terminal = self
            _markedView.wantsLayer = true
            self.addSubview(_markedView, positioned: .above, relativeTo: _renderer)
        }
        var frame: NSRect = self.inputCell()
        frame.size.width = max(0, NSWidth(self.bounds) - terminalPadding - NSMinX(frame))
        if !NSEqualRects(_markedView.frame, frame) {
            _markedView.frame = frame
        }
        _markedView.needsDisplay = true
    }
    func resetBlink() {
        var x: UInt32 = 0
        var y: UInt32 = 0
        let show =
            _renderer != nil && _grid != nil && _hasFocus && window?.isKeyWindow == true
            && window?.occlusionState.contains(.visible) == true && xst_cursor(_grid, &x, &y) & 1 != 0
            && !hasMarkedText()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if show {
            if _caret == nil {
                _caret = CALayer()
                _caret.masksToBounds = true
                _renderer.layer?.addSublayer(_caret)
            }
            _caret.frame = self.caretFrameInRenderer()
            _caret.contentsScale = self.window?.backingScaleFactor ?? 1
            _caret.backgroundColor = _cursor.cgColor
            _caret.isHidden = false
            if _appliedCursor["shape"] as? String == "block" {
                let scale = _caret.contentsScale
                let width = Int(ceil(_caret.bounds.width * scale))
                let height = Int(ceil(_caret.bounds.height * scale))
                if width > 0, height > 0,
                    let c = CGContext(
                        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                {
                    c.scaleBy(x: scale, y: scale)
                    drawCursorGlyph(c)
                    _caret.contents = c.makeImage()
                } else {
                    _caret.contents = nil
                }
            } else {
                _caret.contents = nil
            }
        } else {
            _caret?.removeFromSuperlayer()
            _caret = nil
        }
        CATransaction.commit()
        let active: Bool = show && ((_appliedCursor["blink"] as? NSNumber)?.boolValue ?? false)
        if active {
            if _blink == nil {
                let timer = DispatchSource.makeTimerSource(queue: .main)
                timer.setEventHandler { [weak self] in
                    guard let self, window?.firstResponder === self, let caret = _caret else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    caret.isHidden.toggle()
                    CATransaction.commit()
                }
                _blink = timer
                timer.resume()
            }
            _blink.schedule(deadline: .now() + 0.6, repeating: .milliseconds(600), leeway: .milliseconds(25))
        } else {
            _blink?.cancel()
            _blink = nil
        }
        self.updateMarkedView()
        self.updateInputAnchor()
    }
    func symbolFont() -> NSFont? {
        if _searchedSymbols { return _symbols }
        _searchedSymbols = true
        for family in [
            "Symbols Nerd Font Mono", "MesloLGM Nerd Font Mono", "Menlo for Powerline",
            "DejaVu Sans Mono for Powerline",
        ] {
            _symbols = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: _font.pointSize)
            if _symbols != nil { break }
        }
        return _symbols
    }
    private func applyFont(_ font: Profile) {
        let size = CGFloat((font["size"] as? NSNumber)?.doubleValue ?? 14)
        let family = font["family"] as? String ?? "System Mono"
        _font =
            family == "System Mono"
            ? nil : NSFontManager.shared.font(withFamily: family, traits: .fixedPitchFontMask, weight: 5, size: size)
        if _font == nil { _font = .monospacedSystemFont(ofSize: size, weight: .regular) }
        _glyphLines = [nil, nil]
        _symbols = nil
        _searchedSymbols = false
        _bold = NSFontManager.shared.convert(_font, toHaveTrait: .boldFontMask)
        let latin = (32...126).map { UniChar($0) }
        for weight in 0...1 {
            let face = (weight == 0 ? _font : _bold) as CTFont
            CTFontGetGlyphsForCharacters(face, latin, &_ascii[weight], 95)
            var bounds = [CGRect](repeating: .zero, count: 95)
            CTFontGetBoundingRectsForGlyphs(face, .horizontal, _ascii[weight], &bounds, 95)
            _asciiRight[weight] = bounds.map { $0.minX < 0 ? CGFloat.greatestFiniteMagnitude : $0.maxX }
        }
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(_font as CTFont, .horizontal, &_ascii[0][45], &advance, 1)
        _advance = advance.width
        _ch = ceil(_font.ascender - _font.descender + _font.leading + 2)
        _baseline = ceil(-_font.descender + 1)
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: "❯", attributes: [.font: _bold as NSFont]))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        _barMid = _baseline + (ink.isEmpty ? _font.capHeight / 2 : ink.midY)
    }
    func applyConfig() {
        let values = _config.values
        let theme = _config.colors()
        guard let font = values["font"] as? Profile, let cursor = values["cursor"] as? Profile else { return }
        let fontChanged = _appliedFont?.isEqual(to: font) != true
        let themeChanged = _appliedTheme?.isEqual(to: theme) != true
        guard fontChanged || themeChanged || _appliedCursor?.isEqual(to: cursor) != true else { return }
        if fontChanged {
            applyFont(font)
            _appliedFont = font as NSDictionary
        }
        if themeChanged {
            _appliedTheme = theme as NSDictionary
            _fg = xColor(theme["foreground"] as? String)
            _bg = xColor(theme["background"] as? String)
            _palette = (theme["ansi"] as? [String] ?? []).map { xColor($0) }
        }
        _appliedCursor = cursor as NSDictionary
        let color = cursor["color"] as? String
        _cursor = xColor(color == "accent" ? theme["accent"] as? String : color)
        _force = true
        updateSize()
        resetBlink()
    }
    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        _liveResize = true
    }
    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        _liveResize = false
        self.updateSize()
        self.prepareVisibleFrame()
    }
    override func setFrameSize(_ size: NSSize) {
        let changed: Bool = !NSEqualSizes(self.frame.size, size)
        super.setFrameSize(size)
        if !changed || (_grid == nil) || _cw <= 0 || (self.window == nil) {
            return
        }
        if _liveResize {
            // Keep the row images and shell grid stable while the window moves.
            // Output still updates normally. Only the viewport and input anchor move.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let _caret {
                _caret.frame = self.caretFrameInRenderer()
            }
            self.updateMarkedView()
            self.updateInputAnchor()
            _renderer?.needsDisplay = true
            _renderer?.displayIfNeeded()
            CATransaction.commit()
            return
        }
        self.updateSize()
        if RunLoop.current.currentMode == .eventTracking {
            _renderer?.displayIfNeeded()
        }
    }
    func updateSize() {
        guard let window, bounds.width > 2 * terminalPadding, bounds.height > 2 * terminalPadding else { return }
        let scale = window.backingScaleFactor
        _cw = max(1, ceil(_advance * scale) / scale)
        let cols = Int(max(1, min(1024, floor((bounds.width - 2 * terminalPadding) / _cw))))
        let rows = Int(max(1, min(1024, floor((bounds.height - topInset - terminalPadding) / _ch))))
        if cols != self.cols || rows != self.rows {
            endSelectionDrag()
            _anchor = 0
            _head = 0
            _force = true
            self.cols = cols
            self.rows = rows
            xst_resize(_grid, UInt32(cols), UInt32(rows))
            searchNeedsRefresh?()
            session.resizeCols(cols, rows: rows)
            if _scroller != nil { updateScroller() }
        }
        resetBlink()
        _renderer?.needsDisplay = true
    }

    private var localDirectory: String? {
        guard session.remoteHost == nil, session.foregroundSSH == 0 else { return nil }
        return session.workingDirectory ?? session.initialDirectory
    }
    func consume(_ data: Data) {
        let selected = !_selecting && _anchor != _head ? selectionText() : nil
        xst_output_directory(_grid, localDirectory)
        let scrolled = data.withUnsafeBytes { xst_feed(_grid, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
        let duration = xst_take_command_duration(_grid)
        if duration > 0 { commandFinished?(duration) }
        searchNeedsRefresh?()
        if scrolled && _renderer != nil && !_suspended { showScroller() } else if _scroller != nil { updateScroller() }
        if let selected, selected != selectionText() {
            _anchor = 0
            _head = 0
            _force = true
        }
        xst_reply(_grid, Unmanaged.passUnretained(session).toOpaque()) { context, bytes, count in
            guard let context, let bytes else { return }
            let session = Unmanaged<Session>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { session.send(Data(bytes: bytes, count: count)) }
        }
        resetBlink()
        _renderer?.needsDisplay = true
    }
    private func color(_ value: UInt32, fallback: NSColor) -> NSColor {
        if value == UInt32.max { return fallback }
        if value < 16 { return _palette[Int(value)] }
        if value < 256 { return extendedPalette[Int(value) - 16] }
        return NSColor(
            srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255,
            blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    private func flushASCII() {
        guard _run.count > 0, let c = _rowContext else { return }
        c.saveGState()
        c.clip(to: CGRect(x: CGFloat(_run.first) * _cw, y: 0, width: CGFloat(_run.count) * _cw, height: _ch))
        c.setFillColor(color(_run.foreground, fallback: _fg).cgColor)
        c.textMatrix = .identity
        CTFontDrawGlyphs((_run.bold ? _bold : _font) as CTFont, _run.glyphs, _run.positions, _run.count, c)
        c.restoreGState()
        _run.count = 0
    }
    private func cell(_ x: Int, _ bytes: UnsafePointer<UInt8>?, _ n: Int, _ width: Int, _ s: XStyle) {
        let pos = _paintOrigin + UInt64(_paintingRow * (cols + 1) + x)
        let selected = _anchor != _head && pos < max(_anchor, _head) && pos + UInt64(width) > min(_anchor, _head)
        let match = s.flags & searchMask != 0
        if !selected && !match && n == 0 && s.bg == UInt32.max && s.flags & 6 == 0 { return }
        let weight = Int(s.flags & 1)
        let bold = weight == 1
        let ascii = n == 1 ? Int(bytes?.pointee ?? 0) - 32 : -1
        let glyph = (0..<95).contains(ascii) ? _ascii[weight][ascii] : 0
        if !selected && !match && width == 1 && s.bg == UInt32.max && s.flags & (6 | UInt32(XST_DIRECTORY_LINK)) == 0
            && glyph != 0 && _asciiRight[weight][ascii] <= _cw
        {
            if _run.count > 0
                && (_run.count == _run.glyphs.count || _run.foreground != s.fg || _run.bold != bold
                    || x != _run.first + _run.count)
            {
                flushASCII()
            }
            if _run.count == 0 {
                _run.first = x
                _run.bold = bold
                _run.foreground = s.fg
            }
            _run.glyphs[_run.count] = glyph
            _run.positions[_run.count] = CGPoint(x: CGFloat(x) * _cw, y: _baseline)
            _run.count += 1
            return
        }
        flushASCII()
        guard let c = _rowContext else { return }
        let fg = color(s.fg, fallback: _fg)
        let bg = color(s.bg, fallback: _bg)
        let inverse = s.flags & 4 != 0
        let rect = CGRect(x: CGFloat(x) * _cw, y: 0, width: CGFloat(width) * _cw, height: _ch)
        if selected || match || inverse || s.bg != UInt32.max {
            let highlight: NSColor = s.flags & UInt32(XST_SEARCH_CURRENT) != 0 ? .systemOrange : .systemYellow
            let fill: NSColor = selected ? .selectedTextBackgroundColor : match ? highlight : inverse ? fg : bg
            c.setFillColor(fill.cgColor)
            c.fill(rect)
        }
        var ink: NSColor = selected ? .selectedTextColor : match ? .black : inverse ? bg : fg
        if !selected && !match && s.flags & UInt32(XST_DIRECTORY_LINK) != 0 { ink = color(6, fallback: _fg) }
        if n > 0, let bytes {
            c.saveGState()
            c.clip(to: rect)
            var point = CGPoint(x: rect.minX, y: _baseline)
            var face: NSFont = bold ? _bold : _font
            if glyph != 0 {
                var g = glyph
                c.setFillColor(ink.cgColor)
                c.textMatrix = .identity
                CTFontDrawGlyphs(face as CTFont, &g, &point, 1, c)
            } else if n == 3, bytes[0] == 0xee, bytes[1] == 0x82, bytes[2] == 0xb6 || bytes[2] == 0xb4 {
                c.setFillColor(ink.cgColor)
                c.fillEllipse(
                    in: CGRect(
                        x: bytes[2] == 0xb6 ? rect.minX : rect.minX - rect.width, y: 0, width: rect.width * 2,
                        height: rect.height))
            } else {
                let string = String(decoding: UnsafeBufferPointer(start: bytes, count: n), as: UTF8.self)
                var g: CGGlyph = 0
                if var first = string.utf16.first, (0xe000...0xf8ff).contains(first),
                    !CTFontGetGlyphsForCharacters(face as CTFont, &first, &g, 1)
                {
                    face = symbolFont() ?? face
                }
                if _glyphLines[weight] == nil {
                    _glyphLines[weight] = NSCache()
                    _glyphLines[weight]?.countLimit = 128
                }
                drawCellText(c, string, face, ink, point, rect, _glyphLines[weight])
            }
            c.restoreGState()
        }
        if s.flags & 2 != 0 {
            c.setFillColor(ink.cgColor)
            c.fill(CGRect(x: rect.minX, y: 1, width: rect.width, height: 1))
        }
    }

    private func paintRow(_ row: Int, layer: CALayer, scale: CGFloat, colorSpace: CGColorSpace) -> Bool {
        var extent = RowExtent(
            start: _paintOrigin + UInt64(row * (cols + 1)), low: min(_anchor, _head), high: max(_anchor, _head))
        xst_row(_grid, UInt32(row), true, &extent) { context, x, p, n, width, style in
            guard let extent = context?.assumingMemoryBound(to: RowExtent.self) else { return }
            let pos = extent.pointee.start + UInt64(x)
            let selected =
                extent.pointee.low != extent.pointee.high && pos < extent.pointee.high
                && pos + UInt64(width) > extent.pointee.low
            if (n > 0 && !(n == 1 && p?.pointee == 32)) || style.bg != UInt32.max || style.flags & (6 | searchMask) != 0
                || selected
            {
                extent.pointee.columns = Int(x) + Int(width)
            }
        }
        guard extent.columns > 0 else {
            layer.contents = nil
            layer.bounds = .zero
            return true
        }
        let width = Int(ceil(CGFloat(extent.columns) * _cw * scale))
        let height = Int(ceil(_ch * scale))
        let format = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                bitmapInfo: format)
        else { return false }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        _rowContext = context
        _paintingRow = row
        xst_row(_grid, UInt32(row), true, Unmanaged.passUnretained(self).toOpaque()) { ctx, x, p, n, w, s in
            guard let ctx else { return }
            let term = Unmanaged<Terminal>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { term.cell(Int(x), p, n, Int(w), s) }
        }
        flushASCII()
        _rowContext = nil
        guard let image = context.makeImage() else { return false }
        layer.contents = image
        layer.bounds = CGRect(x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        return true
    }
    func prepareVisibleFrame() {
        if _force || _rowLayers.isEmpty { paintTerminal() }
    }
    func paintTerminal() {
        guard _grid != nil, let renderer = _renderer, !_suspended, let window, !window.isMiniaturized, !NSApp.isHidden
        else { return }
        xst_directory_links(_grid, localDirectory)
        let reuse = !_force && !_paintedSelection && _anchor == _head && _rowLayers.count == rows
        let copy = xst_begin_frame(_grid, UInt32(rows), reuse)
        if !reuse && _firstSlot != 0 {
            _firstSlot = 0
            _force = true
        }
        if copy.count != 0 { _firstSlot = (_firstSlot + rows + Int(copy.source) - Int(copy.destination)) % rows }
        _paintedSelection = _anchor != _head
        _paintOrigin = xst_viewport_origin(_grid)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        updatePaneGrip()
        while _rowLayers.count > rows { _rowLayers.removeLast().removeFromSuperlayer() }
        while _rowLayers.count < rows {
            let layer = CALayer()
            layer.contentsFormat = .RGBA8Uint
            renderer.layer?.insertSublayer(layer, at: 0)
            _rowLayers.append(layer)
        }
        let space = window.colorSpace ?? window.screen?.colorSpace
        guard let rgb = (space?.colorSpaceModel == .rgb ? space : NSColorSpace.sRGB)?.cgColorSpace else { return }
        var complete = true
        for row in 0..<rows {
            let layer = _rowLayers[(_firstSlot + row) % rows]
            if (_force || xst_row_dirty(_grid, UInt32(row)))
                && !paintRow(row, layer: layer, scale: window.backingScaleFactor, colorSpace: rgb)
            {
                complete = false
            }
            guard layer.contents != nil else { continue }
            let rect = NSRect(
                x: terminalPadding, y: renderer.bounds.height - topInset - CGFloat(row + 1) * _ch,
                width: layer.bounds.width,
                height: layer.bounds.height)
            let frame = renderer.convertToLayer(rect)
            if layer.frame != frame { layer.frame = frame }
        }
        _force = !complete
    }
    override func keyDown(with event: NSEvent) {
        if _gripState != .idle && event.keyCode == 53 {
            cancelPaneDrag()
            return
        }
        returnToPrompt()
        if hasMarkedText() && event.keyCode == 53 {
            inputContext?.discardMarkedText()
            unmarkText()
            return
        }
        if !hasMarkedText() {
            guard let k = event.charactersIgnoringModifiers?.utf16.first else { return }
            if event.modifierFlags.contains(.control), k < 128 {
                session.send(Data([UInt8(k == 63 ? 127 : k & 31)]))
                return
            }
            let arrows: [UInt16: String] = [
                0xf700: "A", 0xf701: "B", 0xf703: "C", 0xf702: "D", 0xf729: "H", 0xf72b: "F",
            ]
            if let suffix = arrows[k] {
                var x: UInt32 = 0
                var y: UInt32 = 0
                sendText((xst_cursor(_grid, &x, &y) & 2 != 0 ? "\u{1b}O" : "\u{1b}[") + suffix)
                return
            }
            if k == 0xf728 {
                sendText("\u{1b}[3~")
                return
            }
        }
        if inputContext?.handleEvent(event) != true { interpretKeyEvents([event]) }
    }
    func sendText(_ text: String) {
        returnToPrompt()
        session.send(Data(text.utf8))
    }
    override func doCommand(by selector: Selector) {
        switch NSStringFromSelector(selector) {
        case "insertNewline:", "insertLineBreak:": sendText("\r")
        case "deleteBackward:": sendText("\u{7f}")
        case "insertTab:": sendText("\t")
        case "cancelOperation:":
            if hasMarkedText() {
                inputContext?.discardMarkedText()
                unmarkText()
            } else {
                sendText("\u{1b}")
            }
        default: break
        }
    }
    func hasMarkedText() -> Bool { !_marked.isEmpty }
    func markedRange() -> NSRange { NSRange(location: hasMarkedText() ? 0 : NSNotFound, length: _marked.utf16.count) }
    func selectedRange() -> NSRange { hasMarkedText() ? _selection : NSRange() }
    func setMarkedText(_ value: Any, selectedRange range: NSRange, replacementRange: NSRange) {
        let wasMarked = hasMarkedText()
        _marked = (value as? NSAttributedString)?.string ?? value as? String ?? ""
        let length = _marked.utf16.count
        let start = min(range.location, length)
        _selection = NSRange(location: start, length: min(range.length, length - start))
        if wasMarked != hasMarkedText() { resetBlink() } else { updateMarkedView() }
    }
    func unmarkText() {
        guard hasMarkedText() else { return }
        _marked = ""
        _selection = NSRange()
        resetBlink()
    }
    func insertText(_ value: Any, replacementRange: NSRange) {
        unmarkText()
        if let text = (value as? NSAttributedString)?.string ?? value as? String { sendText(text) }
    }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard range.location < _marked.utf16.count else { return nil }
        let part = NSIntersectionRange(range, markedRange())
        actualRange?.pointee = part
        return NSAttributedString(string: (_marked as NSString).substring(with: part))
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        var rect = inputCell()
        if hasMarkedText() {
            let width = ceil(_marked.size(withAttributes: [.font: _font as NSFont]).width)
            rect.size.width = min(max(_cw, width), max(_cw, bounds.width - terminalPadding - rect.minX))
        }
        actualRange?.pointee = NSRange(location: 0, length: _marked.utf16.count)
        return window?.convertToScreen(convert(rect, to: nil)) ?? .zero
    }
}
