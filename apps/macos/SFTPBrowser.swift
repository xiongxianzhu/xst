import AppKit
import Synchronization
import XstPlatform

enum SFTPKind: UInt8 { case other, file, directory, link }
struct RemoteItem: Sendable {
    let name: String
    let kind: SFTPKind
    let size: UInt64
}
private func validItemName(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
}
private func takeError(_ error: UnsafeMutablePointer<CChar>?) -> String? {
    guard let error else { return nil }
    defer { xst_sftp_free_string(error) }
    return String(validatingCString: error) ?? "SFTP error"
}
private typealias SFTPAction = @Sendable (OpaquePointer) -> UnsafeMutablePointer<CChar>?

// Rust explicitly permits cancellation from another thread. The token outlives the last operation.
private final class TransferToken: @unchecked Sendable {
    let pointer = xst_sftp_cancel_new()
    func cancel() { xst_sftp_cancel(pointer) }
    deinit { xst_sftp_cancel_free(pointer) }
}

private final class TransferProgress {
    var last = 0.0
    let report: @Sendable (String, UInt64, UInt64) -> Void
    init(_ report: @escaping @Sendable (String, UInt64, UInt64) -> Void) { self.report = report }
}

private final class RemoteHandle {
    let value: OpaquePointer
    init(_ value: OpaquePointer) { self.value = value }
    deinit { xst_sftp_close(value) }
}
private actor SFTPConnection {
    private var handle: RemoteHandle?
    nonisolated let token = TransferToken()
    private let host: String
    private let port: UInt16
    private let key: String?
    private let control: String?
    private let login: CommandLogin?
    init(host: String, port: UInt16, key: String?, control: String?, login: CommandLogin?) {
        self.login = login
        self.host = host
        self.port = port
        self.key = key?.isEmpty == false ? key : nil
        self.control = control?.isEmpty == false ? control : nil
    }
    func close() {
        handle = nil
    }

    struct Result: Sendable {
        var target: String?
        var error: String?
        var listingError: String?
        var items: [RemoteItem]?
    }
    func run(
        directory: String?, reload: Bool, action: SFTPAction?, connectionError: String, pathError: String,
        progress: @escaping @Sendable (String, UInt64, UInt64) -> Void
    ) -> Result {
        var result = Result(target: directory)
        if handle == nil {
            var error: UnsafeMutablePointer<CChar>?
            if let login {
                handle = xst_sftp_open_login(login.pointer, login.directory, token.pointer, &error).map(RemoteHandle.init)
            } else {
                handle = xst_sftp_open_cancellable(host, port, key, control, token.pointer, &error).map(RemoteHandle.init)
            }
            result.error = takeError(error)
        }
        guard let session = handle?.value else {
            result.error = result.error ?? connectionError
            return result
        }
        if action == nil || result.target == nil {
            var path: UnsafeMutablePointer<CChar>?
            result.error = takeError(xst_sftp_realpath(session, directory ?? ".", &path))
            if let path {
                result.target = String(validatingCString: path)
                xst_sftp_free_string(path)
            }
        }
        guard let target = result.target, target.hasPrefix("/"), result.error == nil else {
            result.error = result.error ?? pathError
            close()
            return result
        }
        if let action {
            let state = TransferProgress(progress)
            withExtendedLifetime(state) {
                xst_sftp_set_progress(
                    session,
                    { ctx, bytes, count, done, total in
                        guard let ctx, let bytes else { return }
                        let state = Unmanaged<TransferProgress>.fromOpaque(ctx).takeUnretainedValue()
                        let now = ProcessInfo.processInfo.systemUptime
                        if now - state.last < 0.064 { return }
                        state.last = now
                        state.report(
                            String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self), done,
                            total)
                    }, Unmanaged.passUnretained(state).toOpaque())
                result.error = takeError(action(session))
                xst_sftp_set_progress(session, nil, nil)
            }
        }
        if reload {
            var items = [RemoteItem]()
            result.listingError = withUnsafeMutablePointer(to: &items) { list in
                takeError(
                    xst_sftp_list(session, target, list) { ctx, raw, kind, size in
                        guard let ctx, let raw, let name = String(validatingCString: raw), validItemName(name) else {
                            return
                        }
                        ctx.assumingMemoryBound(to: [RemoteItem].self).pointee.append(
                            RemoteItem(name: name, kind: SFTPKind(rawValue: kind) ?? .other, size: size))
                    })
            }
            if result.listingError == nil {
                result.items = items.sorted {
                    if ($0.kind == .directory) != ($1.kind == .directory) { return $0.kind == .directory }
                    return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
            }
        }
        if result.listingError != nil || (!reload && result.error != nil) { close() }
        return result
    }
}
private final class FileCommand: NSButton {
    // The custom fill and glyph use the full frame, without AppKit bezel margins.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    var theme: WindowTheme?
    var primary = false
    var expandedWidth: CGFloat {
        ceil((toolTip ?? "").size(withAttributes: [.font: font ?? xInterfaceFont(13, .regular)]).width) + 44
    }
    func setCompact(_ compact: Bool) {
        title = compact ? "" : toolTip ?? ""
        imagePosition = compact ? .imageOnly : .imageLeading
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }
    private var hover = false
    private var tracking: NSTrackingArea?

