import AppKit
import ImageIO
import Security
import XstPlatform

struct OTPAccount: Codable, Equatable {
    var name: String
    var secret: String
    var algorithm = "SHA1"
    var digits: UInt32 = 6
    var period: UInt64 = 30
    var counter: UInt64?

    func code(at time: UInt64) -> String? {
        guard (1...86400).contains(period), !secret.utf8.contains(0) else { return nil }
        let number = xst_otp_code(secret, algorithm, digits, counter ?? time / period)
        guard number != UInt32.max else { return nil }
        return String(format: "%0*u", Int32(digits), number)
    }
    private static func decode(_ raw: UnsafeMutablePointer<CChar>?) -> OTPAccount? {
        guard let raw else { return nil }
        defer { xst_otp_free(raw) }
        return try? JSONDecoder().decode(Self.self, from: Data(bytes: raw, count: strlen(raw)))
    }
    static func link(_ uri: String) -> OTPAccount? {
        guard !uri.utf8.contains(0) else { return nil }
        return decode(xst_otp_parse(uri))
    }
    static func image(_ url: URL) -> OTPAccount? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2048,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            let ctx = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        return decode(xst_otp_qr(ctx.data?.assumingMemoryBound(to: UInt8.self), image.width, image.height))
    }
}

@MainActor final class OTPVault {
    #if SETTINGS
        static let shared = OTPVault(service: "com.quwei.xst.otp.tests." + UUID().uuidString)
    #else
        static let shared = OTPVault(service: "com.quwei.xst.otp")
    #endif
    private let query: [String: Any]
    private(set) var accounts = [OTPAccount]()
    private(set) var locked = false
    private(set) var revision = 0
    init(service: String) {
        query = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: "OTP",
        ]
        reload()
    }
    func reload() {
        var read = query
        read[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &value)
        revision += 1
        locked = false
        accounts = []
        if status == errSecItemNotFound { return }
        guard status == errSecSuccess, let data = value as? Data,
            let saved = try? JSONDecoder().decode([OTPAccount].self, from: data),
            saved.allSatisfy({ $0.code(at: 0) != nil })
        else {
            locked = true
            return
        }
        accounts = saved
    }
    func save(_ updated: [OTPAccount]) -> Bool {
        guard !locked, let data = try? JSONEncoder().encode(updated) else { return false }
        var result: OSStatus
        if updated.isEmpty {
            result = SecItemDelete(query as CFDictionary)
        } else {
            let change = [kSecValueData as String: data]
            result = SecItemUpdate(query as CFDictionary, change as CFDictionary)
            if result == errSecItemNotFound {
                var entry = query
                entry[kSecValueData as String] = data
                entry[kSecAttrLabel as String] = "xst OTP"
                result = SecItemAdd(entry as CFDictionary, nil)
            }
        }
        guard result == errSecSuccess else { return false }
        accounts = updated
        revision += 1
        return true
    }
}

