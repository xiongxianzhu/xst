import AppKit

// The server summary is one keyboard and pointer target. The trailing menu is separate.
class HostButton: NSButton {
    private var _hover: Bool = false
    private var _pointerArea: NSTrackingArea!
    var endpoint: String!
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if _pointerArea == nil {
            _pointerArea = NSTrackingArea(
                rect: NSZeroRect,
                options: [
                    NSTrackingArea.Options.activeInKeyWindow, NSTrackingArea.Options.mouseEnteredAndExited,
                    NSTrackingArea.Options.inVisibleRect,
                ], owner: self, userInfo: nil)
            self.addTrackingArea(_pointerArea)
        }
    }
    override func mouseEntered(with event: NSEvent) {
        _hover = true
        self.needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        _hover = false
        self.needsDisplay = true
    }
    override var acceptsFirstResponder: Bool {
        return true
    }
    override func becomeFirstResponder() -> Bool {
        self.needsDisplay = true
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
        self.needsDisplay = true
        return super.resignFirstResponder()
    }
    override var isFlipped: Bool {
        return true
    }
    override func draw(_ dirty: NSRect) {
        let focused: Bool = self.window?.isKeyWindow == true && self.window?.firstResponder == self
        let add: Bool = (self.endpoint == nil) && (self.image == nil)
        let alpha: CGFloat = self.isHighlighted ? 0.19 : focused ? 0.15 : _hover ? (add ? 0.12 : 0.075) : add ? 0.08 : 0
        if alpha != 0 {
            NSColor.labelColor.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect: self.bounds, xRadius: 8, yRadius: 8).fill()
        }
        let mid: CGFloat = NSMidY(self.bounds)
        if let image {
            let symbol = image.withSymbolConfiguration(.init(paletteColors: [.labelColor])) ?? image
            let factor: CGFloat = CGFloat(18 / max(1, max(symbol.size.width, symbol.size.height)))
            let size: NSSize = NSMakeSize(symbol.size.width * factor, symbol.size.height * factor)
            symbol.draw(
                in: NSMakeRect(18 - size.width / 2, mid - size.height / 2, size.width, size.height), from: NSZeroRect,
                operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        if title.isEmpty {
            return
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = NSLineBreakMode.byTruncatingTail
        style.alignment = add ? NSTextAlignment.center : NSTextAlignment.left
        let left: CGFloat = add ? 6 : 40
        let width: CGFloat = CGFloat(max(0, NSWidth(self.bounds) - left - 6))
        let detail: Bool = endpoint?.isEmpty == false && endpoint != title
        let font = xInterfaceFont(add ? 13 : 14, add ? NSFont.Weight.regular : NSFont.Weight.semibold)
        self.title.draw(
            in: NSMakeRect(left, mid - (detail ? 20 : 10), width, 21),
            withAttributes: [
                NSAttributedString.Key.font: font, NSAttributedString.Key.foregroundColor: NSColor.labelColor,
                NSAttributedString.Key.paragraphStyle: style,
            ])
        if detail {
            self.endpoint.draw(
                in: NSMakeRect(left, mid + 2, width, 18),
                withAttributes: [
                    NSAttributedString.Key.font: xInterfaceFont(12, NSFont.Weight.regular),
                    NSAttributedString.Key.foregroundColor: NSColor.labelColor.withAlphaComponent(0.76),
                    NSAttributedString.Key.paragraphStyle: style,
                ])
        }
    }
}
class RemoteHostsView: NSStackView {
    required init?(coder: NSCoder) { nil }
    private var _config: Config!
    private var _list: NSStackView!
    private var _profiles: [Profile] = []
    private var _editor: GlassDialog?
    private var _original: Profile?
    private var _fields: [String: NSTextField]!
    private var _editorID: String!
    private var _validation: NSTextField!
    private var _credentialLabel: NSTextField!
    private var _storageNote: NSTextField!
    private var _method: NSPopUpButton!
    private var _chooseKey: NSButton!
    private var _passwordWell: NSBox!
    private var _password: NSSecureTextField!
    private var _addButton: NSButton!
    private var _hostButtons: [NSButton] = []
    var addButton: NSButton! {
        return self._addButton
    }
    var hostButtons: [NSButton]! {
        return self._hostButtons
    }
    var connect: ((String?) -> Void)!
    init(config: Config) {
        super.init(frame: NSZeroRect)
        _config = config
        self.orientation = .vertical
        self.alignment = NSLayoutConstraint.Attribute.leading
        self.spacing = 8
        _addButton = HostButton(title: XText("添加主机", "Add Host"), target: self, action: #selector(add(_:)))
        _addButton.isBordered = false
        _addButton.focusRingType = .none
        _addButton.font = xInterfaceFont(13, NSFont.Weight.regular)
        _addButton.heightAnchor.constraint(equalToConstant: 32).isActive = true
        _addButton.widthAnchor.constraint(
            equalToConstant: ceil(
                _addButton.title.size(withAttributes: [
                    NSAttributedString.Key.font: _addButton.font ?? xInterfaceFont(13, .regular)
                ]).width) + 28
        ).isActive = true
        self.addArrangedSubview(_addButton)
        _list = NSStackView()
        _list.orientation = .vertical
        _list.alignment = NSLayoutConstraint.Attribute.leading
        _list.spacing = 8
        self.addArrangedSubview(_list)
        _list.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
    }
    @objc func showActions(_ sender: NSButton!) {
        sender.menu?.popUp(positioning: nil, at: NSMakePoint(0, NSMaxY(sender.bounds)), in: sender)
    }
    func actionsForProfile(_ profile: Profile) -> NSButton {
        let more: NSButton! = HostButton(
            image: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil) ?? NSImage(), target: self,
            action: #selector(showActions(_:)))
        more.isBordered = false
        more.focusRingType = .none
        more.toolTip = XText("更多操作", "More Actions")
        more.setAccessibilityLabel(
            String(format: XText("更多操作 %@", "More actions for %@"), profile["name"] as? String ?? ""))
        more.widthAnchor.constraint(equalToConstant: 36).isActive = true
        more.heightAnchor.constraint(equalToConstant: 36).isActive = true
        let menu = NSMenu()
        xStyleMenu(menu)
        menu.addItem(withTitle: XText("编辑", "Edit"), action: #selector(edit(_:)), keyEquivalent: "")
        menu.addItem(withTitle: XText("删除", "Delete"), action: #selector(remove(_:)), keyEquivalent: "")
        for item in menu.items {
            item.target = self
            item.identifier = (profile["id"] as? String).map { .init($0) }
        }
        more.menu = menu
        return more
    }
    func refresh() -> Bool {
        let profiles = _config.values["remoteHosts"] as? [Profile] ?? []
        if (_profiles as NSArray).isEqual(to: profiles) {
            return false
        }
        _profiles = profiles
        for row in _list.arrangedSubviews {
            _list.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        var buttons = [NSButton]()
        for p in profiles {
            guard let title = p["name"] as? String, let id = p["id"] as? String else { continue }
            var address = sshDestination(p)
            if let port = p["port"] as? Int, port != 0 { address += " · " + String(port) }
            let open = HostButton(title: title, target: self, action: #selector(connect(_:)))
            open.identifier = .init(id)
            open.endpoint = address
            open.image = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)
            open.imagePosition = .imageLeading
            open.isBordered = false
            open.focusRingType = .none
            open.toolTip = address
            open.setAccessibilityLabel(String(format: XText("连接 %@", "Connect to %@"), title))
            open.setAccessibilityHelp(address)
            open.setContentCompressionResistancePriority(NSLayoutConstraint.Priority.defaultLow, for: .horizontal)
            open.setContentHuggingPriority(NSLayoutConstraint.Priority.defaultLow, for: .horizontal)
            let row = NSStackView(views: [open, self.actionsForProfile(p)])
            row.distribution = .fill
            row.spacing = 8
            row.alignment = NSLayoutConstraint.Attribute.centerY
            _list.addArrangedSubview(row)
            open.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -44).isActive = true
            open.heightAnchor.constraint(equalToConstant: address == title ? 36 : 56).isActive = true
            row.widthAnchor.constraint(equalTo: _list.widthAnchor).isActive = true
            buttons.append(open)
        }
        _list.isHidden = (buttons.count == 0)
        _hostButtons = buttons
        return true
    }
    private func profile(_ id: NSUserInterfaceItemIdentifier?) -> Profile? {
        guard let id else { return nil }
        return (_config.values["remoteHosts"] as? [Profile])?.first { $0["id"] as? String == id.rawValue }
    }
    @objc func connect(_ button: NSButton) {
        if let id = button.identifier { connect?(id.rawValue) }
    }
    @objc func add(_ sender: Any?) { editProfile(nil) }
    @objc func edit(_ sender: NSMenuItem) {
        if let entry = profile(sender.identifier) { editProfile(entry) }
    }
    func showError(_ error: String) {
        guard let window else { return }
        let alert = GlassDialog(XText("无法保存远程主机", "Could not save remote hosts"), detail: error)
        alert.addButton(withTitle: XText("好", "OK"))
        alert.present(on: window)
    }
    func persist(_ entry: Profile?, replacing original: Profile?, password: String?) {
        _config.reload()
        if let error = _config.errorMessage { return showError(error) }
        var all = _config.values["remoteHosts"] as? [Profile] ?? []
        var index = all.endIndex
        if let original {
            guard let pos = all.firstIndex(where: { ($0 as NSDictionary).isEqual(to: original) }) else {
                return showError(
                    XText("此主机配置已更改或移除。请重新打开编辑。", "This host has changed or was removed. Reopen it to edit."))
            }
            index = pos
        }
        var profile = entry
        // Keep the old keychain item until the updated reference is on disk.
        if let password, !password.isEmpty, var updated = profile {
            updated["passwordRef"] = UUID().uuidString
            guard xStoreSSHPassword(updated, password) else {
                return showError(
                    XText("无法将密码保存到钥匙串，请检查钥匙串访问权限。", "Could not save the password. Check Keychain access."))
            }
            profile = updated
        }
        if let profile {
            if index == all.endIndex { all.append(profile) } else { all[index] = profile }
        } else if index < all.endIndex {
            all.remove(at: index)
        }
        _config.setValueAt(["remoteHosts"], value: all)
        guard _config.errorMessage == nil, (_config.values["remoteHosts"] as? NSArray)?.isEqual(to: all) == true else {
            if password?.isEmpty == false, let profile { xDeleteSSHPassword(profile) }
            return showError(_config.errorMessage ?? XText("主机配置未保存。", "Host settings were not saved."))
        }
        if let original, let old = sshPasswordAccount(original), old != profile.flatMap(sshPasswordAccount),
            !xDeleteSSHPassword(original), let window
        {
            let notice = GlassDialog(
                XText("主机配置已更新", "Host settings updated"),
                detail: XText("旧密码未能移除，请在钥匙串访问中清理。", "Remove the old password in Keychain Access."))
            notice.present(on: window)
        }
    }
    @objc func remove(_ sender: NSMenuItem) {
        guard let profile = profile(sender.identifier), let window else { return }
        let alert = GlassDialog(
            String(
                format: XText("移除已保存的主机“%@”？", "Remove saved host “%@”?"), profile["name"] as? String ?? ""))
        alert.addButton(withTitle: XText("取消", "Cancel"))
        alert.addButton(withTitle: XText("移除", "Remove")).hasDestructiveAction = true
        alert.present(on: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.persist(nil, replacing: profile, password: nil) }
        }
    }
    func editProfile(_ profile: Profile?) {
        guard _editor == nil, let window else { return }
        _original = profile
        _editorID = profile?["id"] as? String ?? UUID().uuidString
        let editor = GlassDialog(
            profile != nil ? XText("编辑远程主机", "Edit Remote Host") : XText("添加远程主机", "Add Remote Host"))
        _editor = editor
        editor.addButton(withTitle: XText("保存", "Save"))
        editor.addButton(withTitle: XText("取消", "Cancel"))
        let rows: [[String]] = [
            ["name", XText("名称", "Name"), XText("主机名称", "Display name")],
            ["host", XText("主机地址", "Host"), XText("主机地址或 SSH 别名", "Hostname or SSH alias")],
            ["user", XText("用户名", "User"), XText("使用 SSH 配置", "Use SSH configuration")],
            ["port", XText("端口", "Port"), XText("使用 SSH 配置", "Use SSH configuration")],
            ["method", XText("认证方式", "Authentication"), ""],
            ["identityFile", XText("私钥", "Identity file"), XText("使用 SSH 配置", "Use SSH configuration")],
        ]
        let height = settingsFieldHeight
        let gap: CGFloat = 8
        let footer: CGFloat = 56
        let formHeight: CGFloat = 4 + CGFloat(rows.count) * height + CGFloat(rows.count - 1) * gap + footer
        let form = NSView(frame: NSMakeRect(0, 0, 410, formHeight))
        var fields = [String: NSTextField]()
        for (i, row) in rows.enumerated() {
            let key = row[0]
            let caption = row[1]
            let y = footer + CGFloat(rows.count - 1 - i) * (height + gap)
            let input: NSRect = NSMakeRect(95, y, 314, height)
            let label = NSTextField(labelWithString: caption)
            let labelHeight: CGFloat = CGFloat(ceil(label.intrinsicContentSize.height))
            label.frame = NSMakeRect(0, NSMidY(input) - labelHeight / 2, 90, labelHeight)
            form.addSubview(label)
            if key == "method" {
                _method = NSPopUpButton(frame: input, pullsDown: false)
                _method.controlSize = NSControl.ControlSize.large
                _method.font = xInterfaceFont(13, NSFont.Weight.regular)
                _method.addItems(withTitles: [
                    XText("私钥 / SSH 配置", "Private key / SSH config"), XText("密码", "Password"),
                ])
                _method.selectItem(at: (profile?["passwordRef"] != nil) ? 1 : 0)
                _method.setAccessibilityLabel(caption)
                _method.target = self
                _method.action = #selector(changeMethod(_:))
                form.addSubview(_method)
                continue
            }
            let value = profile?[key]
            let text = (value as? Int).map { $0 == 0 ? "" : String($0) } ?? (value as? String ?? "")
            let field = XSTCapsuleField.field(withText: text)
            let identity: Bool = (key == "identityFile")
            field.frame = NSMakeRect(NSMinX(input), y, NSWidth(input) - (identity ? height + gap : 0), height)
            field.placeholderString = rows[Int(i)][2]
            field.delegate = self
            field.setAccessibilityLabel(caption)
            form.addSubview(field)
            fields[key] = field
            if identity {
                _credentialLabel = label
                let choose = NSButton(
                    image: NSImage(
                        systemSymbolName: "folder", accessibilityDescription: XText("选择私钥文件", "Choose identity file"))
                        ?? NSImage(), target: self, action: #selector(chooseIdentity(_:)))
                choose.controlSize = NSControl.ControlSize.large
                choose.frame = NSMakeRect(NSMaxX(input) - height, y, height, height)
                choose.toolTip = XText("选择私钥文件", "Choose identity file")
                _chooseKey = choose
                form.addSubview(choose)
                _passwordWell = NSBox(frame: input)
                _passwordWell.boxType = .custom
                _passwordWell.borderWidth = 0
                _passwordWell.titlePosition = .noTitle
                _passwordWell.cornerRadius = height / 2
                _passwordWell.contentViewMargins = NSZeroSize
                _passwordWell.fillColor = NSColor.labelColor.withAlphaComponent(0.08)
                _password = NSSecureTextField()
                _password.isBordered = false
                _password.isBezeled = false
                _password.drawsBackground = false
                _password.focusRingType = .none
                _password.font = xInterfaceFont(13, NSFont.Weight.regular)
                _password.delegate = self
                _password.setAccessibilityLabel(XText("主机密码", "Host password"))
                let h: CGFloat = _password.intrinsicContentSize.height
                _password.frame = NSMakeRect(10, (height - h) / 2, NSWidth(input) - 20, h)
                _passwordWell.contentView?.addSubview(_password)
                form.addSubview(_passwordWell)
                _storageNote = NSTextField(
                    labelWithString: XText("填写的密码将保存在当前用户的钥匙串中。", "Entered passwords are saved in your login keychain.")
                )
                _storageNote.font = xInterfaceFont(11, NSFont.Weight.regular)
                _storageNote.textColor = NSColor.secondaryLabelColor
                _storageNote.frame = NSMakeRect(NSMinX(input), y - 22, NSWidth(input), 18)
                form.addSubview(_storageNote)
            }
        }
        _fields = fields
        _validation = NSTextField(wrappingLabelWithString: "")
        _validation.textColor = NSColor.systemRed
        _validation.font = xInterfaceFont(11, NSFont.Weight.regular)
        _validation.frame = NSMakeRect(0, 0, NSWidth(form.bounds), footer - 24)
        form.addSubview(_validation)
        editor.accessoryView = form
        self.changeMethod(nil)
        editor.present(on: window, focus: fields["name"]) { (response: NSApplication.ModalResponse) -> Void in
            let draft: Profile? = (response == NSApplication.ModalResponse.alertFirstButtonReturn) ? self.draft() : nil
            let password: String! = (draft?["passwordRef"] != nil) ? self._password.stringValue : nil
            self._password.stringValue = ""
            let original = self._original
            self._password = nil
            self._passwordWell = nil
            self._method = nil
            self._storageNote = nil
            self._chooseKey = nil
            self._credentialLabel = nil
            self._editor = nil
            self._fields = nil
            self._validation = nil
            self._original = nil
            self._editorID = nil
            if let draft {
                self.persist(draft, replacing: original, password: password)
            }
        }
    }
    @objc func changeMethod(_ sender: AnyObject!) {
        let password = _method.indexOfSelectedItem == 1
        _chooseKey.isHidden = password
        _fields?["identityFile"]?.isHidden = _chooseKey.isHidden
        _storageNote.isHidden = !password
        _passwordWell.isHidden = _storageNote.isHidden
        _credentialLabel.stringValue = password ? XText("密码", "Password") : XText("私钥", "Identity file")
        if !password {
            _password.stringValue = ""
        }
        _editor?.buttons.first?.isEnabled = self.draft() != nil
        if sender != nil {
            _editor?.makeFirstResponder(password ? _password : _fields["identityFile"])
        }
    }
    func draft() -> Profile? {
        var draft = _original ?? [:]
        draft["id"] = _editorID
        for (key, field) in _fields {
            let value =
                key == "identityFile"
                ? field.stringValue : field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            draft[key] = nil
            if value.isEmpty { continue }
            if key == "port" {
                guard value.utf8.allSatisfy({ (48...57).contains($0) }), let port = UInt16(value) else {
                    _validation.stringValue = XText("端口应为 0 到 65535 之间的整数。", "Port must be an integer from 0 to 65535.")
                    return nil
                }
                if port > 0 { draft[key] = Int(port) }
            } else {
                draft[key] = value
            }
        }
        if _method.indexOfSelectedItem == 1 {
            draft["identityFile"] = nil
            let old = _original.flatMap(sshPasswordAccount)
            let reuse = old != nil && old == sshPasswordAccount(draft)
            draft["passwordRef"] = reuse ? _original?["passwordRef"] : "prompt"
            _password.placeholderString =
                reuse
                ? XText("留空保留已保存的密码", "Leave blank to keep the saved password")
                : XText("留空则在连接时输入", "Leave blank to enter when connecting")
            let secret = _password.stringValue
            if secret.utf8.count > 1022 || secret.utf8.contains(0) || secret.rangeOfCharacter(from: .newlines) != nil {
                _validation.stringValue = XText(
                    "密码不得含换行或空字符，最长 1022 字节。", "Use up to 1022 bytes without line breaks or null characters.")
                return nil
            }
        } else {
            draft["passwordRef"] = nil
        }
        if _original == nil, _fields["name"]?.stringValue.isEmpty == true, _fields["host"]?.stringValue.isEmpty == true
        {
            _validation.stringValue = ""
            return nil
        }
        let invalid = xRemoteHostError(draft)
        _validation.stringValue = invalid ?? ""
        return invalid == nil ? draft : nil
    }
    func controlTextDidBeginEditing(_ note: Notification) {
        if note.object as? NSSecureTextField === _password {
            _passwordWell.fillColor = NSColor.textBackgroundColor
        }
    }
    func controlTextDidEndEditing(_ note: Notification) {
        if note.object as? NSSecureTextField === _password {
            _passwordWell.fillColor = NSColor.labelColor.withAlphaComponent(0.08)
        }
    }
    func controlTextDidChange(_ note: Notification) {
        _editor?.buttons.first?.isEnabled = self.draft() != nil
    }
    @objc func chooseIdentity(_ sender: AnyObject!) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.canChooseFiles = true
        picker.showsHiddenFiles = true
        guard let editor = _editor else { return }
        picker.beginSheetModal(for: editor) { (response: NSApplication.ModalResponse) -> Void in
            if response != .OK {
                return
            }
            self._fields?["identityFile"]?.stringValue = picker.url?.path ?? ""
            self._editor?.buttons.first?.isEnabled = self.draft() != nil
        }
    }
}
// MARK: -
extension RemoteHostsView: NSTextFieldDelegate {
}