    override var acceptsFirstResponder: Bool { isEnabled }
    override func becomeFirstResponder() -> Bool {
        defer { needsDisplay = true }
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
        defer { needsDisplay = true }
        return super.resignFirstResponder()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if tracking == nil {
            let area = NSTrackingArea(
                rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self)
            addTrackingArea(area)
            tracking = area
        }
    }
    override func mouseEntered(with event: NSEvent) {
        hover = true
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        hover = false
        needsDisplay = true
    }
    override var intrinsicContentSize: NSSize {
        NSSize(width: title.isEmpty ? 32 : expandedWidth, height: 32)
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let theme else { return }
        let focused = window?.firstResponder === self
        let color = focused || primary ? theme.accent : theme.foreground
        let opacity: CGFloat =
            !isEnabled ? 0 : isHighlighted ? 0.29 : focused ? 0.27 : hover ? 0.14 : primary ? 0.11 : 0
        color.withAlphaComponent(opacity).setFill()
        if title.isEmpty {
            let diameter = min(bounds.width, bounds.height)
            let circle = NSRect(
                x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2,
                width: diameter, height: diameter)
            NSBezierPath(ovalIn: circle).fill()
        } else {
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        let ink = theme.foreground.withAlphaComponent(isEnabled ? 1 : 0.44)
        let symbolColor = primary && isEnabled ? theme.accent : ink
        if let image {
            let icon = image.withSymbolConfiguration(.init(paletteColors: [symbolColor])) ?? image
            let scale = 16 / max(1, max(icon.size.width, icon.size.height))
            let size = NSSize(width: icon.size.width * scale, height: icon.size.height * scale)
            let midX = title.isEmpty ? bounds.midX : 18
            icon.draw(
                in: NSRect(
                    x: midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        if !title.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .foregroundColor: ink, .font: font ?? xInterfaceFont(13, .regular),
            ]
            title.draw(
                at: NSPoint(x: 32, y: floor(bounds.midY - title.size(withAttributes: attrs).height / 2)),
                withAttributes: attrs)
        }
    }
}

private final class FileRow: NSTableRowView {
    var tint = NSColor.controlAccentColor
    override func drawSelection(in dirtyRect: NSRect) {
        let focused = window?.firstResponder === superview
        tint.withAlphaComponent(focused ? 0.30 : 0.18).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 7, yRadius: 7).fill()
    }
}

private final class FileTable: NSTableView {
    override func keyDown(with event: NSEvent) {
        guard let browser = delegate as? SFTPBrowser,
            event.modifierFlags.intersection([.control, .command, .option, .shift]).isEmpty
        else {
            return super.keyDown(with: event)
        }
        switch event.keyCode {
        case 36, 76: browser.openItem(nil)
        case 51: browser.parent(nil)
        case 120: browser.rename(nil)
        case 117: browser.remove(nil)
        default: super.keyDown(with: event)
        }
    }
    override func becomeFirstResponder() -> Bool {
        defer { needsDisplay = true }
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
        defer { needsDisplay = true }
        return super.resignFirstResponder()
    }
}

// The heading and each virtualized row use the same column widths.
private final class FileColumns: NSTableCellView {
    let name = NSTextField(labelWithString: "")
    let kind = NSTextField(labelWithString: "")
    let bytes = NSTextField(labelWithString: "")
    let icon = NSImageView()
    init(heading: Bool) {
        super.init(frame: .zero)
        for label in [name, kind, bytes] {
            label.font = xInterfaceFont(heading ? 12 : label === name ? 14 : 13, heading ? .medium : .regular)
            label.lineBreakMode = .byTruncatingMiddle
            label.usesSingleLineMode = true
            label.translatesAutoresizingMaskIntoConstraints = false
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(label)
            label.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        bytes.alignment = .right
        if !heading { bytes.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular) }
        if !heading {
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.setAccessibilityElement(false)
            addSubview(icon)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                icon.widthAnchor.constraint(equalToConstant: 18), icon.heightAnchor.constraint(equalToConstant: 18),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: heading ? 12 : 40),
            name.trailingAnchor.constraint(equalTo: kind.leadingAnchor, constant: -12),
            kind.widthAnchor.constraint(equalToConstant: 88),
            kind.trailingAnchor.constraint(equalTo: bytes.leadingAnchor, constant: -12),
            bytes.widthAnchor.constraint(equalToConstant: 164),
            bytes.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])
    }
    required init?(coder: NSCoder) { nil }
}