private final class OTPList: NSView {
    override var isFlipped: Bool { true }
}
private final class ImportButton: NSButton {
    var theme: WindowTheme!
    override func draw(_ dirtyRect: NSRect) {
        let focus = isHighlighted || window?.firstResponder == self
        (focus ? theme.accent : theme.foreground).withAlphaComponent(focus ? 0.22 : 0.08).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 18, yRadius: 18).fill()
        let icon = image?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
                .applying(.init(paletteColors: [theme.foreground])))
        if let icon {
            let size = icon.size
            icon.draw(
                in: NSRect(
                    x: 24 - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        (title as NSString).draw(
            at: NSPoint(x: 44, y: bounds.midY - 9),
            withAttributes: [
                .font: xInterfaceFont(13, .medium), .foregroundColor: theme.foreground,
            ])
    }
}

private final class CodeButton: NSButton {
    var theme: WindowTheme!
    var value = ""
    var note = ""
    var progress: CGFloat = 0
    private var hovered = false
    weak var panel: OTPPanel?
    var movable = false
    var moving = false { didSet { needsDisplay = true } }

    override func resetCursorRects() {
        super.resetCursorRects()
        if movable {
            // Leave the trailing actions button out of the drag target.
            let split = bounds.width - 34
            addCursorRect(NSMakeRect(0, 0, split, bounds.height), cursor: .openHand)
            addCursorRect(NSMakeRect(split, 32, 34, bounds.height - 32), cursor: .openHand)
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard movable, let panel else { return super.mouseDown(with: event) }
        panel.trackCard(self, event: event)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingAreas.isEmpty {
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited], owner: self,
                    userInfo: nil))
        }
    }
    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let focused = moving || isHighlighted || window?.firstResponder == self
        let ink = theme.foreground
        let accent = theme.dark ? theme.accent : theme.accent.blended(withFraction: 0.36, of: ink) ?? ink
        // Mask text on the neighboring card as the dragged row passes over it.
        let fill =
            moving
            ? theme.background.blended(withFraction: 0.18, of: accent) ?? theme.background
            : (focused ? accent : ink).withAlphaComponent(focused ? 0.18 : hovered ? 0.115 : 0.065)
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 13, yRadius: 13).fill()
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (title as NSString).draw(
            in: NSMakeRect(12, 9, bounds.width - 48, 19),
            withAttributes: [
                .font: xInterfaceFont(12, .medium), .foregroundColor: ink, .paragraphStyle: style,
            ])
        (value as NSString).draw(
            at: NSPoint(x: 12, y: 31),
            withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 23, weight: .semibold), .foregroundColor: accent,
            ])
        let center = NSPoint(x: bounds.width - 27, y: 49)
        if progress > 0 {
            for (fraction, color) in [(CGFloat(1), ink.withAlphaComponent(0.12)), (progress, accent)] {
                let ring = NSBezierPath()
                ring.appendArc(withCenter: center, radius: 14, startAngle: -90, endAngle: -90 + 360 * fraction)
                ring.lineWidth = 2.2
                ring.lineCapStyle = .round
                color.setStroke()
                ring.stroke()
            }
        }
        if !moving && (note == XText("已复制", "Copied") || hovered) {
            let glyph = note == XText("已复制", "Copied") ? "checkmark" : "doc.on.doc"
            NSImage(systemSymbolName: glyph, accessibilityDescription: nil)?
                .withSymbolConfiguration(
                    NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [ink])))?
                .draw(
                    in: NSMakeRect(center.x - 6, center.y - 6, 12, 12), from: .zero, operation: .sourceOver,
                    fraction: 1, respectFlipped: true, hints: nil)
        } else {
            style.alignment = .center
            (note as NSString).draw(
                in: NSMakeRect(center.x - 21, center.y - 7, 42, 16),
                withAttributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: note.count > 3 ? 9 : 11, weight: .medium),
                    .foregroundColor: ink, .paragraphStyle: style,
                ])
        }
    }
}

final class OTPPanel: DockPanel, NSTextFieldDelegate {
    private let list = OTPList()
    private let status = NSTextField(labelWithString: "")
    private let vault: OTPVault
    private var emptyActions = [NSButton]()
    private var revision = -1
    private let rowHeight: CGFloat = 79
    private var stride: CGFloat { rowHeight + 8 }
    private var rows = [(CodeButton, CircularIconButton)]()
    private var copied: Int?
    private var copiedUntil = Date.distantPast
    private var editor: GlassDialog?
    private var draft: (() -> OTPAccount?)?
    private var error = "" { didSet { tick = 0 } }
    private var tick: UInt64 = 0
    override init(owner: Workspace, config: Config) {
        vault = .shared
        super.init(owner: owner, config: config)
        scroll.documentView = list
        status.font = xInterfaceFont(12, .regular)
        status.lineBreakMode = .byTruncatingTail
        addSubview(status)
        apply(config)
    }
    required init?(coder: NSCoder) { nil }
    override func syncControls() {
        super.syncControls()
        icon(action, "plus", XText("添加动态口令", "Add OTP"))
        revision = -1
        refresh()
    }
    override func layout() {
        super.layout()
        status.frame = NSMakeRect(15, 42, bounds.width - 30, 20)
        scroll.frame = NSMakeRect(0, 69, bounds.width, max(0, bounds.height - 72))
        list.frame.size = NSMakeSize(bounds.width, rows.isEmpty ? 129 : CGFloat(rows.count) * stride)
        for (index, button) in emptyActions.enumerated() {
            button.frame = NSMakeRect(12, CGFloat(index) * 42, bounds.width - 24, 36)
        }
        for i in rows.indices { position(i, y: CGFloat(i) * stride) }
    }

