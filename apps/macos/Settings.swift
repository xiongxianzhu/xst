import AppKit
import CoreText
import UniformTypeIdentifiers

let settingsSearchTop: CGFloat = 70
let recommendedFamily: String! = "MesloLGS Nerd Font Mono"
let mesloDownload: String! = "https://github.com/ryanoasis/nerd-fonts/releases/latest/download/Meslo.zip"
// Share the transparent artwork between the sidebar and the icon picker.
// Only the classic glyph follows the label colour.
@MainActor func settingsMark(_ style: String!) -> NSImage? {
    let classic: Bool = (style == "classic")
    let image: NSImage! = Bundle.main.image(forResource: classic ? "ClassicPreview" : "CursorCatPreview")
    image.isTemplate = classic
    return image
}
@MainActor func focusableSetting(_ view: NSView!) -> NSControl? {
    if (view is NSControl) && (view as? NSControl)?.isEnabled == true && view.acceptsFirstResponder {
        return view as? NSControl
    }
    for child in view.subviews {
        let found = focusableSetting(child)
        if found != nil {
            return found
        }
    }
    return nil
}
class SidebarDivider: NSView {
    private var _grabOffset: CGFloat = 0.0
    var resizeSidebar: ((CGFloat) -> Void)!
    override func resetCursorRects() {
        super.resetCursorRects()
        self.addCursorRect(self.bounds, cursor: NSCursor.resizeLeftRight)
    }
    override var mouseDownCanMoveWindow: Bool {
        return false
    }
    override func mouseDown(with event: NSEvent) {
        _grabOffset = event.locationInWindow.x - NSMidX(self.frame)
    }
    override func mouseDragged(with event: NSEvent) {
        self.resizeSidebar?(event.locationInWindow.x - _grabOffset)
    }
}
class PaletteChip: NSButton {
    var swatch: NSColor!
    var chosen: Bool = false
    override func draw(_ dirty: NSRect) {
        let tile: NSRect = NSInsetRect(self.bounds, 1, 1)
        self.swatch.setFill()
        NSBezierPath(roundedRect: tile, xRadius: 4, yRadius: 4).fill()
        if !self.chosen {
            return
        }
        let rgb: NSColor! = self.swatch.usingColorSpace(.sRGB)
        let light: CGFloat = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
        ((light > 0.52) ? NSColor.black : NSColor.white).setStroke()
        let tick = NSBezierPath()
        let x: CGFloat = NSMidX(tile)
        let y: CGFloat = NSMidY(tile)
        let up: CGFloat = self.isFlipped ? -1 : 1
        tick.move(to: NSMakePoint(x - 5, y))
        tick.line(to: NSMakePoint(x - 1.5, y - 3.5 * up))
        tick.line(to: NSMakePoint(x + 5, y + 4 * up))
        tick.lineWidth = 1.8
        tick.lineCapStyle = .round
        tick.lineJoinStyle = .round
        tick.stroke()
    }
}
class IconChoiceButton: NSButton {
    private var _pointerArea: NSTrackingArea!
    private var _hover: Bool = false
    private var _preview: NSImageView!
    private var _accent: NSColor!
    var preview: NSImageView! {
        get {
            return self._preview
        }
        set {
            self._preview = newValue
        }
    }
    var accent: NSColor! {
        get {
            return self._accent
        }
        set {
            self._accent = newValue
        }
    }
    override var isFlipped: Bool {
        return true
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit: NSView! = super.hitTest(point)
        return (hit == _preview) ? self : hit
    }
    override var acceptsFirstResponder: Bool {
        return true
    }
    func updateFill() {
        if _accent == nil {
            return
        }
        let selected = self.state == NSControl.StateValue.on
        let focus: Bool = self.window?.isKeyWindow == true && self.window?.firstResponder == self
        let hover: Bool = self.window?.isKeyWindow == true && _hover
        var strength: CGFloat = selected ? 0.17 : 0
        if focus {
            strength += 0.12
        }
        if self.isHighlighted {
            strength += 0.1
        } else if hover {
            strength += 0.055
        }
        let color: NSColor! = (selected || focus) ? _accent : NSColor.labelColor
        let fill: CGColor = color.withAlphaComponent(strength).cgColor
        guard let layer else { return }
        if layer.backgroundColor == fill {
            return
        }
        if xMotionEnabled() && self.window?.isVisible == true && !self.isHighlighted {
            let fade = CABasicAnimation(keyPath: "backgroundColor")
            fade.fromValue = (layer.presentation() ?? layer).backgroundColor
            fade.toValue = fill
            fade.timingFunction = CAMediaTimingFunction(name: CAMediaTimingFunctionName.easeOut)
            fade.duration = 0.12
            layer.add(fade, forKey: "xst.iconChoice")
        } else {
            layer.removeAnimation(forKey: "xst.iconChoice")
        }
        layer.backgroundColor = fill
    }
    override func mouseEntered(with event: NSEvent) {
        _hover = true
        self.updateFill()
    }
    override func mouseExited(with event: NSEvent) {
        _hover = false
        self.updateFill()
    }
    override func becomeFirstResponder() -> Bool {
        let accepted: Bool = super.becomeFirstResponder()
        self.needsDisplay = true
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let resigned: Bool = super.resignFirstResponder()
        self.needsDisplay = true
        return resigned
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if _pointerArea == nil {
            _pointerArea = NSTrackingArea(
                rect: NSZeroRect,
                options: [
                    NSTrackingArea.Options.mouseEnteredAndExited, NSTrackingArea.Options.activeInKeyWindow,
                    NSTrackingArea.Options.inVisibleRect,
                ], owner: self, userInfo: nil)
            self.addTrackingArea(_pointerArea)
        }
    }
    override func draw(_ dirty: NSRect) {
        let selected = self.state == NSControl.StateValue.on
        self.updateFill()
        let center: CGFloat = NSMidX(self.bounds)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key.font: xInterfaceFont(13, selected ? NSFont.Weight.semibold : NSFont.Weight.regular),
            NSAttributedString.Key.foregroundColor: NSColor.labelColor,
        ]
        let size: NSSize = self.title.size(withAttributes: attrs)
        self.title.draw(at: NSMakePoint(round(center - size.width / 2), 53), withAttributes: attrs)
    }
}
// Keep the navigation text on one grid, regardless of the SF Symbol's aspect ratio.
class SidebarButton: NSButton {
    var current: Bool = false
    var symbol: NSImage!
    override var acceptsFirstResponder: Bool {
        return true
    }
    override func becomeFirstResponder() -> Bool {
        let accepted: Bool = super.becomeFirstResponder()
        self.needsDisplay = true
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let resigned: Bool = super.resignFirstResponder()
        self.needsDisplay = true
        return resigned
    }
    override func draw(_ dirty: NSRect) {
        let focused = self.window?.firstResponder == self
        let solid: Bool =
            NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        if (self.current && solid) || focused || self.isHighlighted {
            let opacity: CGFloat = self.isHighlighted ? 0.16 : (solid ? 0.18 : 0.05)
            NSColor.labelColor.withAlphaComponent(opacity).setFill()
            let radius: CGFloat = NSHeight(self.bounds) / 2
            NSBezierPath(roundedRect: self.bounds, xRadius: radius, yRadius: radius).fill()
        }
        let ink: NSColor = self.current ? NSColor.labelColor : NSColor.labelColor.withAlphaComponent(0.78)
        let style: NSImage.SymbolConfiguration! = NSImage.SymbolConfiguration(paletteColors: [ink])
        let image: NSImage! = self.symbol.withSymbolConfiguration(style)
        let factor: CGFloat = CGFloat(min(17 / max(1, image.size.width), 17 / max(1, image.size.height)))
        let size: NSSize = NSMakeSize(image.size.width * factor, image.size.height * factor)
        image.draw(
            in: NSMakeRect(
                22 - size.width / 2, round((NSHeight(self.bounds) - size.height) / 2), size.width, size.height),
            from: NSZeroRect, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key.font: self.font ?? xInterfaceFont(13, .regular),
            NSAttributedString.Key.foregroundColor: ink,
        ]
        let height: CGFloat = self.title.size(withAttributes: attrs).height
        self.title.draw(at: NSMakePoint(40, round((NSHeight(self.bounds) - height) / 2)), withAttributes: attrs)
    }
}
class SampleBox: NSBox {
    var photo: Wallpaper!
    var strength: CGFloat = 0.0
    override func draw(_ dirty: NSRect) {
        super.draw(dirty)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: self.bounds, xRadius: self.cornerRadius, yRadius: self.cornerRadius).addClip()
        self.photo.draw(in: self.bounds, fraction: self.strength, operation: .sourceOver)
        NSGraphicsContext.restoreGraphicsState()
    }
}
class SettingsDocument: NSView {
    override var isFlipped: Bool {
        return true
    }
}
@MainActor class SettingsSearchItem: NSObject {
    var title = ""
    var location = ""
    var searchable = ""
    var page: Int = 0
    var view: NSView!
}
class SettingsResultsTable: NSTableView {
    override func keyDown(with event: NSEvent) {
        if (event.charactersIgnoringModifiers == "\r") || (event.charactersIgnoringModifiers == "\u{3}") {
            self.sendAction(self.action, to: self.target)
        } else if event.keyCode == 53 {
            let field: NSSearchField! = (self.window as? SettingsWindow)?.settingsSearch
            field.stringValue = ""
            field.sendAction(field.action, to: field.target)
            field.selectText(nil)
        } else {
            super.keyDown(with: event)
        }
    }
}
class Settings: NSWindowController {
    required init?(coder: NSCoder) { nil }
    private var _fonts: NSPopUpButton!
    private var _preset: NSPopUpButton!
    private var _presetMode: String!
    private var _config: Config!
    private(set) var _palettePopover: NSPopover!
    private weak var _paletteWell: NSColorWell?
    private(set) var _controls: [NSControl] = []
    private var _section: NSStackView!
    private var _content: NSStackView!
    private var _sections = [NSStackView]()
    private(set) var _groupSurfaces: [NSBox] = []
    private var _loadedPages = IndexSet()
    private(set) var _navigation: NSStackView!
    private(set) var _rail: NSView!
    private(set) var surface: WindowSurface!
    private(set) var _selectionGlass: XSTSelectionGlass!
    private var _divider: SidebarDivider!
    private var _preferredSidebarWidth: CGFloat = 0.0
    private(set) var _pages: [NSView] = []
    private var _canvas: NSView!
    private(set) var _scroll: NSScrollView!
    private(set) var _settingsSearch: NSSearchField!
    private(set) var _resultsTable: NSTableView!
    private var _resultsScroll: NSScrollView!
    private(set) var _noResults: NSTextField!
    private var _searchIndex = [SettingsSearchItem]()
    private var _matches = [SettingsSearchItem]()
    private var _groupName: String!
    private var _fontsLoaded: Bool = false
    private var _sampleBox: SampleBox!
    private var _removePhoto: NSButton!
    private(set) var _iconChoices: [IconChoiceButton]!
    private(set) var _sidebarLogo: NSImageView!
    private var _aboutLogo: NSImageView!
    private(set) var _remoteHosts: RemoteHostsView!
    private(set) var proxyForm: TerminalProxyForm?
    private var _updateStatus: NSTextField!
    private var _checkUpdates: NSButton!
    private var _viewUpdate: NSButton!
    private var _shownAppIcon: String!
    private var _photoName: NSTextField!
    private var _photoPercent: NSTextField!
    private(set) var _cursorHex: NSTextField!
    private var _sample: NSTextField!
    private var _samplePath: NSTextField!
    private var _sampleBranch: NSTextField!
    private(set) var _keyButtons = [String: NSButton]()
    private var _keyMonitor: Any?
    private(set) var _recording: String!
    private var _hexValues = [String: NSTextField]()
    private(set) var _navButtons: [NSButton] = []
    private(set) var _status: NSTextField!
    private var _opacityLabel: NSTextField!
    private var _selectedPage: Int = 0
    var selectedPage: Int {
        get {
            return _selectedPage
        }
        set(index) {
            if !_pages.indices.contains(index) {
                return
            }
            let switching: Bool = self.window?.isVisible == true && index != _selectedPage
            if !_settingsSearch.stringValue.isEmpty {
                _settingsSearch.stringValue = ""
                self.updateSearch(nil)
            }
            self.cancelRecording()
            let navigation: NSButton! = _navButtons[Int(index)]
            self.window?.initialFirstResponder = navigation
            self.window?.makeFirstResponder(navigation)
            _selectedPage = index
            if !_loadedPages.contains(index) {
                self.loadPage(index)
                self.refresh()
            }
            var i: Int = 0
            while i < _pages.count {
                defer {
                    i += 1
                }
                let selected = i == index
                _pages[Int(i)].isHidden = !selected
                let b: NSButton! = _navButtons[Int(i)]
                b.font = xInterfaceFont(13, selected ? NSFont.Weight.semibold : NSFont.Weight.regular)
                (b as? SidebarButton)?.current = selected
                b.needsDisplay = true
                b.contentTintColor = selected ? NSColor.labelColor : NSColor.secondaryLabelColor
                b.setAccessibilityValue(selected ? 1 : 0)
            }
            self.resizeDocument(nil)
            _scroll.contentView.scroll(to: NSZeroPoint)
            _scroll.reflectScrolledClipView(_scroll.contentView)
            if switching {
                xRevealContent(_scroll, 0.15)
            }
        }
    }
    var connectRemoteHost: ((String?) -> Void)!
    convenience init?(config cfg: Config!) {
        self.init(config: cfg, page: .appearance)
    }
    init?(config cfg: Config!, page: SettingsPage) {
        let w = SettingsWindow(
            contentRect: NSMakeRect(0, 0, 776, 560),
            styleMask: [
                NSWindow.StyleMask.titled, NSWindow.StyleMask.closable, NSWindow.StyleMask.resizable,
                NSWindow.StyleMask.miniaturizable, NSWindow.StyleMask.fullSizeContentView,
            ], backing: .buffered, defer: false)
        super.init(window: w)
        w.dialogConfig = cfg
        _config = cfg
        _controls = []
        let titleHeight: CGFloat = NSHeight(w.frame) - NSHeight(w.contentLayoutRect)
        w.setContentSize(NSMakeSize(776, 560 + titleHeight))
        w.contentMinSize = NSMakeSize(736, 375 + titleHeight)
        w.collectionBehavior.insert(.fullScreenNone)
        w.title = XText("xst 设置", "xst Settings")
        w.center()
        _groupSurfaces = []
        w.titlebarAppearsTransparent = true
        w.titlebarSeparatorStyle = .none
        surface = WindowSurface(in: w)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        _pages = []
        _navButtons = []
        let rail = NSView(frame: NSMakeRect(0, 0, 174, 560))
        _rail = rail
        _preferredSidebarWidth = NSWidth(rail.frame)
        rail.autoresizingMask = NSView.AutoresizingMask.height
        w.contentView?.addSubview(rail)
        _sidebarLogo = NSImageView()
        _sidebarLogo.imageScaling = .scaleProportionallyUpOrDown
        _sidebarLogo.frame = NSMakeRect(24, 504, 26, 26)
        _sidebarLogo.autoresizingMask = NSView.AutoresizingMask.minYMargin
        rail.addSubview(_sidebarLogo)
        let brand = NSTextField(labelWithString: "xst")
        brand.font = xInterfaceFont(20, NSFont.Weight.semibold)
        brand.sizeToFit()
        brand.setFrameOrigin(NSMakePoint(59, round(NSMidY(_sidebarLogo.frame) - NSHeight(brand.frame) / 2)))
        brand.autoresizingMask = NSView.AutoresizingMask.minYMargin
        rail.addSubview(brand)
        _selectionGlass = XSTSelectionGlass()
        rail.addSubview(_selectionGlass)
        _navigation = NSStackView()
        _navigation.orientation = .vertical
        _navigation.distribution = .fillEqually
        _navigation.spacing = 4
        _navigation.translatesAutoresizingMaskIntoConstraints = false
        rail.addSubview(_navigation)
        NSLayoutConstraint.activate([
            _navigation.topAnchor.constraint(
                equalTo: rail.topAnchor, constant: settingsSearchTop + settingsFieldHeight + 12),
            _navigation.bottomAnchor.constraint(lessThanOrEqualTo: rail.bottomAnchor, constant: -8),
            _navigation.leadingAnchor.constraint(equalTo: rail.leadingAnchor, constant: 12),
            _navigation.trailingAnchor.constraint(equalTo: rail.trailingAnchor, constant: -12),
        ])
        _scroll = NSScrollView(frame: NSMakeRect(174, 30, 602, 530))
        _scroll.autoresizingMask = [NSView.AutoresizingMask.height, NSView.AutoresizingMask.width]
        _scroll.drawsBackground = false
        _scroll.hasVerticalScroller = true
        _scroll.autohidesScrollers = true
        _scroll.scrollerStyle = .overlay
        _canvas = SettingsDocument(frame: _scroll.bounds)
        _scroll.documentView = _canvas
        w.contentView?.addSubview(_scroll)
        self.installSearchInRail(rail)
        self.addPage(XText("外观", "Appearance"), symbol: "circle.lefthalf.filled")
        self.addPage(XText("配色", "Colors"), symbol: "swatchpalette")
        self.addPage(XText("终端", "Terminal"), symbol: "terminal")
        self.addPage(XText("快捷键", "Shortcuts"), symbol: "keyboard")
        self.addPage(XText("远程主机", "Remote Hosts"), symbol: "server.rack")
        self.addPage(XText("关于", "About"), symbol: "info.circle")
        // Keep the existing page numbers on the settings pipe, with About last in the sidebar.
        self.addPage(XText("网络代理", "Network Proxy"), symbol: "network", before: .about)
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowLostFocus(_:)), name: NSWindow.didResignKeyNotification, object: w)
        NotificationCenter.default.addObserver(
            self, selector: #selector(resizeDocument(_:)), name: NSWindow.didResizeNotification, object: w)
        _status = NSTextField(wrappingLabelWithString: "")
        _status.frame = NSMakeRect(192, 3, 488, 30)
        _status.autoresizingMask = NSView.AutoresizingMask.width
        _status.textColor = NSColor.systemRed
        w.contentView?.addSubview(_status)
        _divider = SidebarDivider()
        _divider.resizeSidebar = { [weak weakPanel = self] (width: CGFloat) -> Void in
            let panel = weakPanel
            if panel == nil {
                return
            }
            if let panel { panel._preferredSidebarWidth = panel.constrainedSidebarWidth(width) }
            panel?.resizeDocument(nil)
        }
        w.contentView?.addSubview(_divider)
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh() }
        }
        self.selectedPage = max(0, min(SettingsPage.count.rawValue - 1, page.rawValue))
    }
    isolated deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        appearanceObservation?.invalidate()
        if let _keyMonitor {
            NSEvent.removeMonitor(_keyMonitor)
        }
    }
    func addPage(_ name: String!, symbol: String!, before: SettingsPage? = nil) {
        let button = SidebarButton(title: name, target: self, action: #selector(choosePage(_:)))
        button.focusRingType = .none
        button.symbol = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.alignment = NSTextAlignment.left
        button.isBordered = false
        button.tag = _pages.count
        button.wantsLayer = true
        button.layer?.cornerRadius = 18
        let height = button.heightAnchor.constraint(equalToConstant: 36)
        height.priority = .defaultHigh
        height.isActive = true
        _navigation.insertArrangedSubview(button, at: before?.rawValue ?? _navButtons.count)
        button.widthAnchor.constraint(equalTo: _navigation.widthAnchor).isActive = true
        _navButtons.append(button)
        let page = NSView()
        page.frame = _canvas.bounds
        page.autoresizingMask = [NSView.AutoresizingMask.width, NSView.AutoresizingMask.height]
        _canvas.addSubview(page)
        _pages.append(page)
        _section = NSStackView()
        _sections.append(_section)
        _content = _section
        _section.orientation = .vertical
        _section.alignment = NSLayoutConstraint.Attribute.leading
        _section.spacing = 8
        _section.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(_section)
        NSLayoutConstraint.activate([
            _section.topAnchor.constraint(equalTo: page.topAnchor, constant: 28),
            _section.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 32),
            _section.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -32),
        ])
        let heading = NSTextField(labelWithString: name)
        heading.font = xInterfaceFont(23, NSFont.Weight.semibold)
        _section.addArrangedSubview(heading)
        _section.setCustomSpacing(24, after: heading)
    }
    @objc func choosePage(_ sender: NSButton!) {
        self.selectedPage = sender.tag
    }
    func indexSetting(_ title: String!, view: NSView!, keys: [String]) {
        let item = SettingsSearchItem()
        item.page = Int(_sections.firstIndex(of: _section) ?? 0)
        item.title = title
        item.view = view
        item.location = String(format: "%@ › %@", _navButtons[Int(item.page)].title, _groupName)
        item.searchable = [title ?? "", item.location, keys.joined(separator: " ")].joined(separator: " ")
        _searchIndex.append(item)
    }
    func controlTextDidChange(_ note: Notification) {
        if note.object as? NSSearchField === _settingsSearch {
            self.updateSearch(nil)
        }
    }
    @objc func updateSearch(_ sender: AnyObject!) {
        let query: String! = _settingsSearch.stringValue.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        if !query.isEmpty && (_resultsScroll == nil) {
            self.installSearchResults()
        }
        let opening: Bool = !query.isEmpty && _resultsScroll.isHidden
        _scroll.isHidden = !query.isEmpty
        _resultsScroll?.isHidden = query.isEmpty
        _noResults?.isHidden = true
        if query.isEmpty {
            _matches.removeAll()
            _resultsTable?.reloadData()
            return
        }
        // Lazy setting pages stay unloaded until the user actually searches.
        if _loadedPages.count < _pages.count {
            var page: Int = 0
            while page < _pages.count {
                defer {
                    page += 1
                }
                self.loadPage(page)
            }
            self.refresh()
        }
        let terms = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        _matches = _searchIndex.filter { item in terms.allSatisfy { item.searchable.localizedStandardContains($0) } }
        _resultsTable?.reloadData()
        _noResults.isHidden = _matches.count > 0
        if !_matches.isEmpty {
            _resultsTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            _resultsTable.scrollRowToVisible(0)
        }
        if opening {
            xRevealContent(_resultsScroll, 0.12)
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int {
        return _matches.count
    }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column else { return nil }
        let name: Bool = (column.identifier.rawValue == "name")
        var cell: NSTableCellView! =
            tableView.makeView(withIdentifier: column.identifier, owner: self) as? NSTableCellView
        if cell == nil {
            cell = NSTableCellView()
            cell.identifier = column.identifier
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = NSLineBreakMode.byTruncatingTail
            text.font = xInterfaceFont(name ? 13 : 12, NSFont.Weight.regular)
            text.textColor = name ? NSColor.labelColor : NSColor.secondaryLabelColor
            text.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(text)
            cell.textField = text
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        cell.textField?.stringValue = name ? _matches[row].title : _matches[row].location
        return cell
    }
    @objc func openSearchResult(_ sender: AnyObject!) {
        let row: Int = _resultsTable.selectedRow
        if row < 0 || Int(row) >= _matches.count {
            return
        }
        let item: SettingsSearchItem! = _matches[row]
        self.selectedPage = item.page
        self.window?.contentView?.layoutSubtreeIfNeeded()
        let target = focusableSetting(item.view)
        if target != nil {
            self.window?.makeFirstResponder(target)
        }
        item.view.scrollToVisible(NSInsetRect(item.view.bounds, 0, -12))
    }
    func control(_ control: NSControl, textView editor: NSTextView, doCommandBy command: Selector) -> Bool {
        if control != _settingsSearch || editor.hasMarkedText() {
            return false
        }
        if command == #selector(cancelOperation(_:)) {
            _settingsSearch.stringValue = ""
            self.updateSearch(nil)
            self.window?.makeFirstResponder(_navButtons[_selectedPage])
            return true
        }
        if _resultsScroll?.isHidden != false {
            return false
        }
        if command == #selector(insertNewline(_:)) {
            self.openSearchResult(nil)
            return true
        }
        if (command == #selector(moveUp(_:)) || command == #selector(moveDown(_:))) && !_matches.isEmpty {
            var row: Int = _resultsTable.selectedRow + ((command == #selector(moveUp(_:))) ? -1 : 1)
            row = max(0, min(Int(_matches.count) - 1, row))
            _resultsTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            _resultsTable.scrollRowToVisible(row)
            return true
        }
        return false
    }
    func installSearchInRail(_ rail: NSView!) {
        let y: CGFloat = NSHeight(rail.bounds) - settingsSearchTop - settingsFieldHeight
        let well = XSTSearchWell(frame: NSMakeRect(12, y, NSWidth(rail.bounds) - 24, settingsFieldHeight))
        well.autoresizingMask = [NSView.AutoresizingMask.minYMargin, NSView.AutoresizingMask.width]
        _settingsSearch = well.field
        _settingsSearch.placeholderString = XText("搜索设置", "Search settings")
        _settingsSearch.setAccessibilityLabel(_settingsSearch.placeholderString)
        _settingsSearch.delegate = self
        _settingsSearch.sendsSearchStringImmediately = true
        _settingsSearch.target = self
        _settingsSearch.action = #selector(updateSearch(_:))
        (self.window as? SettingsWindow)?.settingsSearch = _settingsSearch
        rail.addSubview(well)
    }
    func installSearchResults() {
        _resultsTable = SettingsResultsTable()
        _resultsTable.headerView = nil
        _resultsTable.dataSource = self
        _resultsTable.delegate = self
        _resultsTable.rowHeight = 32
        _resultsTable.style = .inset
        _resultsTable.backgroundColor = NSColor.clear
        _resultsTable.setAccessibilityLabel(XText("搜索结果", "Search results"))
        for key in ["name", "location"] {
            let column = NSTableColumn(identifier: .init(key))
            column.width = (key == "name") ? 230 : 210
            column.resizingMask = .autoresizingMask
            _resultsTable.addTableColumn(column)
        }
        _resultsTable.target = self
        _resultsTable.action = #selector(openSearchResult(_:))
        _resultsTable.doubleAction = #selector(openSearchResult(_:))
        let root: NSView! = self.window?.contentView
        _resultsScroll = NSScrollView(frame: NSInsetRect(_scroll.frame, 20, 16))
        _resultsScroll.autoresizingMask = [NSView.AutoresizingMask.height, NSView.AutoresizingMask.width]
        _resultsScroll.hasVerticalScroller = true
        _resultsScroll.autohidesScrollers = true
        _resultsScroll.drawsBackground = false
        _resultsScroll.documentView = _resultsTable
        _resultsScroll.isHidden = true
        root.addSubview(_resultsScroll)
        _noResults = NSTextField(labelWithString: XText("没有找到匹配的设置", "No matching settings"))
        _noResults.textColor = NSColor.secondaryLabelColor
        _noResults.alignment = NSTextAlignment.center
        _noResults.translatesAutoresizingMaskIntoConstraints = false
        _noResults?.isHidden = true
        root.addSubview(_noResults)
        NSLayoutConstraint.activate([
            _noResults.centerXAnchor.constraint(equalTo: _resultsScroll.centerXAnchor),
            _noResults.centerYAnchor.constraint(equalTo: _resultsScroll.centerYAnchor),
        ])
    }
    func loadPage(_ index: Int) {
        if !_loadedPages.contains(index) {
            _loadedPages.insert(index)
            _section = _sections[Int(index)]
            _content = _section
            switch index {
            case SettingsPage.appearance.rawValue:
                self.buildAppearance()
            case SettingsPage.colors.rawValue:
                self.buildColors()
            case SettingsPage.terminal.rawValue:
                self.buildTerminal()
            case SettingsPage.shortcuts.rawValue:
                self.addShortcuts()
            case SettingsPage.remoteHosts.rawValue:
                self.buildRemoteHosts()
            case SettingsPage.proxy.rawValue:
                self.group(XText("本地终端", "Local terminals"))
                let form = TerminalProxyForm(config: _config)
                proxyForm = form
                _content.addArrangedSubview(form)
                form.widthAnchor.constraint(equalTo: _content.widthAnchor).isActive = true
                form.resized = { [weak self] in self?.resizeDocument(nil) }
                self.indexSetting(XText("代理模式", "Proxy mode"), view: form.mode, keys: [
                    "terminalProxy", "http_proxy", "https_proxy", "all_proxy", "no_proxy", "SOCKS5",
                    XText("系统代理 直连 自定义 代理协议 地址和端口 账号 密码 测试连接", "System proxy Direct Custom Protocol Host Port User Password Test connection"),
                ])
            case SettingsPage.about.rawValue:
                self.buildAbout()
            default:
                break
            }
        }
    }
    func constrainedSidebarWidth(_ width: CGFloat) -> CGFloat {
        let maximum: CGFloat = CGFloat(max(144, min(300, (self.window?.contentView?.bounds.width ?? 0) - 310)))
        return max(144, min(maximum, round(width)))
    }
    @objc func resizeDocument(_ notification: Notification!) {
        let size: NSSize = self.window?.contentLayoutRect.size ?? .zero
        let width = self.constrainedSidebarWidth(_preferredSidebarWidth)
        _rail.frame = NSMakeRect(0, 0, width, size.height)
        _scroll.frame = NSMakeRect(width, 30, size.width - width, size.height - 30)
        _resultsScroll?.frame = NSInsetRect(_scroll.frame, 20, 16)
        _status.frame = NSMakeRect(width + 18, 3, size.width - width - 36, 30)
        _divider.frame = NSMakeRect(width - 8, 0, 16, size.height)
        let viewport: NSSize = _scroll.contentSize
        _canvas.setFrameSize(NSMakeSize(viewport.width, NSHeight(_canvas.frame)))
        self.window?.contentView?.layoutSubtreeIfNeeded()
        let selected: NSButton! = _navButtons[_selectedPage]
        _selectionGlass.frame = selected.convert(selected.bounds, to: _rail)
        let height: CGFloat = CGFloat(ceil(_sections[_selectedPage].fittingSize.height + 56))
        _canvas.setFrameSize(NSMakeSize(viewport.width, max(viewport.height, height)))
    }
    func showShortcuts() {
        self.selectedPage = SettingsPage.shortcuts.rawValue
    }
    func cancelRecording() {
        if let _keyMonitor {
            NSEvent.removeMonitor(_keyMonitor)
            self._keyMonitor = nil
        }
        if _recording != nil {
            _recording = nil
            self.refresh()
        }
    }
    @objc func windowLostFocus(_ n: Notification!) {
        if _cursorHex?.currentEditor() != nil {
            self.window?.makeFirstResponder(nil)
        }
        self.cancelRecording()
    }
    @objc func changeShortcut(_ button: NSButton!) {
        self.cancelRecording()
        _recording = button.identifier?.rawValue
        button.title = XText("请按键…", "Press keys…")
        _status.stringValue = XText("按下新组合键，Esc 取消。", "Press the new shortcut, or Esc to cancel.")
        _keyMonitor = NSEvent.addLocalMonitorForEvents(matching: NSEvent.EventTypeMask.keyDown) {
            [weak weakOwner = self] (event: NSEvent!) -> NSEvent? in
            let panel = weakOwner
            if (panel == nil) || panel?.window?.isKeyWindow != true {
                return event
            }
            panel?.recordKey(event)
            return nil
        }
    }
    func recordKey(_ e: NSEvent!) {
        if _recording == nil {
            return
        }
        if e.keyCode == 53 {
            self.cancelRecording()
            return
        }
        let flags = e.modifierFlags.intersection([.command, .option, .control, .shift]).rawValue
        let key = e.charactersIgnoringModifiers?.lowercased() ?? ""
        var all = _config.values["shortcuts"] as? Profile ?? [:]
        let proposed: Profile = ["key": key, "modifiers": flags]
        for cmd in xShortcutCommands() {
            if cmd.action != _recording && (xBinding(cmd, all) as NSDictionary).isEqual(to: proposed) {
                _status.stringValue = String(
                    format: XText("%@ 已用于「%@」。", "%@ is assigned to %@."), xKeyLabel(proposed), cmd.title)
                NSSound.beep()
                return
            }
        }
        all[_recording] = proposed
        let error = xBindingError(all)
        if let error {
            _status.stringValue = error
            NSSound.beep()
            return
        }
        _config.setValueAt(["shortcuts"], value: all)
        self.cancelRecording()
    }
    @objc func resetShortcuts(_ sender: AnyObject!) {
        self.cancelRecording()
        _config.setValueAt(["shortcuts"], value: [:])
    }
    func addShortcuts() {
        _section.spacing = 3
        let commands = xShortcutCommands()
        for group in ["general", "tabs", "panes"] {
            self.group(
                (group == "general")
                    ? XText("窗口与应用", "Window and application")
                    : ((group == "tabs") ? XText("标签页", "Tabs") : XText("分屏", "Panes")))
            _content.spacing = 12
            for cmd in commands {
                let act: String! = cmd.action
                let category =
                    act.contains("Tab")
                    ? "tabs" : ((act.contains("Pane") || act.hasPrefix("split")) ? "panes" : "general")
                if category != group {
                    continue
                }
                let button = NSButton(
                    title: xKeyLabel(xBinding(cmd, _config.values["shortcuts"])), target: self,
                    action: #selector(changeShortcut(_:)))
                button.identifier = .init(act)
                button.controlSize = NSControl.ControlSize.large
                button.font = NSFont.monospacedSystemFont(ofSize: 15, weight: NSFont.Weight.medium)
                button.widthAnchor.constraint(equalToConstant: 120).isActive = true
                button.heightAnchor.constraint(equalToConstant: 32).isActive = true
                button.setAccessibilityLabel(String(format: XText("更改%@的快捷键", "Change shortcut for %@"), cmd.title))
                _keyButtons[act] = button
                let label = NSTextField(labelWithString: cmd.title)
                label.font = xInterfaceFont(14, NSFont.Weight.regular)
                let row = NSStackView(views: [label, NSView(), button])
                _content.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: _content.widthAnchor).isActive = true
                self.indexSetting(cmd.title, view: button, keys: ["shortcuts.".appending(act)])
            }
        }
        let reset = NSButton(
            title: XText("恢复默认快捷键", "Restore Default Shortcuts"), target: self, action: #selector(resetShortcuts(_:)))
        _section.addArrangedSubview(reset)
        self.indexSetting(reset.title, view: reset, keys: [])
    }
    private var appearanceObservation: NSKeyValueObservation?
    @objc func displayOptionsChanged(_ note: Notification!) {
        self.refresh()
    }
    func group(_ name: String!) {
        _groupName = name
        let previous: NSView! = _section.arrangedSubviews.last
        if let previous {
            _section.setCustomSpacing(24, after: previous)
        }
        let label = NSTextField(labelWithString: name)
        label.font = xInterfaceFont(12, NSFont.Weight.semibold)
        label.textColor = NSColor.secondaryLabelColor
        _section.addArrangedSubview(label)
        _section.setCustomSpacing(8, after: label)
        let surface = NSBox()
        surface.boxType = .custom
        surface.titlePosition = .noTitle
        surface.borderWidth = 0
        surface.cornerRadius = 12
        _groupSurfaces.append(surface)
        surface.contentViewMargins = NSZeroSize
        _section.addArrangedSubview(surface)
        surface.widthAnchor.constraint(equalTo: _section.widthAnchor).isActive = true
        _content = NSStackView()
        _content.orientation = .vertical
        _content.alignment = NSLayoutConstraint.Attribute.leading
        _content.spacing = 8
        _content.translatesAutoresizingMaskIntoConstraints = false
        guard let inner = surface.contentView else { return }
        inner.addSubview(_content)
        NSLayoutConstraint.activate([
            _content.topAnchor.constraint(equalTo: inner.topAnchor, constant: 16),
            _content.bottomAnchor.constraint(equalTo: inner.bottomAnchor, constant: -16),
            _content.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: 20),
            _content.trailingAnchor.constraint(equalTo: inner.trailingAnchor, constant: -20),
        ])
    }
    func row(_ label: String!, view v: NSView!) {
        let l = NSTextField(labelWithString: label)
        l.font = xInterfaceFont(13, NSFont.Weight.regular)
        let labelWidth: NSLayoutConstraint! = l.widthAnchor.constraint(equalToConstant: 128)
        labelWidth.priority = NSLayoutConstraint.Priority.defaultHigh
        labelWidth.isActive = !label.isEmpty
        l.lineBreakMode = NSLineBreakMode.byTruncatingTail
        let row = NSStackView(views: !label.isEmpty ? [l, v] : [v])
        row.spacing = 8
        _content.addArrangedSubview(row)
        row.widthAnchor.constraint(lessThanOrEqualTo: _content.widthAnchor).isActive = true
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        if v is NSPopUpButton {
            (v as? NSPopUpButton)?.font = xInterfaceFont(13, NSFont.Weight.regular)
        }
        if !label.isEmpty && (v is NSControl) {
            v.setAccessibilityLabel(label)
        }
        if !label.isEmpty {
            var keys = [String]()
            for control in _controls {
                if control != v && !control.isDescendant(of: v) {
                    continue
                }
                guard let key = control.identifier?.rawValue else { continue }
                keys.append(key)
                if key.hasPrefix("theme.") || key.hasPrefix("ansi.") {
                    let part: String! = key.hasPrefix("theme.") ? String(key.dropFirst(6)) : key
                    keys.append(contentsOf: ["light.".appending(part), "dark.".appending(part)])
                }
            }
            if let id = v.identifier?.rawValue, !keys.contains(id) {
                keys.append(id)
            }
            if keys.contains("theme.preset") {
                keys.append(contentsOf: ["light.preset", "dark.preset"])
            }
            if keys.contains("font.size") {
                keys.append(XText("字体", "Font"))
            }
            self.indexSetting(label, view: v, keys: keys)
        }
    }
    func switchRow(_ label: String!, key: String!) {
        let toggle = NSSwitch()
        // Scale the native switch in its own coordinate space. Some macOS versions
        let nativeSize: NSSize = toggle.intrinsicContentSize
        let size: NSSize = NSMakeSize(round(nativeSize.width * 0.75), round(nativeSize.height * 0.75))
        // report the regular intrinsic width even for a small NSSwitch.
        let container = NSView(frame: NSMakeRect(0, 0, size.width, size.height))
        container.setBoundsSize(nativeSize)
        toggle.frame = container.bounds
        container.addSubview(toggle)
        container.widthAnchor.constraint(equalToConstant: size.width).isActive = true
        container.heightAnchor.constraint(equalToConstant: size.height).isActive = true
        toggle.setAccessibilityLabel(label)
        self.bind(toggle, key: key)
        self.row(label, view: container)
    }
    func addSample() {
        _sampleBox = SampleBox()
        _sampleBox.photo = Wallpaper()
        _sampleBox.boxType = .custom
        _sampleBox.borderWidth = 0
        _sampleBox.titlePosition = .noTitle
        _sampleBox.cornerRadius = 8
        _section.addArrangedSubview(_sampleBox)
        _sampleBox.widthAnchor.constraint(equalTo: _section.widthAnchor).isActive = true
        _sampleBox.heightAnchor.constraint(equalToConstant: 116).isActive = true
        _sample = NSTextField(labelWithString: "")
        _sample.maximumNumberOfLines = 3
        _sample.lineBreakMode = NSLineBreakMode.byTruncatingTail
        _sample.translatesAutoresizingMaskIntoConstraints = false
        _sampleBox.contentView?.addSubview(_sample)
        _samplePath = NSTextField(labelWithString: "~/project")
        _sampleBranch = NSTextField(labelWithString: "git · main")
        guard let inner = _sampleBox.contentView else { return }
        for label in [_samplePath, _sampleBranch].compactMap({ $0 }) {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = NSFont.monospacedSystemFont(ofSize: 11, weight: NSFont.Weight.medium)
            inner.addSubview(label)
            label.topAnchor.constraint(equalTo: inner.topAnchor, constant: 8).isActive = true
        }
        _samplePath.leadingAnchor.constraint(equalTo: _sample.leadingAnchor).isActive = true
        _sampleBranch.trailingAnchor.constraint(equalTo: inner.trailingAnchor, constant: -14).isActive = true
        NSLayoutConstraint.activate([
            _sample.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: 14),
            _sample.trailingAnchor.constraint(lessThanOrEqualTo: inner.trailingAnchor, constant: -8),
            _sample.centerYAnchor.constraint(equalTo: inner.centerYAnchor, constant: 12),
        ])
        _sample.setAccessibilityLabel(XText("终端样式预览", "Terminal style preview"))
    }
    func updateSample() {
        let v = _config.values
        let t = _config.colors()
        let font = v["font"] as? Profile
        let size = font?["size"] as? Double ?? 14
        let family = font?["family"] as? String ?? "System Mono"
        let selected =
            family == "System Mono"
            ? nil : NSFontManager.shared.font(withFamily: family, traits: .fixedPitchFontMask, weight: 5, size: size)
        let face = selected ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let prompt = "❯ "
        let line = String(format: "%@ls\n文档/   src/   README.md\n%@", prompt, prompt)
        let accent = xColor(t["accent"] as? String)
        _sampleBox.fillColor = xColor(t["background"] as? String).withAlphaComponent(
            ((v["opacity"] as? NSNumber)?.doubleValue ?? 0))
        let sample = NSMutableAttributedString(
            string: line,
            attributes: [
                NSAttributedString.Key.font: face,
                NSAttributedString.Key.foregroundColor: xColor(t["foreground"] as? String),
            ])
        sample.addAttribute(NSAttributedString.Key.foregroundColor, value: accent, range: NSMakeRange(0, 1))
        sample.addAttribute(
            NSAttributedString.Key.foregroundColor, value: accent,
            range: (line as NSString).range(of: "❯", options: .backwards))
        let shape = (v["cursor"] as? Profile)?["shape"] as? String
        let ink = (v["cursor"] as? Profile)?["color"] as? String
        let cursor = (shape == "block") ? "▉" : ((shape == "bar") ? "▏" : "_")
        sample.append(
            NSAttributedString(
                string: cursor,
                attributes: [
                    NSAttributedString.Key.font: face,
                    NSAttributedString.Key.foregroundColor: (ink == "accent") ? accent : xColor(ink),
                ]))
        let fg = xColor(t["foreground"] as? String)
        _samplePath.textColor = fg.withAlphaComponent(0.72)
        _sampleBranch.textColor = _samplePath.textColor
        sample.addAttribute(
            NSAttributedString.Key.foregroundColor, value: xColor((t["ansi"] as? [String])?[4]),
            range: (line as NSString).range(of: "文档/   src/"))
        _sample.attributedStringValue = sample
    }
    func bind(_ c: NSControl!, key: String!) {
        c.identifier = .init(key)
        c.target = self
        c.action = #selector(edit(_:))
        _controls.append(c)
    }
    @discardableResult func popup(_ key: String!, label: String!, names: [String], values: [Any]) -> NSPopUpButton {
        let p = NSPopUpButton(frame: NSZeroRect, pullsDown: false)
        var i: Int = 0
        while i < names.count {
            defer {
                i += 1
            }
            p.addItem(withTitle: names[Int(i)])
            p.lastItem?.representedObject = values[Int(i)]
        }
        p.widthAnchor.constraint(equalToConstant: (key == "font.size") ? 82 : 238).isActive = true
        self.bind(p, key: key)
        self.row(label, view: p)
        return p
    }
    func well(_ key: String!) -> NSColorWell {
        let well = NSColorWell(style: .minimal)
        well.widthAnchor.constraint(equalToConstant: 38).isActive = true
        well.pulldownTarget = self
        well.pulldownAction = #selector(showPalette(_:))
        self.bind(well, key: key)
        return well
    }
    @objc func showPalette(_ well: NSColorWell!) {
        _palettePopover?.close()
        _paletteWell = well
        let current = xHex(well.color)
        let rows: [[String]] = [
            ["#FF9300", "#FFFFFF", "#D4D4D8", "#A1A1AA", "#71717A", "#52525B", "#27272A", "#000000"],
            ["#FECACA", "#FED7AA", "#FEF08A", "#BBF7D0", "#A5F3FC", "#BFDBFE", "#DDD6FE", "#FBCFE8"],
            ["#F87171", "#FB923C", "#FACC15", "#4ADE80", "#22D3EE", "#60A5FA", "#A78BFA", "#F472B6"],
            ["#DC2626", "#EA580C", "#CA8A04", "#16A34A", "#0891B2", "#2563EB", "#7C3AED", "#DB2777"],
            ["#7F1D1D", "#7C2D12", "#713F12", "#14532D", "#164E63", "#1E3A8A", "#4C1D95", "#831843"],
        ]
        // Keep the exact current color selectable alongside the preset shades.
        var preset = false
        for row in rows {
            if row.contains(current) {
                preset = true
            }
        }
        let controller = NSViewController()
        controller.view = NSView(frame: NSMakeRect(0, 0, 232, 202))
        var r: Int = 0
        while r < rows.count {
            defer {
                r += 1
            }
            var col: Int = 0
            while col < rows[Int(r)].count {
                defer {
                    col += 1
                }
                let chip = PaletteChip(frame: NSMakeRect(CGFloat(12 + col * 26), CGFloat(164 - r * 27), 26, 26))
                let hex: String! = (!preset && (r == 0) && (col == 0)) ? current : rows[Int(r)][col]
                chip.swatch = xColor(hex)
                chip.chosen = hex == current
                chip.isBordered = false
                chip.title = ""
                chip.toolTip = hex
                chip.setAccessibilityLabel(hex)
                chip.setAccessibilityValue(chip.chosen)
                chip.target = self
                chip.action = #selector(chooseChip(_:))
                controller.view.addSubview(chip)
            }
        }
        let more = NSButton(title: XText("更多颜色…", "More Colors…"), target: self, action: #selector(openColorPanel(_:)))
        more.frame = NSMakeRect(12, 10, 208, 28)
        controller.view.addSubview(more)
        _palettePopover = NSPopover()
        _palettePopover.delegate = self
        _palettePopover.behavior = .transient
        _palettePopover.contentViewController = controller
        _palettePopover.show(relativeTo: well.bounds, of: well, preferredEdge: NSRectEdge.minY)
    }
    func popoverDidClose(_ note: Notification) {
        if note.object as? NSPopover === _palettePopover {
            _palettePopover = nil
            _paletteWell = nil
        }
    }
    @objc func chooseChip(_ chip: PaletteChip!) {
        let well = _paletteWell
        well?.color = chip.swatch
        well?.sendAction(well?.action, to: well?.target)
        _palettePopover?.close()
    }
    @objc func openColorPanel(_ sender: AnyObject!) {
        let well = _paletteWell
        _palettePopover?.close()
        well?.activate(true)
        NSColorPanel.shared.orderFront(nil)
    }
    func installedMonospaceFamilies() -> Set<String> {
        let attributes: [CFString: Any] = [
            kCTFontTraitsAttribute: [kCTFontSymbolicTrait: CTFontSymbolicTraits.traitMonoSpace.rawValue]
        ]
        let query = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        let required = NSSet(object: kCTFontTraitsAttribute) as CFSet
        guard let matches = CTFontDescriptorCreateMatchingFontDescriptors(query, required) as? [CTFontDescriptor] else {
            return []
        }
        return Set(matches.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontFamilyNameAttribute) as? String })
    }
    @objc func fontsChanged(_ notification: Notification!) {
        _fontsLoaded = false
        self.selectFont()
    }
    @objc func reloadFonts(_ notification: Notification!) {
        if _fontsLoaded {
            return
        }
        _fontsLoaded = true
        let installed = self.installedMonospaceFamilies()
        _fonts.removeAllItems()
        _fonts.addItem(withTitle: XText("系统等宽字体", "System Monospace"))
        _fonts.lastItem?.representedObject = "System Mono"
        if installed.contains(recommendedFamily) {
            _fonts.addItem(withTitle: recommendedFamily.appending(XText("（推荐）", " (Recommended)")))
            _fonts.lastItem?.representedObject = recommendedFamily
        } else {
            _fonts.addItem(
                withTitle: XText(
                    "MesloLGS Nerd Font Mono（推荐）· 官方下载…", "MesloLGS Nerd Font Mono (Recommended) · Download…"))
            _fonts.lastItem?.toolTip = mesloDownload
            _fonts.lastItem?.target = self
            _fonts.lastItem?.action = #selector(downloadMeslo(_:))
        }
        for family in installed.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
            if family == recommendedFamily {
                continue
            }
            _fonts.addItem(withTitle: family)
            _fonts.lastItem?.representedObject = family
        }
        self.selectFont()
    }
    func selectFont() {
        if !_fontsLoaded {
            let family = (_config.values["font"] as? Profile)?["family"] as? String ?? "System Mono"
            if _fonts.selectedItem?.representedObject as? String != family {
                _fonts.removeAllItems()
                var title: String! = (family == "System Mono") ? XText("系统等宽字体", "System Monospace") : family
                if family == recommendedFamily {
                    title = title.appending(XText("（推荐）", " (Recommended)"))
                }
                _fonts.addItem(withTitle: title)
                _fonts.lastItem?.representedObject = family
            }
            return
        }
        let i: Int = _fonts.indexOfItem(withRepresentedObject: (_config.values["font"] as? Profile)?["family"])
        _fonts.selectItem(at: (i < 0) ? 0 : i)
    }
    @objc func downloadMeslo(_ sender: AnyObject!) {
        self.selectFont()
        if let url = URL(string: mesloDownload) { NSWorkspace.shared.open(url) }
    }
    @objc func selectAppIcon(_ button: IconChoiceButton!) {
        guard let style = button.identifier?.rawValue, _config.values["appIcon"] as? String != style else { return }
        _config.setValueAt(["appIcon"], value: style)
        guard _config.values["appIcon"] as? String == style else { return }
        for choice in _iconChoices ?? [] {
            choice.preview.layer?.removeAnimation(forKey: "xst.icon")
        }
        if !xMotionEnabled() {
            return
        }
        let layer: CALayer! = button.preview.layer
        let dx: CGFloat = (0.5 - layer.anchorPoint.x) * NSWidth(layer.bounds)
        let dy: CGFloat = (0.5 - layer.anchorPoint.y) * NSHeight(layer.bounds)
        let pulse = CAKeyframeAnimation(keyPath: "transform")
        var frames = [NSValue]()
        for factor in [0.94, 1.025, 1] {
            let scale: CGFloat = CGFloat(factor)
            let t: CATransform3D = CATransform3DMakeTranslation(dx * (1 - scale), dy * (1 - scale), 0)
            frames.append(NSValue(caTransform3D: CATransform3DScale(t, scale, scale, 1)))
        }
        pulse.values = frames
        pulse.keyTimes = [0, 0.65, 1]
        pulse.duration = 0.18
        let ease = CAMediaTimingFunction(controlPoints: 0.2, 0, 0.3, 1)
        pulse.timingFunctions = [ease, ease]
        layer.add(pulse, forKey: "xst.icon")
    }
    func buildAppIconChoices() {
        self.group(XText("应用图标", "App icon"))
        let choices = NSStackView()
        choices.spacing = 8
        choices.distribution = .fillEqually
        choices.setAccessibilityRole(NSAccessibility.Role.radioGroup)
        choices.setAccessibilityLabel(XText("应用图标", "App icon"))
        for style in ["cursor-cat", "classic"] {
            let name: String! = (style == "cursor-cat") ? XText("幻彩光标猫", "Prism Cursor Cat") : XText("经典", "Classic")
            let button = IconChoiceButton(title: name, target: self, action: #selector(selectAppIcon(_:)))
            button.setButtonType(.radio)
            button.identifier = .init(style)
            button.wantsLayer = true
            button.layer?.cornerRadius = 10
            button.isBordered = false
            button.focusRingType = .none
            button.image = settingsMark(style)
            let preview = NSImageView(image: button.image ?? NSImage())
            preview.contentTintColor = button.image?.isTemplate == true ? NSColor.labelColor : nil
            preview.imageScaling = .scaleProportionallyUpOrDown
            preview.wantsLayer = true
            preview.translatesAutoresizingMaskIntoConstraints = false
            preview.setAccessibilityElement(false)
            button.addSubview(preview)
            button.preview = preview
            NSLayoutConstraint.activate([
                preview.widthAnchor.constraint(equalToConstant: 40),
                preview.heightAnchor.constraint(equalToConstant: 40),
                preview.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                preview.topAnchor.constraint(equalTo: button.topAnchor, constant: 9),
            ])
            button.setAccessibilityElement(true)
            button.setAccessibilityRole(NSAccessibility.Role.radioButton)
            button.setAccessibilityLabel(name)
            button.heightAnchor.constraint(equalToConstant: 78).isActive = true
            choices.addArrangedSubview(button)
            self.indexSetting(name, view: button, keys: ["appIcon", style])
        }
        _iconChoices = choices.arrangedSubviews.compactMap { $0 as? IconChoiceButton }
        _content.addArrangedSubview(choices)
        choices.widthAnchor.constraint(equalTo: _content.widthAnchor).isActive = true
    }
    func buildAppearance() {
        self.addSample()
        self.buildAppIconChoices()
        self.group(XText("文字", "Typography"))
        _fonts = NSPopUpButton(frame: NSZeroRect, pullsDown: false)
        self.bind(_fonts, key: "font.family")
        self.row(XText("等宽字体", "Font family"), view: _fonts)
        let fontWidth: NSLayoutConstraint! = _fonts.widthAnchor.constraint(equalToConstant: 275)
        fontWidth.priority = NSLayoutConstraint.Priority.defaultHigh - 1
        fontWidth.isActive = true
        self.selectFont()
        NotificationCenter.default.addObserver(
            self, selector: #selector(reloadFonts(_:)), name: NSPopUpButton.willPopUpNotification, object: _fonts)
        NotificationCenter.default.addObserver(
            self, selector: #selector(fontsChanged(_:)), name: NSFont.fontSetChangedNotification, object: nil)
        var sizes = [String]()
        var i: CInt = 9
        while i <= 36 {
            defer {
                i += 1
            }
            sizes.append(String(i))
        }
        self.popup("font.size", label: XText("字号（pt）", "Font size (pt)"), names: sizes, values: sizes)
        self.group(XText("窗口", "Window"))
        self.switchRow(XText("关闭时粒子消散", "Dissolve on close"), key: "closeParticles")
        let slider = NSSlider(value: _config.values["opacity"] as? Double ?? 1, minValue: 0, maxValue: 1, target: nil, action: nil)
        slider.isContinuous = true
        slider.widthAnchor.constraint(equalToConstant: 200).isActive = true
        self.bind(slider, key: "opacity")
        _opacityLabel = NSTextField(labelWithString: "")
        self.row(XText("背景不透明度", "Background opacity"), view: NSStackView(views: [slider, _opacityLabel]))
        self.popup(
            "appearance", label: XText("主题", "Theme"),
            names: [XText("跟随系统", "System Default"), XText("浅色", "Light"), XText("深色", "Dark")],
            values: ["system", "light", "dark"])
        let choose = NSButton(title: XText("选择图片…", "Choose Image…"), target: self, action: #selector(choosePhoto(_:)))
        _removePhoto = NSButton(title: XText("移除", "Remove"), target: self, action: #selector(removePhoto(_:)))
        _photoName = NSTextField(labelWithString: "")
        _photoName.lineBreakMode = NSLineBreakMode.byTruncatingMiddle
        _photoName.textColor = NSColor.secondaryLabelColor
        _photoName.widthAnchor.constraint(lessThanOrEqualToConstant: 115).isActive = true
        let photoActions = NSStackView(views: [choose, _removePhoto, _photoName])
        photoActions.identifier = .init("backgroundImagePath")
        self.row(XText("背景图片", "Background image"), view: photoActions)
        let strength = NSSlider(value: 0.22, minValue: 0, maxValue: 1, target: nil, action: nil)
        strength.widthAnchor.constraint(equalToConstant: 200).isActive = true
        self.bind(strength, key: "backgroundImageOpacity")
        _photoPercent = NSTextField(labelWithString: "")
        self.row(XText("图片强度", "Image opacity"), view: NSStackView(views: [strength, _photoPercent]))
        self.group(XText("输入光标", "Text cursor"))
        self.popup(
            "cursor.shape", label: XText("光标", "Cursor"),
            names: [XText("方块", "Block"), XText("竖线", "Bar"), XText("下划线", "Underline")],
            values: ["block", "bar", "underline"])
        _cursorHex = XSTCapsuleField.field(withText: "")
        (self.window as? SettingsWindow)?.hexField = _cursorHex
        _cursorHex.alignment = NSTextAlignment.center
        _cursorHex.font = NSFont.monospacedSystemFont(ofSize: 13, weight: NSFont.Weight.regular)
        _cursorHex.placeholderString = "#RRGGBB"
        _cursorHex.target = self
        _cursorHex.action = #selector(saveCursorHex(_:))
        _cursorHex.setAccessibilityLabel(XText("自定义光标色值", "Custom cursor hex color"))
        _cursorHex.widthAnchor.constraint(equalToConstant: 120).isActive = true
        _cursorHex.heightAnchor.constraint(equalToConstant: 28).isActive = true
        self.row(XText("光标颜色", "Cursor color"), view: NSStackView(views: [self.well("cursor.color"), _cursorHex]))
        self.switchRow(XText("跟随强调色", "Use accent color"), key: "cursor.follow")
        self.switchRow(XText("光标闪烁", "Blink cursor"), key: "cursor.blink")
    }
    func buildColors() {
        self.group(XText("主题预设", "Theme preset"))
        _preset = NSPopUpButton(frame: NSZeroRect, pullsDown: false)
        _preset.target = self
        _preset.identifier = .init("theme.preset")
        _preset.action = #selector(selectPreset(_:))
        self.row(XText("配色方案", "Color scheme"), view: _preset)
        self.group(XText("界面颜色", "Interface colors"))
        for pair in [
            [XText("背景", "Background"), "background"], [XText("正文", "Foreground"), "foreground"],
            [XText("强调色", "Accent"), "accent"],
        ] {
            let hex = NSTextField(labelWithString: "")
            hex.font = NSFont.monospacedSystemFont(ofSize: 12, weight: NSFont.Weight.regular)
            hex.textColor = NSColor.secondaryLabelColor
            _hexValues[pair[1]] = hex
            let swatch = self.well("theme.".appending(pair[1]))
            swatch.setAccessibilityLabel(pair[0])
            self.row(pair[0], view: NSStackView(views: [hex, swatch]))
        }
        self.group(XText("ANSI 调色板", "ANSI palette"))
        var base: CInt = 0
        while base < 16 {
            defer {
                base += 8
            }
            let wells = NSMutableArray()
            var i = base
            while i < base + 8 {
                defer {
                    i += 1
                }
                let well = self.well(String(format: "ansi.%d", i))
                well.toolTip = String(format: "ANSI %d", i)
                well.setAccessibilityLabel(well.toolTip)
                wells.add(well)
            }
            let strip = NSStackView(views: wells.compactMap { $0 as? NSView })
            strip.spacing = 3
            self.row((base != 0) ? "ANSI 8–15" : "ANSI 0–7", view: strip)
        }
    }
    func buildAbout() {
        self.group("xst")
        let about = _content
        _aboutLogo = NSImageView(image: xAppIcon(_config.values["appIcon"] as? String, 72) ?? NSImage())
        _aboutLogo.setAccessibilityLabel(XText("xst 应用图标", "xst app icon"))
        let details = NSStackView()
        details.orientation = .vertical
        details.alignment = NSLayoutConstraint.Attribute.leading
        details.spacing = _content.spacing
        let row = NSStackView(views: [_aboutLogo, details])
        row.spacing = 16
        _content.addArrangedSubview(row)
        _content = details
        let version: String! = xAppVersion()
        _checkUpdates = NSButton(
            title: XText("检查更新", "Check for Updates"), target: NSApp.delegate, action: NSSelectorFromString("updates:"))
        self.row(
            XText("版本", "Version"), view: NSStackView(views: [NSTextField(labelWithString: version), _checkUpdates]))
        let github = NSButton(title: "GitHub", target: self, action: #selector(openRepository(_:)))
        self.row(XText("项目仓库", "Repository"), view: github)
        github.setAccessibilityLabel(XText("在 GitHub 上打开 xst 仓库", "Open xst on GitHub"))
        _updateStatus = NSTextField(wrappingLabelWithString: "")
        _updateStatus.isSelectable = true
        _updateStatus.isHidden = true
        about?.addArrangedSubview(_updateStatus)
        if let about { _updateStatus.widthAnchor.constraint(equalTo: about.widthAnchor).isActive = true }
        _viewUpdate = NSButton(
            title: XText("查看更新…", "View Update…"), target: NSApp.delegate, action: NSSelectorFromString("viewUpdate:"))
        _viewUpdate.isHidden = true
        about?.addArrangedSubview(_viewUpdate)
    }
    func showUpdateStatus(_ message: String!, checking: Bool, canView: Bool) {
        self.loadPage(SettingsPage.about.rawValue)
        _checkUpdates.isEnabled = !checking
        _updateStatus.stringValue = message ?? ""
        _updateStatus.isHidden = message.isEmpty
        _viewUpdate.isHidden = !canView || checking
        if self.selectedPage == SettingsPage.about.rawValue {
            self.resizeDocument(nil)
        }
    }
    @objc func openRepository(_ sender: AnyObject!) {
        xOpenProjectRepository()
    }
    func buildRemoteHosts() {
        self.group(XText("SSH 主机连接", "SSH Connections"))
        _remoteHosts = RemoteHostsView(config: _config)
        _remoteHosts.connect = { [weak weakOwner = self] (identifier: String!) -> Void in
            let connect = weakOwner?.connectRemoteHost
            connect?(identifier)
        }
        _content.addArrangedSubview(_remoteHosts)
        _remoteHosts.widthAnchor.constraint(equalTo: _content.widthAnchor).isActive = true
        self.indexSetting(
            _remoteHosts.addButton.title, view: _remoteHosts.addButton,
            keys: ["remoteHosts", "ssh-hosts.json", "SSH", "SFTP", XText("已保存的主机", "Saved hosts")])
    }
    func refreshRemoteHosts() {
        if _remoteHosts?.refresh() != true {
            return
        }
        _searchIndex.removeAll { $0.page == SettingsPage.remoteHosts.rawValue && $0.view != _remoteHosts.addButton }
        let location: String! = _navButtons[SettingsPage.remoteHosts.rawValue].title
        for button in _remoteHosts.hostButtons {
            let item = SettingsSearchItem()
            item.page = SettingsPage.remoteHosts.rawValue
            item.title = button.title
            item.view = button
            item.location = location
            item.searchable = String(format: "%@ %@ %@ SSH", button.title, button.toolTip ?? "", location)
            _searchIndex.append(item)
        }
        if self.selectedPage == SettingsPage.remoteHosts.rawValue {
            self.resizeDocument(nil)
        }
        if !_settingsSearch.stringValue.isEmpty && _loadedPages.count == _pages.count {
            self.updateSearch(nil)
        }
    }
    func buildTerminal() {
        self.group(XText("通用", "General"))
        self.popup(
            "language", label: XText("界面语言", "Language"), names: ["简体中文", "English"], values: ["zh-Hans", "en"])
        self.switchRow(XText("显示菜单栏图标", "Show menu bar icon"), key: "menuBarExtra")
        self.switchRow(
            XText("关闭时提醒正在运行的程序", "Warn before closing running programs"), key: "confirmRunningPrograms")
        let completion = self.popup(
            "commandCompletionAlert", label: XText("命令完成提醒", "Command alerts"),
            names: [XText("关闭", "Off"), XText("仅视觉提醒", "Visual only"), XText("视觉提醒和系统声音", "Visual and system sound")],
            values: ["off", "visual", "sound"])
        completion.toolTip = XText(
            "切到其他标签、窗口或应用后，运行至少 10 秒的命令结束时提醒。",
            "Get an alert if a command runs for at least 10 seconds and finishes while you\'re in another tab, window, or app."
        )
        completion.setAccessibilityHelp(completion.toolTip)
        let shells = xShells()
        self.popup(
            "shell", label: XText("登录 shell", "Login shell"), names: [XText("跟随系统", "System Default")] + shells,
            values: [""] + shells)
        let hint = NSTextField(labelWithString: XText("更换 shell 后，新建窗口时生效。", "Shell changes apply to new windows."))
        hint.textColor = NSColor.secondaryLabelColor
        hint.font = xInterfaceFont(12, NSFont.Weight.regular)
        self.row("", view: hint)
        self.group(XText("配置文件", "Configuration file"))
        let path = NSTextField(wrappingLabelWithString: _config.fileURL.path)
        path.isSelectable = true
        path.toolTip = _config.fileURL.path
        path.font = NSFont.monospacedSystemFont(ofSize: 12, weight: NSFont.Weight.regular)
        _content.addArrangedSubview(path)
        path.widthAnchor.constraint(equalTo: _content.widthAnchor).isActive = true
        let open = NSButton(
            title: XText("打开配置文件…", "Open Config File…"), target: _config, action: #selector(Config.openFile))
        let folder = NSButton(
            title: XText("打开所在目录", "Show in Finder"), target: _config, action: #selector(Config.openDirectory))
        open.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
        folder.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        open.imagePosition = .imageLeading
        folder.imagePosition = .imageLeading
        let actions = NSStackView(views: [open, folder])
        actions.spacing = 10
        _content.setCustomSpacing(12, after: path)
        _content.addArrangedSubview(actions)
        self.indexSetting(open.title, view: open, keys: ["config.json"])
        self.indexSetting(folder.title, view: folder, keys: [])
    }
    func path(_ key: String) -> [String] {
        let parts = key.components(separatedBy: ".")
        if parts.first == "theme" { return [_config.themeName, parts[1]] }
        if parts.first == "ansi" { return [_config.themeName, "ansi"] }
        return key == "cursor.follow" ? ["cursor", "color"] : parts
    }
    @objc func edit(_ sender: NSControl) {
        guard let key = sender.identifier?.rawValue else { return }
        var value: Any?
        if let popup = sender as? NSPopUpButton {
            value = popup.selectedItem?.representedObject
            if popup === _fonts && value == nil {
                downloadMeslo(sender)
                return
            }
            if key == "font.size", let size = value as? String { value = Int(size) }
        } else if let well = sender as? NSColorWell {
            let hex = xHex(well.color)
            value = hex
            if key.hasPrefix("ansi."), let index = Int(key.dropFirst(5)),
                var colors = _config.colors()["ansi"] as? [String], colors.indices.contains(index)
            {
                colors[index] = hex
                value = colors
            }
        } else if let toggle = sender as? NSSwitch {
            if key == "cursor.follow" {
                value = toggle.state == .on ? "accent" : _config.colors()["accent"]
            } else {
                value = toggle.state == .on
            }
        } else {
            value = round(sender.doubleValue * 100) / 100
        }
        if let value { _config.setValueAt(path(key), value: value) }
    }
    @objc func choosePhoto(_ sender: AnyObject!) {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image]
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        guard let window else { return }
        picker.beginSheetModal(for: window) { (r: NSApplication.ModalResponse) -> Void in
            if r == .OK {
                self._config.setValueAt(["backgroundImagePath"], value: picker.url?.path)
            }
        }
    }
    @objc func removePhoto(_ sender: AnyObject!) {
        _config.setValueAt(["backgroundImagePath"], value: "")
    }
    @objc func saveCursorHex(_ field: NSTextField!) {
        var hex: String! = field.stringValue.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).uppercased()
        if hex.hasPrefix("#") {
            hex = String(hex.dropFirst())
        }
        if hex.count != 6 || !hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) {
            _status.stringValue = XText("请输入六位色值，例如 #95D9C2。", "Enter a six-digit hex color, such as #95D9C2.")
            NSSound.beep()
            return
        }
        field.stringValue = "#".appending(hex)
        _config.setValueAt(["cursor", "color"], value: field.stringValue)
    }
    @objc func selectPreset(_ sender: NSPopUpButton!) {
        _config.setValueAt([_config.themeName, "preset"], value: sender.selectedItem?.representedObject)
    }
    func refresh() {
        guard _settingsSearch != nil else { return }
        proxyForm?.refresh()
        self.refreshRemoteHosts()
        let style = _config.values["appIcon"] as? String ?? "cursor-cat"
        if _shownAppIcon != style {
            _shownAppIcon = style
            _sidebarLogo.image = settingsMark(style)
            _sidebarLogo.contentTintColor = _sidebarLogo.image?.isTemplate == true ? NSColor.labelColor : nil
            if _aboutLogo != nil {
                _aboutLogo.image = xAppIcon(style, 72)
            }
        }
        for choice in _iconChoices ?? [] {
            choice.accent = xColor(_config.colors()["accent"] as? String)
            choice.needsDisplay = true
            choice.state = choice.identifier?.rawValue == style ? NSControl.StateValue.on : NSControl.StateValue.off
            choice.setAccessibilityValue(choice.state)
        }
        let colors = _config.colors()
        let theme = WindowTheme(colors)
        surface.apply(theme)
        let accent = theme.accent
        _selectionGlass.applyInk(theme.foreground, accent: accent, dark: theme.dark)
        for group in _groupSurfaces { group.fillColor = theme.panel }
        let mode: String = _config.themeName
        if let preset = _preset {
            if _presetMode != mode {
                _presetMode = mode
                preset.removeAllItems()
                preset.addItem(withTitle: XText("自定义", "Custom"))
                preset.lastItem?.representedObject = ""
                for name in xThemePresets(mode).keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }
                ) {
                    preset.addItem(withTitle: name)
                    preset.lastItem?.representedObject = name
                }
            }
            preset.selectItem(
                at: preset.indexOfItem(withRepresentedObject: (_config.values[mode] as? Profile)?["preset"] ?? ""))
        }
        let photo = _config.values["backgroundImagePath"] as? String ?? ""
        for c in _controls {
            guard let key = c.identifier?.rawValue else { continue }
            let part = (key as NSString).pathExtension
            var value: Any? = _config.values
            for k in path(key) { value = (value as? Profile)?[k] }
            if key.hasPrefix("theme.") { value = colors[part] }
            if key.hasPrefix("ansi."), let index = Int(part), let ansi = colors["ansi"] as? [String],
                ansi.indices.contains(index)
            {
                value = ansi[index]
            }
            if key == "backgroundImageOpacity" {
                value = value ?? 0.22
                c.isEnabled = !photo.isEmpty
            }
            if let popup = c as? NSPopUpButton {
                if key == "font.size" { value = (value as? NSNumber)?.stringValue }
                if popup === _fonts {
                    selectFont()
                } else {
                    popup.selectItem(at: popup.indexOfItem(withRepresentedObject: value))
                }
            } else if let well = c as? NSColorWell {
                well.color = value as? String == "accent" ? accent : xColor(value as? String)
            } else if let toggle = c as? NSSwitch {
                let on = key == "cursor.follow" ? value as? String == "accent" : value as? Bool == true
                toggle.state = on ? .on : .off
            } else if let slider = c as? NSSlider {
                slider.trackFillColor = accent
                slider.doubleValue = (value as? NSNumber)?.doubleValue ?? 0
            }
        }
        let cursor = (_config.values["cursor"] as? Profile)?["color"] as? String ?? "accent"
        if let field = _cursorHex, field.currentEditor() == nil {
            field.stringValue = cursor == "accent" ? colors["accent"] as? String ?? "" : cursor
        }
        _opacityLabel?.stringValue = String(format: "%.0f%%", (_config.values["opacity"] as? Double ?? 1) * 100)
        for (key, field) in _hexValues { field.stringValue = colors[key] as? String ?? "" }
        if let box = _sampleBox {
            _photoName.stringValue = (photo as NSString).lastPathComponent
            _photoName.toolTip = photo
            _removePhoto.isEnabled = !photo.isEmpty
            box.strength = _config.values["backgroundImageOpacity"] as? Double ?? 0.22
            _photoPercent.stringValue = String(format: "%.0f%%", 100 * box.strength)
            box.photo.loadPath(photo, pixelLimit: 640) { [weak self, weak box] in
                box?.needsDisplay = true
                if box?.photo.unavailable == true { self?._photoName.stringValue = XText("图片不可用", "Image unavailable") }
            }
            if box.photo.unavailable { _photoName.stringValue = XText("图片不可用", "Image unavailable") }
            box.needsDisplay = true
            updateSample()
        }
        if !_keyButtons.isEmpty {
            for cmd in xShortcutCommands() where cmd.action != _recording {
                guard let button = _keyButtons[cmd.action] else { continue }
                let keys = xKeyLabel(xBinding(cmd, _config.values["shortcuts"]))
                button.attributedTitle = NSAttributedString(
                    string: keys,
                    attributes: [
                        .font: button.font ?? xInterfaceFont(13, .regular), .kern: 2,
                        .foregroundColor: NSColor.labelColor,
                    ])
            }
        }
        if _recording == nil { _status.stringValue = _config.diagnostic ?? "" }
    }
}
extension Settings: NSPopoverDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {}

// A proxy is one draft. Changing a field or testing it never writes the configuration.
final class TerminalProxyForm: NSStackView, NSTextFieldDelegate {
    let mode = NSPopUpButton(frame: .zero, pullsDown: false)
    let scheme = NSPopUpButton(frame: .zero, pullsDown: false)
    let address = XSTCapsuleField.field(withText: "")
    let user = XSTCapsuleField.field(withText: "")
    let saveButton = NSButton(title: XText("保存代理", "Save proxy"), target: nil, action: nil)
    let testButton = NSButton(title: XText("测试连接", "Test connection"), target: nil, action: nil)
    let message = NSTextField(wrappingLabelWithString: "")
    var resized: (() -> Void)?
    private let config: Config
    private let passwordWell: NSBox
    let password: NSSecureTextField
    private let hint = NSTextField(wrappingLabelWithString: "")
    private var customRows: [NSView] = []
    private var loaded: TerminalProxy?
    private var probe: Process?

    required init?(coder: NSCoder) { nil }
    init(config: Config) {
        self.config = config
        let (well, secret) = secureField(
            NSMakeRect(0, 0, 208, settingsFieldHeight), XText("代理密码", "Proxy password"))
        passwordWell = well
        password = secret
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        func row(_ label: String, _ control: NSView) -> NSStackView {
            let title = NSTextField(labelWithString: label)
            title.font = xInterfaceFont(13, .regular)
            title.widthAnchor.constraint(equalToConstant: 128).isActive = true
            let line = NSStackView(views: [title, control])
            line.spacing = 8
            line.alignment = .centerY
            control.setContentHuggingPriority(.defaultLow, for: .horizontal)
            control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            control.heightAnchor.constraint(equalToConstant: settingsFieldHeight).isActive = true
            control.setAccessibilityLabel(label)
            addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
            return line
        }
        mode.addItems(withTitles: [XText("系统代理", "System proxy"), XText("直连", "Direct"), XText("自定义", "Custom")])
        scheme.addItems(withTitles: sshProxySchemes.map { $0.uppercased() })
        for menu in [mode, scheme] {
            menu.controlSize = .large
            menu.font = xInterfaceFont(13, .regular)
            menu.target = self
            menu.action = #selector(changeMode(_:))
        }
        address.placeholderString = "127.0.0.1:7890"
        user.placeholderString = XText("可选", "Optional")
        address.delegate = self
        user.delegate = self
        password.delegate = self
        password.autoresizingMask = [.width]
        _ = row(XText("代理模式", "Proxy mode"), mode)
        customRows = [
            row(XText("代理协议", "Proxy protocol"), scheme), row(XText("地址和端口", "Host and port"), address),
            row(XText("账号", "Username"), user), row(XText("密码", "Password"), passwordWell),
        ]
        for label in [hint, message] {
            label.font = xInterfaceFont(12, .regular)
            label.textColor = .secondaryLabelColor
            addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        let actions = NSStackView(views: [testButton, saveButton])
        actions.spacing = 8
        addArrangedSubview(actions)
        saveButton.target = self
        saveButton.action = #selector(saveProxy)
        testButton.target = self
        testButton.action = #selector(testConnection)
        refresh()
    }

    func refresh() {
        let current = config.terminalProxy
        guard current != loaded else { return }
        loaded = current
        mode.selectItem(at: current.endpoint.isEmpty ? 0 : current.endpoint == "off" ? 1 : 2)
        let parts = current.endpoint.components(separatedBy: "://")
        scheme.selectItem(at: sshProxySchemes.firstIndex(of: parts[0]) ?? 0)
        address.stringValue = parts.count == 2 ? parts[1] : ""
        user.stringValue = current.user
        changeMode(nil)
    }
    private var custom: Bool { mode.indexOfSelectedItem == 2 }
    private var endpoint: String {
        let value = address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let selected = scheme.titleOfSelectedItem else { return "" }
        return selected.lowercased() + "://" + value
    }
    private var username: String { user.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canReuse: Bool {
        guard let loaded else { return false }
        return !loaded.reference.isEmpty && loaded.endpoint == endpoint && loaded.user == username
    }
    @objc private func changeMode(_ sender: NSPopUpButton?) {
        for line in customRows { line.isHidden = !custom }
        testButton.isHidden = !custom
        let text: String
        if mode.indexOfSelectedItem == 0 {
            text = XText("新终端优先使用系统静态代理，未配置时沿用启动环境。不执行 PAC 或自动发现。",
                         "New terminals use static system proxies or inherit the environment. PAC and auto-discovery are not supported.")
        } else if custom {
            text = XText("仅对新开的本地终端生效，命令需支持代理环境变量。测试通过代理连接 github.com:443。密码保存在钥匙串，并会传入子进程环境变量。",
                         "Applies to new local terminals for commands that support proxy variables. Tests github.com:443 via the proxy. Passwords are stored in Keychain and included in the child environment.")
        } else {
            text = XText("新终端会清除代理环境变量。命令自身的代理设置仍然有效。",
                         "New terminals clear proxy environment variables. Commands can still use their own proxy settings.")
        }
        hint.stringValue = text
        password.stringValue = ""
        edited()
        if sender === mode && custom { window?.makeFirstResponder(address) }
    }
    func controlTextDidChange(_ note: Notification) {
        if note.object as? NSTextField !== password { password.stringValue = "" }
        edited()
    }
    func controlTextDidBeginEditing(_ note: Notification) {
        if note.object as? NSTextField === password { passwordWell.fillColor = .selectedContentBackgroundColor.withAlphaComponent(0.24) }
    }
    func controlTextDidEndEditing(_ note: Notification) {
        if note.object as? NSTextField === password { passwordWell.fillColor = .labelColor.withAlphaComponent(0.09) }
    }
    private func edited() {
        cancelProbe()
        password.placeholderString = canReuse ? XText("留空保留密码", "Keep if blank") : XText("可选", "Optional")
        status("")
    }
    private func status(_ text: String, error: Bool = false) {
        message.stringValue = text
        message.textColor = error ? .systemRed : .secondaryLabelColor
        message.isHidden = text.isEmpty
        resized?()
    }
    private func draft() -> TerminalProxy? {
        guard custom else { return TerminalProxy(endpoint: mode.indexOfSelectedItem == 1 ? "off" : "") }
        guard TerminalProxy.validEndpoint(endpoint) else {
            status(XText("请输入地址和端口，例如 127.0.0.1:7890 或 [::1]:7890。",
                         "Enter a host and port, e.g. 127.0.0.1:7890 or [::1]:7890."), error: true)
            window?.makeFirstResponder(address)
            return nil
        }
        let secret = password.stringValue
        let proxy = TerminalProxy(endpoint: endpoint, user: username, reference: canReuse ? loaded?.reference ?? "" : "")
        guard username.utf8.count <= 255, username.rangeOfCharacter(from: .controlCharacters) == nil,
            endpoint.hasPrefix("socks5://") || !username.contains(":") else {
            status(XText("账号最长 255 字节，HTTP 代理账号不能包含冒号。", "Use up to 255 bytes. HTTP usernames cannot contain a colon."), error: true)
            return nil
        }
        if !secret.isEmpty && !proxy.validPassword(secret) {
            status(XText("密码不能换行。SOCKS5 最长 255 字节，HTTP 和 HTTPS 最长 1022 字节。",
                         "Passwords must be single-line. Use up to 255 bytes for SOCKS5 or 1022 bytes for HTTP and HTTPS."), error: true)
            return nil
        }
        if !canReuse && username.isEmpty != secret.isEmpty {
            status(XText("请同时填写代理账号和密码。", "Provide both the proxy username and password."), error: true)
            return nil
        }
        return proxy
    }
    @objc private func saveProxy() {
        guard let proxy = draft() else { return }
        cancelProbe()
        if let error = config.saveTerminalProxy(proxy, newPassword: custom ? password.stringValue : "") {
            status(error, error: true)
            return
        }
        refresh()
        status(XText("已保存，对新开的本地终端生效。", "Saved. Applies to new local terminals."))
    }

    private func cancelProbe() {
        if let probe, probe.isRunning { probe.terminate() }
        probe = nil
        testButton.isEnabled = true
    }
    @objc private func testConnection() {
        guard custom, probe == nil, let proxy = draft() else { return }
        guard let secret = password.stringValue.isEmpty ? proxy.password() : password.stringValue else {
            status(proxyPasswordError(), error: true)
            return
        }
        let task = Process()
        task.executableURL = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("xst-proxy")
        task.arguments = ["--test"]
        let input = Pipe()
        task.standardInput = input
        task.standardOutput = Pipe()
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { [weak self] finished in
            let data = (finished.standardOutput as? Pipe)?.fileHandleForReading.readDataToEndOfFile() ?? Data()
            let elapsed = Int(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            let id = finished.processIdentifier
            let succeeded = finished.terminationStatus == 0
            DispatchQueue.main.async { [weak self] in
                guard let self, self.probe?.processIdentifier == id else { return }
                self.probe = nil
                self.testButton.isEnabled = true
                if succeeded, let elapsed, elapsed >= 0 {
                    self.status(XText("连接成功，", "Connected in ") + "\(elapsed) ms")
                } else {
                    self.status(XText("连接失败，请检查代理设置。", "Connection failed. Check your proxy settings."), error: true)
                }
            }
        }
        do {
            // The validated fields fit in the anonymous pipe. No secrets in argv or the process environment.
            try input.fileHandleForWriting.write(contentsOf: Data((proxy.endpoint + "\0" + proxy.user + "\0" + secret).utf8))
            try input.fileHandleForWriting.close()
            probe = task
            testButton.isEnabled = false
            status(XText("正在测试连接…", "Testing connection…"))
            try task.run()
        } catch {
            cancelProbe()
            status(XText("无法启动代理测试。", "Could not start the proxy test."), error: true)
        }
    }
    isolated deinit { cancelProbe() }
}