final class SFTPBrowser: NSWindowController {
    required init?(coder: NSCoder) { nil }
    private let _host: String
    private let _identityFile: String?
    private let _controlPath: String?
    private let login: CommandLogin?
    private var _directory: String?
    private let _port: UInt
    private var _generation: UInt = 0
    private var connection: SFTPConnection?
    private var _busy: Bool = false
    private var _items: [RemoteItem] = []
    private var _dragSource: String?
    private let config: Config
    private let hostName: String
    private let address: String
    let surface: WindowSurface
    private var theme: WindowTheme
    private let mark = NSImageView()
    private let endpoint = NSTextField(labelWithString: "")
    private let heading = NSTextField(labelWithString: "")
    private let columns = FileColumns(heading: true)
    private let sheet = NSView()
    private let scroller = NSScrollView()
    private let toolbar = NSStackView()
    private let empty = NSTextField(labelWithString: "")
    private let _table = FileTable()
    // Optical centering for 14 pt PingFang paths, including the live field editor.
    private let _path = XSTCapsuleField.field(withText: "", textOffsetY: 2)
    private let _status = NSTextField(wrappingLabelWithString: "")
    private let _progress = NSProgressIndicator()
    private let _up = FileCommand()
    private let _reload = FileCommand()
    private let _mkdir = FileCommand()
    private let _upload = FileCommand()
    private let _folder = FileCommand()
    private let _download = FileCommand()
    private let _rename = FileCommand()
    private let _remove = FileCommand()
    private var commands: [FileCommand] { [_mkdir, _upload, _folder, _download, _rename, _remove] }
    private var lastError = false
    private var showsCount = false
    private var appearanceObservation: NSKeyValueObservation?