    private func position(_ index: Int, y: CGFloat, animate: Bool = false) {
        let (card, more) = rows[index]
        let oldCard = card.frame
        let oldMore = more.frame
        card.frame = NSMakeRect(10, y, bounds.width - 20, rowHeight)
        more.frame = NSMakeRect(bounds.width - 44, y + 3, 28, 28)
        if animate && xMotionEnabled() {
            animatePlacement(card, oldCard, list)
            animatePlacement(more, oldMore, list)
        }
    }

    override func pointer(at point: NSPoint) -> NSCursor {
        if rows.count > 1, let card = hitTest(convert(point, to: superview)) as? CodeButton {
            return card.moving ? .closedHand : .openHand
        }
        return super.pointer(at: point)
    }

    fileprivate func trackCard(_ card: CodeButton, event: NSEvent) {
        guard let window, revision == vault.revision, rows.indices.contains(card.tag) else { return }
        let source = card.tag
        let more = rows[source].1
        let version = revision
        let start = event.locationInWindow
        let grab = list.convert(start, from: nil).y - card.frame.minY
        var target = source
        var point = start
        var scrollStep: CGFloat = 0
        var commit = false
        card.highlight(true)
        defer {
            card.highlight(false)
            if card.moving {
                card.moving = false
                card.layer?.zPosition = 0
                more.layer?.zPosition = 0
                NSCursor.pop()
                window.enableCursorRects()
                if commit, target != source, version == vault.revision {
                    var accounts = vault.accounts
                    let moved = accounts.remove(at: source)
                    accounts.insert(moved, at: target)
                    save(accounts)
                }
                needsLayout = true
                layoutSubtreeIfNeeded()
                window.invalidateCursorRects(for: list)
            }
        }
        while revision == version && vault.revision == version && self.window === window && !isHidden {
            let until = scrollStep == 0 ? Date.distantFuture : Date(timeIntervalSinceNow: 1.0 / 30)
            if let next = NSApp.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
                until: until, inMode: .eventTracking, dequeue: true)
            {
                if next.type == .keyDown {
                    if next.keyCode == 53 { return }
                    continue
                }
                point = next.locationInWindow
                if next.type == .leftMouseUp {
                    let local = list.convert(point, from: nil)
                    if card.moving {
                        commit = scroll.bounds.contains(scroll.convert(point, from: nil))
                    } else if card.frame.contains(local) && !more.frame.contains(local)
                        && paneDragThresholdReached(point.x - start.x, point.y - start.y, 1) == 0
                    {
                        copyCode(card)
                    }
                    return
                }
                if !card.moving {
                    guard paneDragThresholdReached(point.x - start.x, point.y - start.y, 1) != 0 else { continue }
                    card.moving = true
                    card.layer?.zPosition = 1
                    more.layer?.zPosition = 2
                    window.disableCursorRects()
                    NSCursor.closedHand.push()
                }
            }
            guard revision == version, vault.revision == version, self.window === window else { return }
            let clip = scroll.contentView
            let mouse = scroll.convert(point, from: nil)
            let limit = max(0, list.bounds.height - clip.bounds.height)
            scrollStep = mouse.y < 20 ? -8 : mouse.y > scroll.bounds.height - 20 ? 8 : 0
            if scrollStep != 0 {
                let y = min(limit, max(0, clip.bounds.minY + scrollStep))
                if y == clip.bounds.minY {
                    scrollStep = 0
                } else {
                    clip.scroll(to: NSPoint(x: 0, y: y))
                    scroll.reflectScrolledClipView(clip)
                }
            }
            let y = min(max(0, list.convert(point, from: nil).y - grab), CGFloat(rows.count - 1) * stride)
            position(source, y: y)
            let nextIndex = Int((y / stride).rounded())
            guard nextIndex != target else { continue }
            target = nextIndex
            for i in rows.indices where i != source {
                let shift = (i > source && i <= target) ? -1 : (i < source && i >= target) ? 1 : 0
                position(i, y: CGFloat(i + shift) * stride, animate: true)
            }
        }
    }

    override func refresh() {
        guard !isHidden else { return }
        let now = UInt64(max(0, Date().timeIntervalSince1970))
        if revision != vault.revision {
            revision = vault.revision
            tick = 0
            copied = nil
            list.subviews = []
            rows = []
            emptyActions = []
            if vault.accounts.isEmpty && !vault.locked {
                for (name, glyph, selector) in [
                    (XText("导入二维码图片", "Import QR image"), "qrcode.viewfinder", #selector(importImage)),
                    (XText("粘贴 OTP 链接", "Paste OTP link"), "link", #selector(importLink)),
                    (XText("手动输入", "Enter manually"), "keyboard", #selector(manual)),
                ] {
                    let button = ImportButton(title: name, target: self, action: selector)
                    button.theme = theme
                    button.image = NSImage(systemSymbolName: glyph, accessibilityDescription: nil)
                    button.setAccessibilityLabel(name)
                    button.isBordered = false
                    button.focusRingType = .none
                    list.addSubview(button)
                    emptyActions.append(button)
                }
            }
            for (index, account) in vault.accounts.enumerated() {
                let button = CodeButton(title: account.name, target: self, action: #selector(copyCode(_:)))
                button.theme = theme
                button.panel = self
                button.movable = vault.accounts.count > 1
                button.wantsLayer = true
                button.isBordered = false
                button.focusRingType = .none
                button.tag = index
                let gesture =
                    button.movable
                    ? XText("点击复制，拖动排序", "Click to copy, drag to reorder") : XText("点击复制", "Click to copy")
                button.toolTip = gesture + " · " + account.name
                button.setAccessibilityLabel(button.toolTip)
                let more = CircularIconButton()
                more.wantsLayer = true
                more.tag = index
                more.isBordered = false
                more.imagePosition = .imageOnly
                more.target = self
                more.action = #selector(options(_:))
                icon(more, "ellipsis", XText("更多操作", "More actions"))
                more.addTrackingArea(
                    NSTrackingArea(
                        rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: more,
                        userInfo: nil))
                list.addSubview(button)
                list.addSubview(more)
                rows.append((button, more))
            }
            needsLayout = true
            xRevealContent(list, 0.15)
        }
        if tick == now { return }
        status.textColor = error.isEmpty ? theme.foreground.withAlphaComponent(0.75) : .systemRed
        status.stringValue =
            !error.isEmpty
            ? error
            : vault.locked
                ? XText("钥匙串不可用，点 + 重试", "Keychain unavailable. Retry with +")
                : rows.isEmpty
                    ? XText("添加动态口令", "Add an account")
                    : rows.count > 1
                        ? XText("点击复制，拖动排序", "Click to copy, drag to reorder")
                        : XText("点击口令即可复制", "Click a code to copy")
        status.toolTip = status.stringValue
        tick = now
        for (button, _) in rows {
            let account = vault.accounts[button.tag]
            guard let code = account.code(at: now) else { continue }
            let middle = code.count / 2
            button.value = String(code.prefix(middle)) + " " + String(code.dropFirst(middle))
            let left = account.period - now % account.period
            button.note =
                copied == button.tag && copiedUntil > Date()
                ? XText("已复制", "Copied")
                : account.counter == nil ? left > 99 ? String((left + 59) / 60) + "m" : String(left) : "HOTP"
            button.progress = account.counter == nil ? Double(left) / Double(account.period) : 0
            button.needsDisplay = true
        }
    }
    @objc private func copyCode(_ sender: NSButton) {
        guard revision == vault.revision, vault.accounts.indices.contains(sender.tag),
            let code = vault.accounts[sender.tag].code(at: UInt64(Date().timeIntervalSince1970))
        else {
            refresh()
            return
        }
        #if SETTINGS
            let board = NSPasteboard(name: .init("xst-otp-test-" + String(getpid())))
        #else
            let board = NSPasteboard.general
        #endif
        let item = NSPasteboardItem()
        item.setString(code, forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.clearContents()
        guard board.writeObjects([item]) else { return }
        copied = sender.tag
        copiedUntil = Date().addingTimeInterval(1.4)
        tick = 0
        refresh()
        xRevealContent(sender, 0.12)
    }
    private func save(_ accounts: [OTPAccount]) {
        error = vault.save(accounts) ? "" : XText("钥匙串保存失败", "Could not save to Keychain")
        refresh()
    }
    override func primary() {
        if vault.locked {
            vault.reload()
            refresh()
            return
        }
        let menu = NSMenu()
        xStyleMenu(menu)
        menu.command(XText("导入二维码图片…", "Import QR image…"), #selector(importImage), target: self)
        menu.command(XText("粘贴 OTP 链接", "Paste OTP link"), #selector(importLink), target: self)
        menu.command(XText("手动输入…", "Enter manually…"), #selector(manual), target: self)
        menu.popUp(positioning: nil, at: NSPoint(x: action.frame.minX, y: 36), in: self)
    }
    @objc private func manual() { edit(nil, index: nil) }
    @objc private func importLink() {
        guard let uri = NSPasteboard.general.string(forType: .string), let a = OTPAccount.link(uri) else {
            error = XText("请先复制有效的 otpauth:// 链接", "Copy a valid otpauth:// link first")
            refresh()
            return
        }
        edit(a, index: nil)
    }
    @objc private func importImage() {
        guard let window else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image]
        picker.allowsMultipleSelection = false
        picker.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let self, let url = picker.url else { return }
            guard let a = OTPAccount.image(url) else {
                self.error = XText("请选择仅含一个 OTP 二维码的图片", "Select an image with one OTP QR code")
                self.refresh()
                return
            }
            self.edit(a, index: nil)
        }
    }
    @objc private func options(_ button: NSButton) {
        guard revision == vault.revision, vault.accounts.indices.contains(button.tag) else {
            refresh()
            return
        }
        let menu = NSMenu()
        xStyleMenu(menu)
        if vault.accounts[button.tag].counter != nil {
            menu.command(XText("下一码", "Next code"), #selector(advance(_:)), target: self)
        }
        menu.command(XText("编辑…", "Edit…"), #selector(change(_:)), target: self)
        menu.command(XText("删除…", "Delete…"), #selector(remove(_:)), target: self)
        for item in menu.items {
            item.tag = button.tag
            item.representedObject = revision
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 28), in: button)
    }
    @objc private func change(_ sender: NSMenuItem) {
        guard sender.representedObject as? Int == vault.revision else { return }
        edit(vault.accounts[sender.tag], index: sender.tag)
    }
    @objc private func advance(_ sender: NSMenuItem) {
        guard sender.representedObject as? Int == vault.revision else { return }
        var all = vault.accounts
        guard let counter = all[sender.tag].counter, counter < UInt64.max else { return }
        all[sender.tag].counter = counter + 1
        save(all)
    }
    @objc private func remove(_ sender: NSMenuItem) {
        guard sender.representedObject as? Int == vault.revision, let window else { return }
        let confirm = GlassDialog(XText("删除动态口令？", "Delete OTP?"), detail: vault.accounts[sender.tag].name)
        confirm.addButton(withTitle: XText("取消", "Cancel"))
        confirm.addButton(withTitle: XText("删除", "Delete")).hasDestructiveAction = true
        confirm.present(on: window) { [weak self] response in
            guard let self, response == .alertSecondButtonReturn,
                sender.representedObject as? Int == self.vault.revision
            else { return }
            var all = self.vault.accounts
            all.remove(at: sender.tag)
            self.save(all)
        }
    }

    @objc private func changed() { editor?.buttons.first?.isEnabled = draft?() != nil }
    func controlTextDidChange(_ obj: Notification) { changed() }
    func edit(_ account: OTPAccount?, index: Int?) {
        guard let window, editor == nil else { return }
        error = ""
        let version = vault.revision
        let dialog = GlassDialog(index == nil ? XText("添加动态口令", "Add OTP") : XText("编辑动态口令", "Edit OTP"))
        editor = dialog
        dialog.addButton(withTitle: XText("保存", "Save"))
        dialog.addButton(withTitle: XText("取消", "Cancel"))
        let form = NSView(frame: NSMakeRect(0, 0, 360, 280))
        func row(_ title: String, _ i: Int, _ field: NSView) -> NSTextField {
            let label = NSTextField(labelWithString: title)
            let y = CGFloat(5 - i) * 40 + 40
            field.frame = NSMakeRect(104, y, 256, settingsFieldHeight)
            let labelHeight = ceil(label.intrinsicContentSize.height)
            label.frame = NSMakeRect(0, field.frame.midY - labelHeight / 2, 100, labelHeight)
            field.setAccessibilityLabel(title)
            form.addSubview(label)
            form.addSubview(field)
            return label
        }
        func choice(_ title: String, _ i: Int, _ items: [String], _ selected: String) -> NSPopUpButton {
            let picker = NSPopUpButton()
            picker.controlSize = .large
            picker.addItems(withTitles: items)
            picker.selectItem(withTitle: selected)
            picker.target = self
            picker.action = #selector(changed)
            _ = row(title, i, picker)
            return picker
        }
        let name = XSTCapsuleField.field(withText: account?.name ?? "", textOffsetY: 0.5, editorOffsetY: 0)
        _ = row(XText("账号名称", "Account"), 0, name)
        let key = NSSecureTextField()
        key.isBordered = false
        key.isBezeled = false
        key.focusRingType = .none
        key.drawsBackground = false
        key.placeholderString =
            account == nil ? XText("Base32 密钥", "Base32 secret") : XText("留空保留密钥", "Leave blank to keep")
        key.setAccessibilityLabel(XText("密钥", "Secret"))
        let well = NSBox()
        well.boxType = .custom
        well.titlePosition = .noTitle
        well.borderWidth = 0
        well.contentViewMargins = .zero
        well.cornerRadius = 16
        _ = row(XText("密钥", "Secret"), 1, well)
        let keyHeight = key.intrinsicContentSize.height
        key.frame = NSMakeRect(10, (well.bounds.height - keyHeight) / 2, well.bounds.width - 20, keyHeight)
        well.contentView?.addSubview(key)
        let kind = choice(XText("类型", "Type"), 2, ["TOTP", "HOTP"], account?.counter == nil ? "TOTP" : "HOTP")
        let algorithm = choice(XText("算法", "Algorithm"), 3, ["SHA1", "SHA256", "SHA512"], account?.algorithm ?? "SHA1")
        let digits = choice(XText("位数", "Digits"), 4, ["6", "7", "8"], String(account?.digits ?? 6))
        let period = XSTCapsuleField.field(
            withText: String(account?.counter ?? account?.period ?? 30), textOffsetY: 0.5, editorOffsetY: 0)
        let caption = row("", 5, period)
        let message = NSTextField(wrappingLabelWithString: "")
        message.textColor = .systemRed
        message.font = xInterfaceFont(11, .regular)
        message.frame = NSMakeRect(0, 0, 360, 34)
        form.addSubview(message)
        for input in [name, key, period] { input.delegate = self }
        var counterBased = account?.counter != nil
        draft = {
            let hotp = kind.indexOfSelectedItem == 1
            if hotp != counterBased {
                period.stringValue = hotp ? "0" : "30"
                counterBased = hotp
            }
            caption.stringValue = hotp ? XText("计数器", "Counter") : XText("周期（秒）", "Period (s)")
            period.setAccessibilityLabel(caption.stringValue)
            let label = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let secret = key.stringValue.isEmpty ? account?.secret ?? "" : key.stringValue
            message.stringValue = ""
            guard let n = UInt64(period.stringValue), hotp || (1...86400).contains(n) else {
                message.stringValue =
                    hotp
                    ? XText("请输入非负整数", "Enter a non-negative counter")
                    : XText("周期应为 1 至 86400 秒", "Use 1–86400 seconds")
                return nil
            }
            guard !label.isEmpty, label.utf8.count <= 256, !secret.isEmpty else { return nil }
            let result = OTPAccount(
                name: label, secret: secret, algorithm: algorithm.titleOfSelectedItem ?? "",
                digits: UInt32(digits.indexOfSelectedItem + 6), period: hotp ? 30 : n, counter: hotp ? n : nil)
            guard result.code(at: 0) != nil else {
                message.stringValue = XText("请检查 Base32 密钥", "Check the Base32 secret")
                return nil
            }
            return result
        }
        dialog.accessoryView = form
        changed()
        dialog.present(on: window, focus: name) { [weak self] response in
            defer {
                key.stringValue = ""
                self?.draft = nil
                self?.editor = nil
            }
            guard let self, response == .alertFirstButtonReturn, let value = self.draft?() else { return }
            guard version == self.vault.revision else {
                self.error = XText("账号已变更，请重新打开", "Accounts changed. Reopen editor.")
                self.refresh()
                return
            }
            var all = self.vault.accounts
            if let index { all[index] = value } else { all.append(value) }
            self.save(all)
        }
    }
}