    init(
        config: Config, name: String?, host: String, port: UInt, identityFile: String?, controlPath: String?,
        login: CommandLogin? = nil
    ) {
        self.login = login
        let window = XSTWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 494),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        self.config = config
        address = port == 0 ? host : host + " · " + String(port)
        hostName = name.flatMap { $0.isEmpty ? nil : $0 } ?? address
        theme = WindowTheme(config.colors())
        surface = WindowSurface(in: window)
        _host = host
        _port = port
        _identityFile = identityFile
        _controlPath = controlPath
        super.init(window: window)
        window.dialogConfig = config
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 540, height: 300)
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.titleVisibility = .hidden
        window.tabbingMode = .disallowed
        window.center()
        buildContent()
        window.delegate = self
        window.initialFirstResponder = _path
        applyConfig()
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applyConfig() }
        }
    }
    override func showWindow(_ sender: Any?) {
        let opening = window?.isVisible != true
        guard let port = UInt16(exactly: _port) else {
            message(XText("SSH 端口无效", "Invalid SSH port"), error: true)
            return
        }
        if connection == nil {
            connection = SFTPConnection(host: _host, port: port, key: _identityFile, control: _controlPath, login: login)
        }
        super.showWindow(sender)
        if opening { reload(nil) }
    }
    func windowWillClose(_ note: Notification) {
        _generation += 1
        _busy = false
        endProgress()
        restorePath()
        connection?.token.cancel()
        if let connection { Task { await connection.close() } }
        connection = nil
    }
    private func buildContent() {
        guard let root = window?.contentView else { return }
        let title = NSStackView(views: [mark, heading, endpoint])
        endpoint.font = xInterfaceFont(12, .regular)
        endpoint.lineBreakMode = .byTruncatingMiddle
        endpoint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.spacing = 8
        mark.imageScaling = .scaleProportionallyUpOrDown
        mark.setAccessibilityElement(false)
        heading.font = xInterfaceFont(14, .semibold)
        heading.lineBreakMode = .byTruncatingMiddle
        heading.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        _path.delegate = self
        _path.font = xInterfaceFont(14, .regular)
        _path.identifier = .init("sftp.path")
        _path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        _path.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let nav = NSStackView(views: [_up, _reload, _path])
        nav.spacing = 4
        nav.setCustomSpacing(8, after: _reload)
        let symbols = [
            "arrow.up", "arrow.clockwise", "folder.badge.plus", "arrow.up.doc", "folder.badge.arrow.up",
            "arrow.down.to.line", "pencil", "trash",
        ]
        let actions = [
            #selector(parent(_:)), #selector(reload(_:)), #selector(createDirectory(_:)), #selector(upload(_:)),
            #selector(uploadFolder(_:)), #selector(download(_:)), #selector(rename(_:)), #selector(remove(_:)),
        ]
        for (index, button) in ([_up, _reload] + commands).enumerated() {
            button.target = self
            button.action = actions[index]
            button.isBordered = false
            button.focusRingType = .none
            button.font = xInterfaceFont(13, .regular)
            button.image =
                NSImage(systemSymbolName: symbols[index], accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: index == 4 ? "folder" : "arrow.up", accessibilityDescription: nil)
            button.imagePosition = index < 2 ? .imageOnly : .imageLeading
            button.heightAnchor.constraint(equalToConstant: 32).isActive = true
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        for button in [_up, _reload] { button.widthAnchor.constraint(equalToConstant: 32).isActive = true }
        _mkdir.primary = true
        toolbar.spacing = 4
        for button in commands { toolbar.addArrangedSubview(button) }
        toolbar.addArrangedSubview(NSView())

        _table.delegate = self
        _table.dataSource = self
        _table.registerForDraggedTypes(
            NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) } + [.fileURL])
        _table.setDraggingSourceOperationMask(.move, forLocal: true)
        _table.setDraggingSourceOperationMask(.copy, forLocal: false)
        _table.target = self
        _table.doubleAction = #selector(openItem(_:))
        _table.rowHeight = 32
        _table.intercellSpacing = .zero
        _table.style = .fullWidth
        _table.focusRingType = .none
        _table.headerView = nil
        _table.backgroundColor = .clear
        _table.gridStyleMask = []
        let column = NSTableColumn(identifier: .init("entry"))
        column.minWidth = 200
        column.resizingMask = .autoresizingMask
        _table.addTableColumn(column)
        _table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        scroller.drawsBackground = false
        scroller.borderType = .noBorder
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.documentView = _table
        sheet.wantsLayer = true
        sheet.layer?.cornerRadius = 12
        sheet.layer?.masksToBounds = true
        empty.font = xInterfaceFont(13, .regular)
        empty.isHidden = true
        _status.font = xInterfaceFont(12, .regular)
        _status.isSelectable = true
        _status.maximumNumberOfLines = 3
        _status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        _progress.style = .bar
        _progress.controlSize = .small
        _progress.isDisplayedWhenStopped = true
        _progress.isHidden = true
        let footer = NSStackView(views: [_status, _progress])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 5
        for view in [title, nav, sheet, toolbar, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        for view in [columns, scroller, empty] {
            view.translatesAutoresizingMaskIntoConstraints = false
            sheet.addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            title.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 88),
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 7),
            title.heightAnchor.constraint(equalToConstant: 24),
            mark.widthAnchor.constraint(equalToConstant: 20), mark.heightAnchor.constraint(equalToConstant: 20),
            nav.topAnchor.constraint(equalTo: root.topAnchor, constant: 44),
            nav.heightAnchor.constraint(equalToConstant: 32), _path.heightAnchor.constraint(equalToConstant: 32),
            nav.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            nav.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            sheet.topAnchor.constraint(equalTo: nav.bottomAnchor, constant: 12),
            sheet.leadingAnchor.constraint(equalTo: nav.leadingAnchor),
            sheet.trailingAnchor.constraint(equalTo: nav.trailingAnchor),
            columns.topAnchor.constraint(equalTo: sheet.topAnchor, constant: 4),
            columns.heightAnchor.constraint(equalToConstant: 32),
            columns.leadingAnchor.constraint(equalTo: sheet.leadingAnchor, constant: 4),
            columns.widthAnchor.constraint(equalTo: scroller.widthAnchor),
            scroller.topAnchor.constraint(equalTo: columns.bottomAnchor),
            scroller.leadingAnchor.constraint(equalTo: columns.leadingAnchor),
            scroller.trailingAnchor.constraint(equalTo: sheet.trailingAnchor, constant: -4),
            scroller.bottomAnchor.constraint(equalTo: sheet.bottomAnchor, constant: -4),
            empty.centerXAnchor.constraint(equalTo: scroller.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroller.centerYAnchor),
            toolbar.leadingAnchor.constraint(equalTo: sheet.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: sheet.trailingAnchor),
            toolbar.topAnchor.constraint(equalTo: sheet.bottomAnchor, constant: 8),
            toolbar.heightAnchor.constraint(equalToConstant: 32),
            footer.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 7),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
            footer.leadingAnchor.constraint(equalTo: sheet.leadingAnchor, constant: 2),
            footer.trailingAnchor.constraint(equalTo: sheet.trailingAnchor, constant: -2),
            _status.widthAnchor.constraint(equalTo: footer.widthAnchor),
            _status.heightAnchor.constraint(greaterThanOrEqualToConstant: 16),
            _progress.widthAnchor.constraint(equalTo: footer.widthAnchor),
        ])
    }

    func applyConfig() {
        theme = WindowTheme(config.colors())
        surface.apply(theme)
        let title = XText("远程文件", "Remote Files") + " · " + hostName
        window?.title = title
        heading.stringValue = title
        heading.toolTip = address
        endpoint.stringValue = address
        endpoint.isHidden = hostName == address
        endpoint.textColor = secondary
        endpoint.toolTip = address
        heading.textColor = theme.foreground
        mark.image = xAppIcon(config.values["appIcon"] as? String, 20)
        _path.theme = theme
        _path.placeholderString = XText("远程目录", "Remote directory")
        _path.setAccessibilityLabel(XText("远程目录路径", "Remote directory path"))
        let labels = [
            XText("上层", "Parent Directory"), XText("刷新", "Refresh"), XText("新建目录", "New Folder"),
            XText("上传文件", "Upload Files"), XText("上传目录", "Upload Folder"), XText("下载", "Download"),
            XText("重命名", "Rename"), XText("删除", "Delete"),
        ]
        for (button, label) in zip([_up, _reload] + commands, labels) {
            button.theme = theme
            button.toolTip = label
            button.setAccessibilityLabel(label)
            if button === _up || button === _reload { button.setCompact(true) }
            button.needsDisplay = true
        }
        fitCommands()
        sheet.layer?.backgroundColor = theme.panel.cgColor
        _table.setAccessibilityLabel(XText("远程文件列表", "Remote files"))
        columns.name.stringValue = XText("名称", "Name")
        columns.kind.stringValue = XText("类型", "Type")
        columns.bytes.stringValue = XText("字节", "Bytes")
        for label in [columns.name, columns.kind, columns.bytes, empty] { label.textColor = secondary }
        empty.stringValue = XText("空目录", "Empty directory")
        if showsCount {
            _status.stringValue = String(format: XText("%lu 项", "%lu items"), _items.count)
        }
        _status.textColor = lastError ? .systemRed : secondary
        let selected = _table.selectedRow
        _table.reloadData()
        if _items.indices.contains(selected) {
            _table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
        }
        updateButtons()
    }
    private var secondary: NSColor { theme.foreground.withAlphaComponent(theme.solid ? 0.92 : 0.76) }

    func windowDidResize(_ notification: Notification) { fitCommands() }
    private func fitCommands() {
        guard let width = window?.contentView?.bounds.width else { return }
        let available = width - 32
        var needed = commands.reduce(CGFloat.zero) { $0 + $1.expandedWidth + toolbar.spacing }
        for button in commands.reversed() {
            let compact = needed > available
            button.setCompact(compact)
            if compact { needed -= button.expandedWidth - 32 }
        }
    }
    func selection() -> RemoteItem? {
        let row: Int = _table.selectedRow
        return (row >= 0 && row < Int(_items.count)) ? _items[row] : nil
    }
    func updateButtons() {
        let item = selection()
        let ready = !_busy && _directory != nil
        _path.isEditable = !_busy
        _mkdir.isEnabled = ready
        _folder.isEnabled = ready
        empty.isHidden = !ready || !_items.isEmpty
        _reload.isEnabled = !_busy
        _up.isEnabled = !_busy && _directory != nil && _directory != "/"
        _upload.isEnabled = ready
        _download.isEnabled = !_busy && (item?.kind == .file || item?.kind == .directory)
        _remove.isEnabled = !_busy && item != nil
        _rename.isEnabled = _remove.isEnabled
    }
    private func message(_ message: String, error: Bool) {
        _status.stringValue = message
        _status.toolTip = _status.stringValue
        lastError = error
        showsCount = false
        _status.textColor = error ? .systemRed : secondary
    }
    func numberOfRows(in tableView: NSTableView) -> Int {
        return _items.count
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        self.updateButtons()
    }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("sftp.row")
        let view = tableView.makeView(withIdentifier: id, owner: self) as? FileRow ?? FileRow()
        view.identifier = id
        view.tint = theme.accent
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let item = _items[row]
        let id = NSUserInterfaceItemIdentifier("sftp.entry")
        let view = tableView.makeView(withIdentifier: id, owner: self) as? FileColumns ?? FileColumns(heading: false)
        view.identifier = id
        let symbol: String
        switch item.kind {
        case .directory:
            symbol = "folder.fill"
            view.kind.stringValue = XText("目录", "Folder")
        case .file:
            symbol = "doc"
            view.kind.stringValue = XText("文件", "File")
        case .link:
            symbol = "link"
            view.kind.stringValue = XText("符号链接", "Symbolic link")
        case .other:
            symbol = "questionmark.square"
            view.kind.stringValue = XText("其他", "Other")
        }
        view.icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        view.icon.contentTintColor = theme.accent
        view.name.stringValue = item.name
        view.name.textColor = theme.foreground
        view.kind.textColor = secondary
        view.bytes.stringValue = item.kind == .file ? String(item.size) : ""
        view.bytes.textColor = secondary
        view.toolTip = item.name
        return view
    }

    func displayEntries(_ items: [RemoteItem], directory: String) {
        let selected = directory == _directory ? selection()?.name : nil
        _directory = directory
        _path.stringValue = directory
        _path.toolTip = directory
        _items = items
        _table.reloadData()
        _table.deselectAll(nil)
        if let index = items.firstIndex(where: { $0.name == selected }) {
            _table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        updateButtons()
        showCount()
    }
    private func showCount() {
        message(String(format: XText("%lu 项", "%lu items"), _items.count), error: false)
        showsCount = true
    }

    func control(_ control: NSControl, textView editor: NSTextView, doCommandBy command: Selector) -> Bool {
        guard control === _path, !editor.hasMarkedText() else { return false }
        if command == #selector(NSResponder.cancelOperation(_:)) {
            restorePath()
            window?.makeFirstResponder(_table)
            return true
        }
        guard command == #selector(NSResponder.insertNewline(_:)) else { return false }
        guard !_busy, let target = Self.destination(editor.string, from: _directory) else {
            restorePath()
            return true
        }
        window?.makeFirstResponder(_table)
        runAt(target, progress: XText("正在读取目录…", "Loading directory…"), success: nil, reload: true, action: nil)
        return true
    }

    static func destination(_ path: String, from directory: String?) -> String? {
        guard !path.isEmpty, path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        if path.hasPrefix("/") { return path }
        guard let directory else { return path }
        return (directory == "/" ? "/" : directory + "/") + path
    }
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field === _path else { return }
        restorePath()
    }
    private func restorePath() {
        _path.stringValue = _directory ?? ""
        _path.currentEditor()?.string = _path.stringValue
    }
    func beginProgress(_ label: String) {
        self.message(label, error: false)
        _status.maximumNumberOfLines = 1
        _status.lineBreakMode = .byTruncatingMiddle
        _progress.isIndeterminate = true
        _progress.isHidden = false
        _progress.startAnimation(nil)
    }
    func endProgress() {
        _status.lineBreakMode = .byWordWrapping
        _status.maximumNumberOfLines = 3
        _progress.stopAnimation(nil)
        _progress.isHidden = true
    }
    // Only the serial worker touches the SFTP handle. Apply a listing to the table only when it is complete.
    private func runAt(
        _ directory: String?, progress: String, success: String?, reload: Bool,
        completion: ((Error?) -> Void)? = nil, action: SFTPAction?
    ) {
        guard !_busy, let connection else {
            completion?(CocoaError(.userCancelled))
            return
        }
        _busy = true
        if _path.currentEditor() != nil { window?.makeFirstResponder(_table) }
        updateButtons()
        beginProgress(progress)
        Task { [self] in
            let result = await connection.run(
                directory: directory, reload: reload, action: action,
                connectionError: XText("无法连接 SFTP", "Could not connect to SFTP"),
                pathError: XText("远程目录路径无效", "Invalid remote directory")
            ) { [weak self] source, done, total in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.connection === connection, self._busy else { return }
                    let known = total != UInt64.max && total > 0
                    let percent = known ? 100 * Double(done) / Double(total) : 0
                    self._progress.isIndeterminate = !known
                    if known { self._progress.doubleValue = percent } else { self._progress.startAnimation(nil) }
                    let amount = known ? " " + String(Int(percent)) + "%" : ""
                    self.message(progress + amount + " · " + (source as NSString).lastPathComponent, error: false)
                    self._status.toolTip = source
                }
            }
            guard self.connection === connection else {
                completion?(CocoaError(.userCancelled))
                return
            }
            if let items = result.items, let target = result.target {
                displayEntries(items, directory: target)
            } else if reload {
                restorePath()
            }
            var status = result.error ?? success
            if let issue = result.listingError {
                status =
                    status.map {
                        String(format: XText("%@\n刷新目录失败：%@", "%@\nCould not refresh directory: %@"), $0, issue)
                    } ?? issue
            }
            if let status {
                message(status, error: result.error != nil || result.listingError != nil)
            } else if result.items == nil {
                showCount()
            }
            _busy = false
            endProgress()
            updateButtons()
            completion?(
                result.error.map { NSError(domain: "xst.sftp", code: 1, userInfo: [NSLocalizedDescriptionKey: $0]) })
        }
    }
}
extension SFTPBrowser: NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate,
    NSFilePromiseProviderDelegate
{
    @objc func reload(_ sender: Any?) {
        runAt(_directory, progress: XText("正在读取目录…", "Loading directory…"), success: nil, reload: true, action: nil)
    }
    @objc func parent(_ sender: Any?) {
        guard _up.isEnabled, let directory = _directory else { return }
        runAt(
            (directory as NSString).deletingLastPathComponent, progress: XText("正在读取目录…", "Loading directory…"),
            success: nil, reload: true, action: nil)
    }
    private func path(_ name: String) -> String { ((_directory ?? "") as NSString).appendingPathComponent(name) }
    @objc func openItem(_ sender: Any?) {
        let row = sender == nil ? _table.selectedRow : _table.clickedRow
        guard !_busy, _items.indices.contains(row), _items[row].kind == .directory || _items[row].kind == .link else {
            return
        }
        runAt(
            path(_items[row].name), progress: XText("正在读取目录…", "Loading directory…"), success: nil, reload: true,
            action: nil)
    }
    @objc func upload(_ sender: Any?) {
        pickUpload(folder: false)
    }
    @objc func uploadFolder(_ sender: Any?) {
        pickUpload(folder: true)
    }
    private func pickUpload(folder: Bool) {
        guard !_busy, let window, let directory = _directory else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = true
        panel.prompt = folder ? XText("上传目录", "Upload Folder") : XText("上传文件", "Upload Files")
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { _ = self?.uploadURLs(panel.urls, to: directory) }
        }
    }
    private func uploadURLs(_ urls: [URL], to directory: String) -> Bool {
        guard !_busy, !directory.isEmpty, !urls.isEmpty,
            urls.allSatisfy({ $0.isFileURL && validItemName($0.lastPathComponent) })
        else { return false }
        runAt(
            _directory, progress: XText("正在上传…", "Uploading…"), success: XText("上传完成", "Upload complete"), reload: true
        ) { s in
            for url in urls {
                if let error = xst_sftp_upload(
                    s, url.path, (directory as NSString).appendingPathComponent(url.lastPathComponent))
                {
                    return error
                }
            }
            return nil
        }
        return true
    }

    func tableView(
        _ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt point: NSPoint,
        forRowIndexes rows: IndexSet
    ) {
        if rows.count == 1, let index = rows.first, _items.indices.contains(index) {
            _dragSource = path(_items[index].name)
        } else {
            _dragSource = nil
        }
    }
    func tableView(
        _ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt point: NSPoint,
        operation: NSDragOperation
    ) { _dragSource = nil }
    private func dropDirectory(_ row: Int, _ operation: NSTableView.DropOperation) -> String? {
        guard operation == .on, _items.indices.contains(row), _items[row].kind == .directory else { return nil }
        return path(_items[row].name)
    }
    private func canMove(_ target: String?) -> Bool {
        guard !_busy, let source = _dragSource, let target else { return false }
        return _directory == (source as NSString).deletingLastPathComponent && source != target
    }
    func tableView(
        _ table: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
        proposedDropOperation op: NSTableView.DropOperation
    ) -> NSDragOperation {
        let target = dropDirectory(row, op)
        if info.draggingSource as? NSTableView === table { return canMove(target) ? .move : [] }
        guard !_busy, _directory != nil,
            info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        else { return [] }
        if target == nil { table.setDropRow(-1, dropOperation: .on) }
        return .copy
    }
    func tableView(
        _ table: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation op: NSTableView.DropOperation
    ) -> Bool {
        let target = dropDirectory(row, op)
        if info.draggingSource as? NSTableView === table {
            guard canMove(target), let source = _dragSource, let target else { return false }
            let to = (target as NSString).appendingPathComponent((source as NSString).lastPathComponent)
            runAt(_directory, progress: XText("正在移动…", "Moving…"), success: XText("已移动", "Moved"), reload: true) {
                xst_sftp_rename($0, source, to)
            }
            return true
        }
        guard
            let urls = info.draggingPasteboard.readObjects(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            let directory = target ?? _directory
        else { return false }
        return uploadURLs(urls, to: directory)
    }
    private struct Promise: Sendable {
        let source: String
        let owner: SFTPBrowser
        let generation: UInt
    }
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = _items[row]
        guard !_busy, _directory != nil, item.kind == .file || item.kind == .directory else { return nil }
        let promise = NSFilePromiseProvider(
            fileType: item.kind == .directory ? "public.folder" : "public.data", delegate: self)
        promise.userInfo = Promise(source: path(item.name), owner: self, generation: _generation)
        return promise
    }
    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String {
        guard let promise = provider.userInfo as? Promise else { return "" }
        return (promise.source as NSString).lastPathComponent
    }
    nonisolated func filePromiseProvider(
        _ provider: NSFilePromiseProvider, writePromiseTo url: URL,
        completionHandler finish: @escaping @Sendable (Error?) -> Void
    ) {
        guard let promise = provider.userInfo as? Promise, url.isFileURL else {
            finish(CocoaError(.userCancelled))
            return
        }
        Task { @MainActor in
            guard promise.generation == self._generation else {
                finish(CocoaError(.userCancelled))
                return
            }
            self.download(promise.source, to: url, completion: finish)
        }
    }
    private func download(_ source: String, to url: URL, completion: ((Error?) -> Void)? = nil) {
        runAt(
            _directory, progress: XText("正在下载…", "Downloading…"),
            success: String(format: XText("已下载至 %@", "Downloaded to %@"), url.path), reload: false,
            completion: completion
        ) { xst_sftp_download($0, source, url.path) }
    }
    @objc func download(_ sender: Any?) {
        guard _download.isEnabled, let item = selection(), let window else { return }
        let source = path(item.name)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = XText("下载到此目录", "Download Here")
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let folder = panel.url {
                self?.download(source, to: folder.appendingPathComponent(item.name))
            }
        }
    }
    @objc func createDirectory(_ sender: Any?) {
        guard _mkdir.isEnabled else { return }
        promptName(replacing: nil)
    }
    @objc func rename(_ sender: Any?) {
        guard _rename.isEnabled, let item = selection() else { return }
        promptName(replacing: item.name)
    }
    private func promptName(replacing original: String?) {
        guard let window, let directory = _directory, window.attachedSheet == nil else { return }
        let creating = original == nil
        let alert = GlassDialog(creating ? XText("新建目录", "New Folder") : XText("重命名", "Rename"))
        let field = XSTCapsuleField.field(withText: original ?? "")
        field.theme = theme
        field.placeholderString = creating ? XText("目录名称", "Folder name") : XText("新名称", "New name")
        field.setAccessibilityLabel(field.placeholderString)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 32)
        alert.accessoryView = field
        let confirm = alert.addButton(withTitle: creating ? XText("创建", "Create") : XText("保存", "Save"))
        alert.addButton(withTitle: XText("取消", "Cancel"))
        confirm.isEnabled = false
        let accepts: @Sendable (String) -> Bool = { value in
            validItemName(value) && value.rangeOfCharacter(from: .controlCharacters) == nil && value != original
        }
        let token = NotificationCenter.default.addObserver(
            forName: NSControl.textDidChangeNotification, object: field, queue: .main
        ) { [weak field, weak confirm] _ in
            MainActor.assumeIsolated {
                guard let value = field?.stringValue else { return }
                confirm?.isEnabled = accepts(value)
            }
        }
        alert.present(on: window, focus: field) { [weak self] choice in
            NotificationCenter.default.removeObserver(token)
            guard let self, choice == .alertFirstButtonReturn, _directory == directory, accepts(field.stringValue)
            else { return }
            let target = path(field.stringValue)
            if let original {
                let source = path(original)
                runAt(
                    directory, progress: XText("正在重命名…", "Renaming…"), success: XText("已重命名", "Renamed"), reload: true
                ) {
                    xst_sftp_rename($0, source, target)
                }
            } else {
                runAt(
                    directory, progress: XText("正在创建目录…", "Creating folder…"),
                    success: XText("已创建目录", "Folder created"), reload: true
                ) {
                    xst_sftp_mkdir($0, target)
                }
            }
        }
        field.selectText(nil)
    }
    @objc func remove(_ sender: Any?) {
        guard _remove.isEnabled, let item = selection(), let directory = _directory, let window else { return }
        let source = path(item.name)
        let title = String(format: XText("删除“%@”？", "Delete “%@”?"), item.name)
        let warning =
            item.kind == .directory
            ? XText(
                "此目录及其中所有文件将从远程服务器删除。", "This directory and all of its contents will be deleted from the remote server."
            ) : XText("此项目将从远程服务器删除。", "This item will be deleted from the remote server.")
        let alert = GlassDialog(title, detail: address + "\n" + source + "\n\n" + warning)
        alert.addButton(withTitle: XText("取消", "Cancel"))
        alert.addButton(withTitle: XText("删除", "Delete")).hasDestructiveAction = true
        alert.present(on: window) { [weak self] choice in
            guard let self, choice == .alertSecondButtonReturn, directory == _directory else { return }
            runAt(_directory, progress: XText("正在删除…", "Deleting…"), success: XText("已删除", "Deleted"), reload: true) {
                xst_sftp_remove($0, source)
            }
        }
    }
}
