import AppKit
import CFNetwork
import CoreImage
import CoreText
import Synchronization
import UniformTypeIdentifiers
import XstPlatform

typealias XSettingsUpdateReply = SettingsProcess.Reply
private let release = Mutex<(tag: String?, assets: Bool)>((nil, false))
private var releaseTag: String? {
    get { release.withLock { $0.tag } }
    set { release.withLock { $0.tag = newValue } }
}
private var releaseHasAssets: Bool {
    get { release.withLock { $0.assets } }
    set { release.withLock { $0.assets = newValue } }
}
let armUpdateHash = String(repeating: "a", count: 64)
let intelUpdateHash = String(repeating: "b", count: 64)
@MainActor var hasMeslo = false
// AppKit integration checks run with a private configuration directory.
@MainActor func check(_ ok: Bool, _ reason: String!) {
    if !ok {
        print("FAIL", reason ?? "", "active", NSApp.isActive, "key", String(describing: NSApp.keyWindow))
        exit(1)
    }
}
@MainActor func waitFor(_ timeout: TimeInterval, _ condition: (() -> Bool)!) -> Bool {
    let limit: Date! = Date(timeIntervalSinceNow: timeout)
    repeat {
        if condition() {
            return true
        }
        autoreleasepool { () -> Void in
            let tick: Date! = Date(timeIntervalSinceNow: 0.03)
            let event: NSEvent! = NSApp.nextEvent(
                matching: NSEvent.EventTypeMask.any, until: tick, inMode: RunLoop.Mode.default, dequeue: true)
            if let event {
                NSApp.sendEvent(event)
            }
            NSApp.updateWindows()
        }
    } while limit.timeIntervalSinceNow > 0
    return condition()
}
@MainActor func pump(_ seconds: CDouble) {
    _ = waitFor(seconds) { () -> Bool in
        return false
    }
}
@MainActor func readFile(_ path: String!) -> String? {
    try? String(contentsOfFile: path, encoding: .utf8)
}
@MainActor private func writeFile(_ text: String, _ url: URL, _ atomic: Bool = true) -> Bool {
    do {
        try text.write(to: url, atomically: atomic, encoding: .utf8)
        return true
    } catch {
        print(error)
        return false
    }
}
@MainActor func committed(_ t: Terminal!, _ text: String!) {
    t.insertText(text as String, replacementRange: NSMakeRange(NSNotFound, 0))
}
@MainActor func returnKey(_ t: Terminal!) {
    t.doCommand(by: NSSelectorFromString("insertNewline:"))
}
@MainActor func updateTests() {
    let config: URLSessionConfiguration! = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ReleaseFixture.self]
    let network: URLSession! = URLSession(configuration: config)
    for test in [
        ["", "", "尚未配置更新源"], ["example/xst", "v0.1.0", "当前已是最新版本"], ["example/xst", "0.2.0", "发现新版本 v0.2.0"],
        ["example/xst", "offline", "无法检查更新"], ["example/xst", "legacy", "当前已是最新版本"],
        ["example/xst", "404", "未找到公开的稳定发布版"],
    ] {
        releaseTag = (test[1] == "offline") ? nil : test[1]
        let u = UpdateProbe(repository: test[0], version: "0.1.0", session: network)
        u.check()
        check(
            waitFor(2) { () -> Bool in
                return u.result != nil
            } && (u.result == test[2]), test[2])
        if releaseTag == "0.2.0" {
            check((u.releasePage.absoluteString == "https://github.com/example/xst/releases/tag/v0.2.0"), "稳定版下载页")
        }
    }
    let key = updateStatePrefix + "example/xst"
    let arch = updateArchitecture == "arm64" ? "arm64" : "amd64"
    let image = "xst-0.2.0-macos-\(arch).dmg"
    let legacyImage = "xst-0.2.0-\(updateArchitecture).dmg"
    let other = arch == "arm64" ? "amd64" : "arm64"
    check(validUpdateFile(legacyImage, version: "0.2.0"), "仍接受旧版镜像名称")
    for invalid in [
        "xst-0.2.0-macos-\(other).dmg", "xst-0.2.0-macos-x86_64.dmg", "../" + image, image + ".zip",
        "xst-0.2.1-macos-\(arch).dmg",
    ] {
        check(!validUpdateFile(invalid, version: "0.2.0"), "拒绝错误架构、路径、扩展名与版本")
    }
    let expectedHash = updateArchitecture == "arm64" ? armUpdateHash : intelUpdateHash
    let defaults: UserDefaults! = UserDefaults.standard
    let previous = defaults.object(forKey: key)
    defaults.removeObject(forKey: key)
    releaseTag = "0.2.0"
    releaseHasAssets = true
    let autoProbe = UpdateProbe(repository: "example/xst", version: "0.1.0", session: network)
    autoProbe.startMonitoring()
    check(
        waitFor(8) { () -> Bool in
            return (autoProbe.availableTag == "v0.2.0")
        } && (autoProbe.result == nil), "启动后静默检查，仅显示新版入口")
    autoProbe.stopMonitoring()
    var state = defaults.dictionary(forKey: key) ?? [:]
    check(((state["next"] as? Date)?.timeIntervalSinceNow ?? 0) > 86390, "成功后 24 小时再查")
    check(state["file"] as? String == image, "下载沿用清单中当前架构的镜像名")
    check(state["sha256"] as? String == expectedHash, "更新识别当前架构的安装包校验值")
    state["ignored"] = "v0.2.0"
    defaults.set(state, forKey: key)
    autoProbe.startMonitoring()
    check((autoProbe.availableTag == nil), "重启后保留忽略版本")
    releaseHasAssets = false
    autoProbe.check()
    check(
        waitFor(2) { () -> Bool in
            return (autoProbe.result == "发现新版本 v0.2.0")
        }, "手动检查不受间隔与忽略限制")
    check(defaults.dictionary(forKey: key)?["file"] == nil, "清单缺失时清除旧文件名")
    check((defaults.dictionary(forKey: key)?["sha256"] == nil), "更新清单缺失对应安装包时清除旧校验值")
    autoProbe.stopMonitoring()
    if let previous {
        defaults.set(previous, forKey: key)
    } else {
        defaults.removeObject(forKey: key)
    }
    network.finishTasksAndInvalidate()
}
@MainActor func capsuleAlignmentTest() {
    for value in ["开发机", "192.0.2.21", "root", "22", "", "#3388FF"] {
        let field: NSTextField = XSTCapsuleField.field(withText: value)
        field.placeholderString = "使用 SSH 配置"
        var height: CGFloat = 24
        while height <= 32 {
            defer {
                height += 4
            }
            field.frame = NSMakeRect(0, 0, 280, height)
            let text: NSRect = field.cell!.drawingRect(forBounds: field.bounds)
            check(
                NSHeight(text) == field.intrinsicContentSize.height && abs(NSMidY(text) - NSMidY(field.bounds)) <= 0.5,
                "胶囊输入框按原生单行高度居中显示中文、地址、数字和占位提示")
        }
    }
}
@MainActor func sftpWindowTest(_ dir: URL) {
    let config = Config(directory: dir.appendingPathComponent("sftp-window"))
    let browser = SFTPBrowser(
        config: config, name: "开发机", host: "dev@example.test", port: 2222, identityFile: nil, controlPath: "unused")
    guard let window = browser.window, let root = window.contentView else { fatalError("未创建 SFTP 窗口") }
    // Display the real AppKit views without opening an SSH session.
    defer {
        window.close()
        xSetLanguage("zh-Hans")
    }
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    let controls = views(root)
    guard let table = controls.compactMap({ $0 as? NSTableView }).first,
        let path = controls.compactMap({ $0 as? XSTCapsuleField }).first,
        let bar = controls.compactMap({ $0 as? NSProgressIndicator }).first
    else { fatalError("缺少 SFTP 控件") }
    let buttons = controls.compactMap { $0 as? NSButton }.filter { $0.target === browser }
    check(
        buttons.count == 8 && buttons.allSatisfy { !$0.isBordered && $0.focusRingType == .none && $0.image != nil },
        "导航和文件操作无边框且有图标")
    check(
        SFTPBrowser.destination("data", from: "/") == "/data"
            && SFTPBrowser.destination("../data", from: "/srv") == "/srv/../data"
            && SFTPBrowser.destination("/etc", from: "/srv") == "/etc", "目录跳转保留符号链接语义，由远端解析")
    check(
        SFTPBrowser.destination("", from: "/") == nil && SFTPBrowser.destination("a\nb", from: "/") == nil, "拒绝空路径和多行输入"
    )
    let entries = [
        RemoteItem(name: "资料", kind: .directory, size: 0),
        RemoteItem(name: "archive.tar", kind: .file, size: UInt64.max),
        RemoteItem(name: "current", kind: .link, size: 0),
    ]
    browser.displayEntries(entries, directory: "/srv")
    table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    for dark in [true, false] {
        xSetLanguage(dark ? "zh-Hans" : "en")
        config.setValueAt(["appearance"], value: dark ? "dark" : "light")
        window.setContentSize(dark ? NSSize(width: 720, height: 494) : window.contentMinSize)
        browser.applyConfig()
        root.layoutSubtreeIfNeeded()
        pump(0.15)
        check(
            window.title.contains("开发机") && path.stringValue == "/srv" && browser.selection()?.name == "archive.tar",
            "切换主题与语言保留主机、路径和选中项")
        check(
            window.appearance?.name == (dark ? .darkAqua : .aqua)
                && path.textColor == xColor(config.colors()["foreground"] as? String), "路径和窗口跟随应用配色")
        check(browser.surface.backdrop.isHidden == window.isOpaque, "辅助功能实色回退")
        if #available(macOS 26, *) {
            check((browser.surface.backdrop as? NSGlassEffectView)?.style == .regular, "远程文件使用常规液态玻璃")
        } else {
            check(browser.surface.backdrop is NSVisualEffectView, "旧系统使用磨砂")
        }
        check(
            path.frame.height == 32 && path.frame.width > 350
                && buttons.allSatisfy {
                    NSContainsRect(root.bounds, $0.convert($0.bounds, to: root)) && !$0.isHiddenOrHasHiddenAncestor
                }, "窄窗口保留完整操作和可编辑路径")
        let row = table.view(atColumn: 0, row: 1, makeIfNecessary: true)!
        let values = views(row).compactMap { ($0 as? NSTextField)?.stringValue }
        check(
            values.contains("archive.tar") && values.contains(XText("文件", "File"))
                && values.contains(String(UInt64.max)), "文件行显示名称、类型和完整字节数")
        let navigation = buttons.filter {
            $0.action == #selector(SFTPBrowser.parent(_:)) || $0.action == #selector(SFTPBrowser.reload(_:))
        }
        check(navigation.count == 2, "路径左侧保留上层和刷新")
        for button in navigation {
            let frame = button.convert(button.bounds, to: root)
            check(
                frame.size == NSSize(width: 32, height: 32) && frame.midY == path.convert(path.bounds, to: root).midY,
                "导航按钮实际绘制区为 32 pt 正方形并与地址栏对齐")
            button.mouseExited(with: NSEvent())
            let rest = buttonSnapshot(button)
            button.mouseEntered(with: NSEvent())
            check(
                rest != nil && rest != buttonSnapshot(button) && frame == button.convert(button.bounds, to: root),
                "悬停时只显示圆形底色，不改变布局")
            button.mouseExited(with: NSEvent())
            check(rest == buttonSnapshot(button), "移开后清除导航背景")
        }
        let textRect = path.cell!.drawingRect(forBounds: path.bounds)
        check(abs(textRect.midY - path.bounds.midY) <= 0.5, "路径字形在胶囊内视觉居中")
        check(window.makeFirstResponder(path) && path.currentEditor() != nil, "键盘进入路径输入框")
        if let editor = path.currentEditor() as? NSTextView {
            let editorRect = path.convert(editor.bounds, from: editor)
            check(abs(editorRect.midY - textRect.midY) <= 0.5, "路径编辑时文字和光标不发生垂直跳动")
            editor.string = "/edited"
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            check(path.stringValue == "/srv" && window.firstResponder === table, "Esc 放弃路径编辑，焦点回到列表")
        }
    }
    browser.beginProgress("Uploading…")
    check(!bar.isHidden && bar.isIndeterminate, "传输开始显示不定进度")
    browser.endProgress()
    browser.displayEntries([], directory: "/")
    check(
        bar.isHidden && table.numberOfRows == 0
            && buttons.first(where: { $0.action == #selector(SFTPBrowser.parent(_:)) })?.isEnabled == false,
        "空根目录禁用上层并收起进度")
    let create = buttons.first { $0.action == #selector(SFTPBrowser.createDirectory(_:)) }
    create?.performClick(nil)
    let cancel = waitForSheetButton(window, "Cancel")
    guard let dialog = window.attachedSheet as? GlassDialog, let field = dialog.accessoryView as? XSTCapsuleField else {
        fatalError("新建目录使用胶囊输入框")
    }
    check(
        field.window === dialog && field.currentEditor() != nil && dialog.firstResponder === field.currentEditor(),
        "新建目录打开时在胶囊输入框中直接输入")
    checkLocalGlass(dialog, in: window)
    check(dialog.buttons.first?.isEnabled == false, "目录名为空时禁止创建")
    (field.currentEditor() as? NSTextView)?.insertText(
        "测试目录", replacementRange: NSRange(location: NSNotFound, length: 0))
    check(waitFor(1) { dialog.buttons.first?.isEnabled == true }, "输入合法目录名后启用创建")
    cancel?.performClick(nil)
    check(
        waitFor(2) { window.attachedSheet == nil && dialog.hostBlur == nil } && table.numberOfRows == 0,
        "取消新建后清理局部模糊，不修改目录")
    browser.displayEntries(entries, directory: "/srv")
    table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    browser.rename(nil)
    waitForSheetButton(window, "Cancel")?.performClick(nil)
    check(waitFor(2) { window.attachedSheet == nil }, "关闭重命名弹窗")
    browser.remove(nil)
    waitForSheetButton(window, "Cancel")?.performClick(nil)
    check(waitFor(2) { window.attachedSheet == nil } && browser.selection()?.name == "archive.tar", "取消删除保留选中项")
    NSLog("PASS SFTP 窗口主题、三列布局、路径焦点与操作状态")
}

@MainActor func terminalProxyTest() {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let cfg = Config(directory: dir)
    check(cfg.terminalProxy == TerminalProxy(), "网络代理默认跟随系统")
    let inherited = ["http_proxy": "parent", "HTTPS_PROXY": "parent", "no_proxy": "localhost", "OTHER": "ok"]
    var env = inherited
    check(cfg.terminalProxy.apply(to: &env, systemSettings: [kCFNetworkProxiesProxyAutoConfigEnable as String: 1])
          && env == inherited, "仅有 PAC 时沿用原有环境")
    var system: Profile = [
        kCFNetworkProxiesHTTPEnable as String: 1, kCFNetworkProxiesHTTPProxy as String: "web.test",
        kCFNetworkProxiesHTTPPort as String: 80, kCFNetworkProxiesExceptionsList as String: ["*.test", "localhost", "bad*"],
    ]
    check(cfg.terminalProxy.apply(to: &env, systemSettings: system)
        && env["http_proxy"] == "http://web.test:80" && env["HTTPS_PROXY"] == nil
        && env["no_proxy"] == ".test,localhost" && env["NO_PROXY"] == env["no_proxy"], "按系统协议和例外替换代理")
    system[kCFNetworkProxiesSOCKSEnable as String] = 1
    system[kCFNetworkProxiesSOCKSProxy as String] = "::1"
    system[kCFNetworkProxiesSOCKSPort as String] = 1080
    check(cfg.terminalProxy.apply(to: &env, systemSettings: system)
        && env["HTTP_PROXY"] == "http://web.test:80" && env["https_proxy"] == "socks5://[::1]:1080"
        && env["ALL_PROXY"] == env["https_proxy"], "SOCKS 只补齐缺少的协议")
    check(TerminalProxy(endpoint: "off").apply(to: &env) && env == ["OTHER": "ok"], "直连移除代理和例外")
    for bad in ["ftp://a:1", "http://a:0", "http://a:65536", "https://user:secret@host:1", "socks5://::1:80"] {
        cfg.setValueAt(["terminalProxy"], value: bad)
        check(cfg.terminalProxy == TerminalProxy(), "拒绝不受支持、带凭据或地址无效的代理")
    }
    cfg.setValueAt(["terminalProxyPassword"], value: "not-saved")
    check(cfg.values["terminalProxyPassword"] == nil, "配置不接受明文代理密码")
    let settings = Settings(config: cfg, page: .proxy)!
    defer { settings.close() }
    let form = settings.proxyForm!
    settings.showWindow(nil)
    settings.window?.setContentSize(settings.window!.contentMinSize)
    form.mode.selectItem(at: 2)
    _ = form.mode.sendAction(form.mode.action, to: form.mode.target)
    form.address.stringValue = "localhost:0"
    form.testButton.performClick(nil)
    check(!form.message.stringValue.isEmpty && cfg.terminalProxy.endpoint.isEmpty, "测试校验失败不保存")
    form.address.stringValue = "[::1]:7890"
    form.scheme.selectItem(withTitle: "SOCKS5")
    form.user.stringValue = "a@b"
    form.password.stringValue = "例:/?#%"
    settings.refresh()
    check(cfg.terminalProxy.endpoint.isEmpty && form.address.stringValue == "[::1]:7890", "保存前保留草稿")
    form.saveButton.performClick(nil)
    let saved = Config(directory: dir).terminalProxy
    check(saved.endpoint == "socks5://[::1]:7890" && !saved.reference.isEmpty
        && form.password.stringValue.isEmpty && readFile(cfg.fileURL.path)?.contains("例:") == false,
        "代理持久化且密码框不回填")
    env = inherited
    check(saved.apply(to: &env) && env["no_proxy"] == "localhost", "自定义保留父环境例外")
    for key in ["http_proxy", "https_proxy", "all_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"] {
        check(env[key] == "socks5://a%40b:%E4%BE%8B%3A%2F%3F%23%25@[::1]:7890", "子进程凭据按 UTF-8 编码")
    }
    form.saveButton.performClick(nil)
    check(cfg.terminalProxy == saved, "地址和账号未变化时留空沿用密码")
    form.user.stringValue = "changed"
    form.saveButton.performClick(nil)
    check(cfg.terminalProxy == saved, "不同账号不可复用已保存的网络代理密码")
    form.mode.selectItem(at: 1)
    _ = form.mode.sendAction(form.mode.action, to: form.mode.target)
    form.saveButton.performClick(nil)
    check(cfg.terminalProxy == TerminalProxy(endpoint: "off") && saved.password() == nil, "直连保存后清理旧凭据")
    check(!saved.apply(to: &env), "缺失凭据时不能静默采用未认证代理")
}

// Use the real restore path while keeping fixture sessions offline.
private final class LayoutWorkspace: Workspace {
    var launches: [(Terminal, String)] = []
    override func start(_ pane: Terminal!, shell: String!) -> String? {
        launches.append((pane, shell))
        return nil
    }
}

@MainActor private func sharedStorageTest() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let fixtures = URL(fileURLWithPath: "tests/fixtures", isDirectory: true)
    let hosts = try Data(contentsOf: fixtures.appendingPathComponent("ssh-hosts.json"))
    let tree = try Data(contentsOf: fixtures.appendingPathComponent("layout.json"))
    let id = "4533C526-132B-4F29-ABCB-6431B91BA242"
    let cfg = Config(directory: dir)
    let config = try Data(contentsOf: cfg.fileURL)
    try hosts.write(to: cfg.hostsURL, options: .atomic)
    check(waitFor(3) { cfg.remoteHosts.first?["id"] as? String == id }, "设置助手感知独立主机列表的创建")
    check(cfg.remoteHosts.first?["group"] as? String == "团队A" && cfg.remoteHosts.first?["port"] as? Int == 2222,
          "双端共用主机文件的分组与端口")
    let known = cfg.remoteHosts
    let peer = Config(directory: dir)
    check(peer.saveRemoteHosts([], replacing: known) == nil, "独立进程删除主机")
    check(waitFor(3) { cfg.remoteHosts.isEmpty }, "原子替换主机列表触发刷新")
    check(cfg.saveRemoteHosts(known, replacing: known) != nil, "拒绝过期主机列表")
    try Data("{".utf8).write(to: cfg.hostsURL)
    check(waitFor(3) { cfg.hostsError != nil }, "主机文件损坏提供提示")
    check(cfg.saveRemoteHosts([], replacing: []) != nil && readFile(cfg.hostsURL.path) == "{", "不覆盖损坏的主机文件")
    check(try Data(contentsOf: cfg.fileURL) == config, "主机写入未改动 config.json")
    try hosts.write(to: cfg.hostsURL, options: .atomic)
    try tree.write(to: cfg.layoutURL)
    let ws = LayoutWorkspace(config: cfg, shell: "/bin/sh")!
    defer { ws.stop() }
    try ws.restoreSavedLayout()
    check(ws.launches.count == 2 && ws._tabs.last?.active === ws.launches[1].0 &&
        ws.launches[1].0.session.remoteHost?["host"] as? String == "dev.example.test" &&
        ws.launches[0].0.paneTitle == "本地" && ws._tabs.last?.name == "研发", "跨平台布局按主机 ID、标题与活动面板恢复")
    let local: Profile = ["shell": "cmd.exe", "directory": "C:\\work"]
    var leaf: Profile = ["shell": "ssh", "directory": "", "remoteHost": id.lowercased(), "underneath": [local]]
    var layout: Profile = ["version": 1, "name": "测试", "platform": "windows", "active": 0, "root": leaf]
    try jsonData(layout).write(to: cfg.layoutURL)
    try ws.restoreSavedLayout()
    check(ws.launches.count == 4 && ws.launches[2].1 == "/bin/sh" &&
        ws.launches[2].0.session.initialDirectory == NSHomeDirectory() && ws._tabs.last?.active === ws.launches[3].0,
        "Windows 隐藏层由本机 shell 和目录恢复，活动索引只计算可见面板")
    ws.saveLayout(nil)
    let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: cfg.layoutURL)) as! Profile
    check(saved["platform"] as? String == "macos" &&
        ((saved["root"] as? Profile)?["underneath"] as? [Profile])?.count == 1, "再次保存保留下层会话")
    for invalid in [["sftp": true], ["remoteHost": UUID().uuidString], ["profile": known[0]]] as [Profile] {
        var wrong = leaf
        wrong.merge(invalid) { _, new in new }
        layout["root"] = wrong
        try jsonData(layout).write(to: cfg.layoutURL)
        do {
            try ws.restoreSavedLayout()
            check(false, "拒绝不支持的会话、悬空主机和歧义配置")
        } catch { check(ws.launches.count == 4 && ws._tabs.count == 2, "布局有误时不启动部分会话") }
    }
    leaf["remoteHost"] = nil
    leaf["profile"] = ["name": "旧主机", "host": "legacy.example.test"]
    layout["root"] = leaf
    try jsonData(layout).write(to: cfg.layoutURL)
    try ws.restoreSavedLayout()
    check(ws.launches.last?.0.session.detachedHost == true, "恢复未绑定到主机列表的快照")

    let migration = dir.appendingPathComponent("migration")
    let original = Config(directory: migration)
    var legacy = original.values
    legacy["remoteHosts"] = known
    try jsonData(legacy).write(to: original.fileURL)
    let oldTree: Profile = ["version": 1, "name": "旧布局", "active": 0, "root": ["shell": "/bin/zsh", "directory": "/tmp"]]
    let oldPlist = try PropertyListSerialization.data(fromPropertyList: oldTree, format: .binary, options: 0)
    try oldPlist.write(to: migration.appendingPathComponent("layout.plist"))
    let migrated = Config(directory: migration)
    check((migrated.remoteHosts as NSArray).isEqual(to: known) && readFile(migrated.fileURL.path)?.contains("remoteHosts") == false
        && readFile(migrated.hostsURL.path)?.contains(id) == true, "旧主机迁移并从 config.json 移除已核对的副本")
    let converted = try SavedLayout(JSONSerialization.jsonObject(with: Data(contentsOf: migrated.layoutURL)))
    check(converted.isLocal && converted.name == "旧布局", "旧二进制布局迁移到 layout.json")
    try tree.write(to: migrated.layoutURL, options: .atomic)
    try jsonData(legacy).write(to: migrated.fileURL, options: .atomic)
    try jsonData(["version": 1, "hosts": [Profile]()]).write(to: migrated.hostsURL, options: .atomic)
    let unchanged = Config(directory: migration)
    check(unchanged.remoteHosts.isEmpty, "已有 JSON 主机列表优先")
    check(try Data(contentsOf: unchanged.layoutURL) == tree, "已有布局 JSON 不被旧布局覆盖")
}

@MainActor func savedRemoteHostsTest() {
    let dir: URL! = URL(fileURLWithPath: (NSTemporaryDirectory() as NSString).appendingPathComponent(UUID().uuidString))
    let config = Config(directory: dir)
    let identifier: String! = UUID().uuidString
    let profile: Profile = [
        "id": identifier as String, "name": "开发机", "host": "dev.example.test", "user": "developer", "port": 2222,
        "identityFile": "~/test-key",
    ]
    check(config.saveRemoteHosts([profile], replacing: []) == nil, "写入独立主机列表")
    var environment = [String: String]()
    let keyArgs = sshArguments(profile, "/tmp/xst-test/socket", &environment)
    check(keyArgs.contains("-i") && (environment["SSH_ASKPASS"] == nil), "旧主机仍使用 OpenSSH 私钥")
    var grouped = profile
    grouped["group"] = "开发"
    grouped["id"] = UUID().uuidString
    grouped["name"] = "跳板机"
    for url in ["http://proxy:8080", "https://127.0.0.1:443", "socks5://[::1]:1080"] {
        grouped["proxy"] = url
        let args = sshArguments(grouped, "/tmp/xst-test/socket", &environment)
        check(xRemoteHostError(grouped) == nil && args.contains("-oProxyCommand=\"$XST_PROXY_HELPER\" '\(url)' '%h' %p")
            && environment["XST_PROXY_HELPER"]?.hasSuffix("/Contents/Helpers/xst-proxy") == true, "代理交给 OpenSSH")
    }
    for url in ["ftp://a:1", "http://a:0", "http://a:65536", "https://a:1 -v", "socks5://x@y:9", "http://%h:9"] {
        check(!validSSHProxy(url), "拦截无效代理")
    }
    check(groupedHosts([grouped, profile, grouped]).map { $0.1.count } == [2, 1], "按首次出现顺序合并主机分组")
    var passwordHost = profile
    passwordHost["passwordRef"] = "prompt"
    check(xRemoteHostError(passwordHost) != nil, "拒绝私钥与密码引用并存")
    passwordHost.removeValue(forKey: "identityFile")
    let promptArgs = sshArguments(passwordHost, "/tmp/xst-test/socket", &environment)
    check(
        (xRemoteHostError(passwordHost) == nil) && (sshPasswordAccount(passwordHost) == nil)
            && promptArgs.contains("-oPreferredAuthentications=password") && !promptArgs.contains("-i")
            && (environment["SSH_ASKPASS"] == nil), "密码留空时由终端询问")
    passwordHost["passwordRef"] = "invalid"
    check(xRemoteHostError(passwordHost) != nil, "拒绝无效凭据引用")
    passwordHost["passwordRef"] = UUID().uuidString
    let account = sshPasswordAccount(passwordHost)
    let storedArgs = sshArguments(passwordHost, "/tmp/xst-test/socket", &environment)
    check(
        (xRemoteHostError(passwordHost) == nil) && environment["XST_SSH_ACCOUNT"] == account
            && environment["SSH_ASKPASS_REQUIRE"] == "force"
            && environment["SSH_ASKPASS"]?.hasSuffix("/Contents/MacOS/xst-settings") == true
            && storedArgs.contains("-oNumberOfPasswordPrompts=1") && !storedArgs.contains("-i")
            && storedArgs.contains("/tmp/xst-test/socket"), "已存密码使用辅助进程并保留 SFTP 控制连接")
    for key in ["host", "user", "port", "id"] {
        var changed = passwordHost
        changed[key] = (key == "port") ? 22 : UUID().uuidString
        check(sshPasswordAccount(changed) != account, "账号、地址、端口或主机标识变更时密码不可复用")
    }
    passwordHost["password"] = "invalid"
    check(xRemoteHostError(passwordHost) != nil, "不允许配置明文密码")
    var bad = profile
    bad["host"] = "invalid host"
    config.saveRemoteHosts([bad], replacing: [profile])
    check(
        xRemoteHostError(bad) != nil && (config.remoteHosts as NSArray).isEqual(to: [profile]),
        "远程主机拒绝无效地址并保留已保存条目")
    config.saveRemoteHosts([profile, profile], replacing: [profile])
    check((config.remoteHosts as NSArray).isEqual(to: [profile]), "拒绝重复远程主机 ID")
    let reopened = Config(directory: dir)
    check(
        (reopened.remoteHosts as NSArray).isEqual(to: [profile])
            && sshDestination(reopened.remoteHosts.first ?? [:])
                == "developer@dev.example.test",
        "重开配置后保留 SSH 身份、端口和目标")
    let hosts: RemoteHostsView! = RemoteHostsView(config: reopened)
    _ = hosts?.refresh()
    var chosen: String! = nil
    hosts?.connect = { (value: String!) -> Void in
        chosen = value
    }
    let button: NSButton! = hosts?.hostButtons.first
    let hostRow: NSStackView! = button.superview as? NSStackView
    let more: NSButton! = hostRow.arrangedSubviews.last as? NSButton
    check(
        hosts?.arrangedSubviews.first == hosts?.addButton && (hosts?.addButton.title == "添加主机")
            && hostRow.arrangedSubviews.count == 2 && button.image != nil
            && (button.toolTip == "developer@dev.example.test · 2222"), "添加主机在列表上方，整行连接区保留地址与端口")
    check(
        more.menu?.items.map(\.title) == ["编辑", "删除"] && more.menu?.items.first?.identifier?.rawValue == identifier
            && more.menu?.items.last?.identifier?.rawValue == identifier && more.menu?.items.first?.target === hosts
            && more.menu?.items.last?.target === hosts, "更多菜单的编辑和删除均绑定当前主机")
    check(
        (button.title == "开发机") && button.sendAction(button.action, to: button.target) && (chosen == identifier),
        "点击保存的主机通过持久 ID 请求正确目标")
    reopened.saveRemoteHosts([grouped, profile], replacing: [profile])
    let settings = Settings(config: reopened, page: .remoteHosts)!
    let window = settings.window!
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    settings._remoteHosts.addButton.performClick(nil)
    let cancel = waitForSheetButton(window, "取消")
    guard let dialog = window.attachedSheet as? GlassDialog else { fatalError("添加主机面板缺失") }
    checkLocalGlass(dialog, in: window)
    window.setContentSize(window.contentMinSize)
    pump(0.15)
    checkLocalGlass(dialog, in: window)
    let controls = dialog.accessoryView!.subviews
    let fields = controls.compactMap { $0 as? XSTCapsuleField }
    let protocolMenu = controls.compactMap { $0 as? NSPopUpButton }.first { $0.itemTitles.contains("SOCKS5") }!
    let endpoint = fields.first { $0.placeholderString == "127.0.0.1:1080" }!
    check(endpoint.isHidden, "默认沿用 SSH 配置")
    fields[0].stringValue = "应用服务"
    fields[1].stringValue = " 开发 "
    fields[2].stringValue = "app.example.test"
    protocolMenu.selectItem(withTitle: "HTTPS")
    _ = protocolMenu.sendAction(protocolMenu.action, to: protocolMenu.target)
    check(!endpoint.isHidden && endpoint.currentEditor() != nil && settings._remoteHosts.draft() == nil,
          "选择协议后聚焦代理地址，缺少地址不能保存")
    endpoint.stringValue = "proxy.example.test:443"
    let draft = settings._remoteHosts.draft()
    check(draft?["group"] as? String == "开发" && draft?["proxy"] as? String == "https://proxy.example.test:443",
          "主机分组和代理保存格式")
    let proxyUser = fields.first { $0.placeholderString == "账号（可选）" }!
    let proxyPassword = controls.compactMap { ($0 as? NSBox)?.contentView?.subviews.first as? NSSecureTextField }
        .first { $0.accessibilityLabel() == "代理密码" }!
    proxyUser.stringValue = "proxy-test"
    check(settings._remoteHosts.draft() == nil, "新代理账号必须填写密码")
    proxyPassword.stringValue = "fixture-only"
    let authenticated = settings._remoteHosts.draft()!
    let proxyArgs = sshArguments(authenticated, "/tmp/xst-test/socket", &environment)
    let reference = authenticated["proxyPasswordRef"] as! String
    check(proxyArgs.contains { $0.hasSuffix("%p " + reference) }
        && !proxyArgs.joined().contains("fixture-only") && !proxyArgs.joined().contains("proxy-test")
        && !String(describing: authenticated).contains("fixture-only"), "代理凭据只传引用")
    var invalid = authenticated
    invalid["proxyPassword"] = "fixture-only"
    check(xRemoteHostError(invalid) != nil, "拒绝明文代理密码")
    protocolMenu.selectItem(at: 0)
    _ = protocolMenu.sendAction(protocolMenu.action, to: protocolMenu.target)
    check(endpoint.isHidden && settings._remoteHosts.draft()?["proxy"] == nil
        && proxyUser.stringValue.isEmpty && proxyPassword.stringValue.isEmpty, "切回默认清除代理和认证信息")
    cancel?.performClick(nil)
    check(waitFor(2) { window.attachedSheet == nil && dialog.hostBlur == nil }, "关闭添加主机后移除局部模糊")
    settings._remoteHosts.editProfile(authenticated)
    let close = waitForSheetButton(window, "取消")
    check(settings._remoteHosts.draft()?["proxyPasswordRef"] as? String == reference, "留空保留已保存代理凭据")
    let edit = window.attachedSheet as! GlassDialog
    let address = edit.accessoryView!.subviews.compactMap { $0 as? XSTCapsuleField }
        .first { $0.placeholderString == "127.0.0.1:1080" }!
    address.stringValue = "other.example.test:443"
    check(settings._remoteHosts.draft() == nil, "更换代理地址后禁止复用代理凭据")
    close?.performClick(nil)
    check(waitFor(2) { window.attachedSheet == nil }, "关闭代理编辑")
    settings.close()
    try! FileManager.default.removeItem(at: dir)
}
@MainActor func settingsUpdateChecks() {
    let config: URLSessionConfiguration! = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ReleaseFixture.self]
    let network: URLSession! = URLSession(configuration: config)
    for fixture in [["v0.1.0", "当前已是最新版本", ""], ["", "无法检查更新", ""], ["v0.2.0", "发现新版本 v0.2.0", "v0.2.0"]] {
        releaseTag = (fixture[0] == "") ? nil : fixture[0]
        let updates = UpdateProbe(repository: "example/xst", version: "0.1.0", session: network)
        var replies: UInt = 0
        let reply: (String?, String?) -> Void = { message, tag in
            check(message?.contains(fixture[1]) == true && (tag ?? "") == fixture[2], "设置更新返回对应状态与版本")
            if releaseTag == nil {
                check(
                    message?.contains("\n") == true && message?.components(separatedBy: "\n").last?.isEmpty == false,
                    "失败状态包含实际错误详情")
            }
            replies += 1
        }
        updates.checkWithReply(reply)
        updates.checkWithReply(reply)
        check(
            waitFor(2) { () -> Bool in
                return replies == 2
            } && (updates.result == nil), "设置查询共享进行中的检查且主终端不弹窗")
        if !fixture[2].isEmpty {
            let state = updates._state
            state?["ignored"] = fixture[2]
            check((updates.availableTag == nil), "已忽略版本不显示在终端标题栏")
            updates.checkWithReply(reply)
            check(replies == 3 && !updates.showReleaseForTag("v9.9.9"), "手动查看已知版本立即返回且拒绝已过期的版本选择")
            check(updates.showReleaseForTag(fixture[2]) && (updates.result == fixture[1]), "显式查看复用已确认的发布信息")
            updates.result = nil
            updates._transferTag = fixture[2]
            updates.checkWithReply { (message: String!, tag: String!) -> Void in
                check(message.contains("正在校验更新") && (tag == fixture[2]), "显示已有下载状态")
                replies += 1
            }
            check(replies == 4 && (updates.result == nil), "查询传输状态不重复请求或弹窗")
        }
    }
    network.finishTasksAndInvalidate()
}
@MainActor func firstPaintedRow(_ term: Terminal!) -> CALayer? {
    for layer in term._rowLayers {
        if layer.contents != nil {
            return layer
        }
    }
    return nil
}
// Sample the actual row image at its displayed position, including after ring rotation.
@MainActor func paintedRowAt(_ term: Terminal!, _ index: Int) -> CALayer? {
    let surface: NSView! = term._renderer
    let ch: CGFloat = term._ch
    let point: NSPoint = surface.convertToLayer(
        NSMakePoint(13, NSHeight(surface.bounds) - 12 - (CGFloat(index) + 0.5) * ch))
    for layer in term._rowLayers {
        if layer.contents != nil && layer.frame.contains(point) {
            return layer
        }
    }
    return nil
}
@MainActor func redOrBlueRow(_ layer: CALayer!, _ red: Bool) -> Bool {
    guard let object = layer?.contents, CFGetTypeID(object as CFTypeRef) == CGImage.typeID else { return false }
    let image = object as! CGImage
    var pixel = [UInt8](repeating: 0, count: 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
    pixel.withUnsafeMutableBytes { bytes in
        guard
            let c = CGContext(
                data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return }
        c.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return pixel[3] == 255 && pixel[red ? 0 : 2] > 240 && pixel[red ? 2 : 0] < 16
}
@MainActor func liveResizeTest(_ config: Config!) {
    let session: ResizeProbe! = ResizeProbe()
    let term = Terminal(config: config, session: session)
    let win: NSWindow! = NSWindow(
        contentRect: NSMakeRect(0, 0, 540, 320), styleMask: [NSWindow.StyleMask.titled, NSWindow.StyleMask.resizable],
        backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    win.contentView = term
    win.center()
    win.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    win.makeFirstResponder(term)
    term.consume("stable row\r\n".data(using: .utf8)!)
    check(
        waitFor(3) { () -> Bool in
            return win.isKeyWindow == true && firstPaintedRow(term) != nil && term._caret != nil
        }, "缩放前终端与光标已显示")
    for mode in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
        win.appearance = NSAppearance(named: mode)
        pump(0.1)
        let pixels = firstPaintedRow(term)?.contents as AnyObject?
        let caret: AnyObject! = term._caret
        let cols = term.cols
        let rows = term.rows
        session.changes = 0
        term.viewWillStartLiveResize()
        var i: Int = 0
        while i < 20 {
            defer {
                i += 1
            }
            win.setContentSize(NSMakeSize(290 + CGFloat(i) * 9, 170 + CGFloat(i) * 4))
            win.contentView?.layoutSubtreeIfNeeded()
            pump(0.01)
            check(
                term.cols == cols && term.rows == rows && session.changes == 0
                    && firstPaintedRow(term)?.contents as AnyObject? === pixels && term._caret === caret,
                "连续缩放复用原行图像和光标，不逐帧通知 shell")
        }
        term.consume("live output\r\n".data(using: .utf8)!)
        pump(0.04)
        check(paintedRowAt(term, 1) != nil, "缩放中仍实时显示终端输出")
        win.setContentSize(mode == .aqua ? NSMakeSize(380, 215) : NSMakeSize(540, 320))
        term.viewDidEndLiveResize()
        check(
            session.changes == 1 && term.cols != cols && term.rows != rows && firstPaintedRow(term) != nil
                && win.firstResponder == term && term._caret != nil,
            "缩放结束仅提交一次网格变化并保留画面和焦点，通知 \(session.changes)，网格 \(cols)×\(rows) → \(term.cols)×\(term.rows)，首行 \(firstPaintedRow(term) != nil)，焦点 \(win.firstResponder === term)，光标 \(term._caret != nil)"
        )
    }
    win.close()
}
@MainActor func compositionStabilityTest(_ config: Config!) {
    let term = Terminal(config: config, session: Session())
    let win: NSWindow! = NSWindow(
        contentRect: NSMakeRect(0, 0, 320, 160), styleMask: [NSWindow.StyleMask.titled, NSWindow.StyleMask.resizable],
        backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    win.contentView = term
    NSApp.activate(ignoringOtherApps: true)
    win.makeKeyAndOrderFront(nil)
    win.makeFirstResponder(term)
    term.consume("$ ".data(using: .utf8)!)
    for mode in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
        win.appearance = NSAppearance(named: mode)
        check(
            waitFor(2) { () -> Bool in
                return win.isKeyWindow == true && firstPaintedRow(term) != nil
            }, "预编辑测试窗口完成绘制")
        let surface: NSView! = term._renderer
        surface.displayIfNeeded()
        let paneFrame: NSRect = surface.frame
        check(NSEqualRects(paneFrame, term.bounds), "输入画布与分屏对齐")
        let pixels = firstPaintedRow(term)?.contents as AnyObject?
        let anchor = term.firstRect(forCharacterRange: NSMakeRange(0, 0), actualRange: nil)
        var overlay: NSView! = nil
        for text in ["n", "ni", "ni\'hao", "你好", "拟好", "你"] {
            term.setMarkedText(
                text, selectedRange: NSMakeRange(text.utf16.count, 0), replacementRange: NSMakeRange(NSNotFound, 0))
            pump(0.03)
            let candidate = term.firstRect(forCharacterRange: term.selectedRange(), actualRange: nil)
            let current: NSView! = term._markedView
            check(current.window == win && ((overlay == nil) || overlay == current), "组词和切换候选复用同一预编辑视图")
            check(
                NSEqualPoints(anchor.origin, candidate.origin) && NSEqualRects(paneFrame, surface.frame)
                    && pixels === firstPaintedRow(term)?.contents as AnyObject?, "拼音、候选和退格不移动锚点或重建终端画布")
            overlay = current
        }
        term.unmarkText()
        check(
            ((overlay?.superview) == nil) && NSEqualRects(paneFrame, surface.frame) && win.firstResponder == term
                && !term.hasMarkedText(), "取消组词恢复光标及输入焦点")
    }
    term.consume(
        "\u{1b}[H\u{1b}[2J\u{1b}[48;2;255;0;0m \u{1b}[0m\r\n\u{1b}[48;2;0;0;255m \u{1b}[0m".data(using: .utf8)!)
    check(
        waitFor(2) { () -> Bool in
            return redOrBlueRow(paintedRowAt(term, 0), true) && redOrBlueRow(paintedRowAt(term, 1), false)
        }, "终端首行和次行实际呈现红、蓝背景")
    for space in [.sRGB, NSColorSpace.displayP3] {
        win.colorSpace = space
        term.viewDidChangeBackingProperties()
        check(
            waitFor(2) { () -> Bool in
                let layer = paintedRowAt(term, 1)
                guard let object = layer?.contents, CFGetTypeID(object as CFTypeRef) == CGImage.typeID else {
                    return false
                }
                let image = object as! CGImage
                return CFEqual(image.colorSpace, space.cgColorSpace) && redOrBlueRow(layer, false)
            }, "窗口切换 sRGB / Display P3 后行位图使用新的色彩空间，蓝色校色正确")
    }
    let blue = paintedRowAt(term, 1)
    let bluePixels = blue?.contents as AnyObject?
    var painted: UInt = 0
    for layer in term._rowLayers {
        if layer.contents != nil {
            painted += 1
        }
    }
    check(painted == 2 && (blue?.bounds.width ?? 0) <= term._cw + 1, "每行位图只覆盖可见字符，空行无位图")
    let scroll: String! = String(format: "\u{1b}[%d;1H\r\n", term.rows)
    term.consume(scroll.data(using: .utf8)!)
    check(
        waitFor(2) { () -> Bool in
            return paintedRowAt(term, 0) == blue && blue?.contents as AnyObject? === bluePixels
                && redOrBlueRow(blue, false) && (paintedRowAt(term, 1) == nil)
        }, "滚屏复用原图层并正确移动像素，露出的空行清除")
    win.close()
}
// Setting a profile on one screen does not emit AppKit's display-move callback.
@MainActor func shellTest(_ path: String!, _ config: Config!, _ dir: URL!) {
    let session: Session! = Session()
    let win: NSWindow! = NSWindow(
        contentRect: NSMakeRect(0, 0, 740, 400), styleMask: [NSWindow.StyleMask.titled, NSWindow.StyleMask.resizable],
        backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    let term = Terminal(config: config, session: session)
    win.contentView = term
    win.orderFront(nil)
    win.makeFirstResponder(term)
    config.changed = { () -> Void in
        term.applyConfig()
    }
    var ended = false
    var raw = Data()
    session.output = { d in
        raw.append(d)
        term.consume(d as Data)
    }
    session.ended = { () -> Void in
        ended = true
    }
    let failure: String! = session.start(path, cols: term.cols, rows: term.rows)
    check(failure == nil, failure)
    pump(0.8)
    var elapsed: TimeInterval = 0
    term.commandFinished = { (duration: TimeInterval) -> Void in
        elapsed = duration
    }
    committed(term, " sleep 0.3; false")
    returnKey(term)
    check(
        waitFor(5) { () -> Bool in
            return elapsed >= 0.2
        }, path.appending(" 在复合命令结束时报告耗时"))
    let file: String! = dir.appendingPathComponent((path as NSString).lastPathComponent).path
    if path == "/bin/zsh" {
        let fixture: URL! = dir.appendingPathComponent("fullscreen.txt")
        check(writeFile("FULLSCREEN-CONTENT\n", fixture, true), "写入临时测试文件")
        let database: String! = (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(
            "build/xst.app/Contents/Resources/terminfo")
        check(xTerminalTypeInDatabase(database) == "xterm-xst", "已编译的能力库选择 xterm-xst")
        check(xTerminalTypeInDatabase(dir.path) == "xterm-256color", "缺少条目时选择 xterm-256color")
        let programs: [[String]]! = [
            [String(format: "/usr/bin/less -+F -+X \'%@\'", fixture.path), "FULLSCREEN-CONTENT", "q"],
            [
                String(format: "TERMINFO=\'%@\' TERM=xterm-xst /usr/bin/less -+F -+X \'%@\'", database, fixture.path),
                "FULLSCREEN-CONTENT", "q",
            ],
            [
                String(format: "/usr/bin/vim -Nu NONE -i NONE -n -R \'%@\'", fixture.path), "FULLSCREEN-CONTENT",
                ":q!\r",
            ], ["/usr/bin/top -n 2 -s 1", "Processes:", "q"],
        ]
        for program in programs {
            raw.removeAll()
            committed(term, " ".appending(program[0]))
            returnKey(term)
            let enter: Data = "\u{1b}[?1049h".data(using: .utf8)!
            check(
                waitFor(6) { () -> Bool in
                    return raw.range(of: enter as Data) != nil && term.findText(program[1], backward: true)
                }, program[0].appending(" 使用备用屏显示内容"))
            committed(term, program[2])
            let leave: Data = "\u{1b}[?1049l".data(using: .utf8)!
            check(
                waitFor(4) { () -> Bool in
                    return raw.range(of: leave as Data) != nil
                } && !term.findText(program[1], backward: true), program[0].appending(" 退出后恢复主屏"))
        }
    }
    let command = " printf \'%s\\n\' \'"
    committed(term, command)
    term.setMarkedText("待取消", selectedRange: NSMakeRange(3, 0), replacementRange: NSMakeRange(NSNotFound, 0))
    check(term.hasMarkedText(), "预编辑")
    term.unmarkText()
    term.setMarkedText("曲尾", selectedRange: NSMakeRange(2, 0), replacementRange: NSMakeRange(NSNotFound, 0))
    let first = term.firstRect(forCharacterRange: NSMakeRange(0, 0), actualRange: nil)
    let beforeCols = term.cols
    let beforeRows = term.rows
    term.viewWillStartLiveResize()
    win.setContentSize(NSMakeSize(500, 230))
    win.setContentSize(NSMakeSize(650, 330))
    check(term.cols == beforeCols && term.rows == beforeRows && term.hasMarkedText(), "拖动窗口时保留原有网格和输入法组合文字")
    term.viewDidEndLiveResize()
    config.setValueAt(["font", "size"], value: 16)
    pump(0.15)
    let after = term.firstRect(forCharacterRange: NSMakeRange(0, 0), actualRange: nil)
    check(!NSEqualRects(first, after), "输入法坐标随网格变化")
    committed(term, "曲尾科技")
    check(!term.hasMarkedText(), "确认后清除预编辑")
    committed(
        term,
        String(format: "\' > \'%@\'; stty size >> \'%@\'; printf \'%%s\\n\' \"$TERM\" >> \'%@\'", file, file, file))
    let usesBracketedPaste: Bool = term.bracketedPasteEnabled()
    elapsed = 0
    returnKey(term)
    let expected: String! = String(
        format: "曲尾科技\n%d %d\n%@\n", term.rows, term.cols, xTerminalTypeInDatabase("/usr/share/terminfo"))
    let ok = waitFor(15) { () -> Bool in
        return elapsed > 0 && (!usesBracketedPaste || term.bracketedPasteEnabled()) && (readFile(file) == expected)
    }
    check(ok, String(format: "%@ 中文命令 / 行列 / TERM，期望 %@，收到 %@", path, expected, readFile(file) ?? ""))
    let board: NSPasteboard! = NSPasteboard.withUniqueName()
    board.setString("第一行\r\n\r\nlast", forType: .string)
    let dest: String! = file.appending(".paste")
    committed(term, " printf \'%s\' \'")
    term.pasteFromBoard(board)
    committed(term, String(format: "\' > \'%@\'", dest))
    returnKey(term)
    check(
        waitFor(6) { () -> Bool in
            return (readFile(dest) == "第一行\n\nlast")
        }, "多行剪贴板保留空行")
    board.clearContents()
    let odd: String! = file.appending(". 中文\'$(x)\\a")
    board.writeObjects([URL(fileURLWithPath: odd) as NSURL, dir as NSURL])
    let dropResult: String! = file.appending(".drop")
    committed(term, String(format: " printf \'%%s\\n\' > \'%@\' ", dropResult))
    check(term.insertFilePathsFromBoard(board), "接受多项文件路径拖放")
    pump(0.1)
    check((readFile(dropResult) == nil), "拖入路径后等待回车")
    returnKey(term)
    let arguments: String! = String(format: "%@\n%@\n", odd, dir.path)
    check(
        waitFor(6) { () -> Bool in
            return (readFile(dropResult) == arguments)
        }, "文件与目录路径作为独立参数传递")
    board.releaseGlobally()
    committed(term, " sleep 20")
    returnKey(term)
    pump(0.15)
    var intr: CUnsignedChar = 3
    session.send(NSData(bytes: &intr, length: 1) as Data)
    // The file can be complete before the shell has restored its input modes.
    pump(0.1)
    committed(term, "exit")
    returnKey(term)
    check(
        waitFor(4) { () -> Bool in
            return ended
        }, "Ctrl+C 后 exit 回收")
    let warning: Data = "could not read response to Primary Device".data(using: .utf8)!
    check(raw.range(of: warning) == nil, "fish 设备协商超时")
    config.changed = nil
    session.output = nil
    win.close()
    NSLog("PASS %@ 登录、中文提交、缩放、Ctrl+C 和退出", path)
}
@MainActor func menuAction(_ menu: NSMenu!, _ name: String!) {
    menu.update()
    let idx: Int = menu.indexOfItem(withTitle: name)
    check(idx >= 0, name)
    let item: NSMenuItem! = menu.item(at: idx)
    check(NSApp.sendAction(item.action!, to: item.target, from: item), name)
}
@MainActor func shortcut(
    _ menu: NSMenu!, _ win: NSWindow!, _ letters: String!, _ modifiers: NSEvent.ModifierFlags, _ code: CUnsignedShort
) {
    let event: NSEvent! = NSEvent.keyEvent(
        with: NSEvent.EventType.keyDown, location: NSZeroPoint, modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
        characters: letters, charactersIgnoringModifiers: letters, isARepeat: false, keyCode: code)
    check(menu.performKeyEquivalent(with: event), String(format: "快捷键 %@", letters))
}
@MainActor func tabMouse(_ window: NSWindow!, _ type: NSEvent.EventType, _ point: NSPoint, _ clicks: Int) {
    let event: NSEvent! = NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)
    window.sendEvent(event)
}
@MainActor func tabCenter(_ button: NSButton!) -> NSPoint {
    return button.convert(NSMakePoint(NSMidX(button.bounds), NSMidY(button.bounds)), to: nil)
}
@MainActor func verifyShellInput(_ window: NSWindow!) {
    let probe: String! = (NSTemporaryDirectory() as NSString).appendingPathComponent(UUID().uuidString)
    let command = String(format: "echo ok > \'%@\'", probe)
    for input in [command, "\r"] {
        window.sendEvent(
            NSEvent.keyEvent(
                with: NSEvent.EventType.keyDown, location: NSZeroPoint, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: input, charactersIgnoringModifiers: input, isARepeat: false,
                keyCode: (input == "\r") ? 36 : 14)!)
    }
    check(
        waitFor(4) { () -> Bool in
            return (readFile(probe) == "ok\n")
        }, "当前终端直接接受键盘输入并执行命令")
    try! FileManager.default.removeItem(atPath: probe)
}
@MainActor func checkSearchInsets(_ field: NSSearchField!) {
    field.window?.contentView?.layoutSubtreeIfNeeded()
    var icon: NSImageView! = nil
    for view in field.superview?.subviews ?? [] {
        if view is NSImageView {
            icon = view as? NSImageView
        }
    }
    let editor: NSText! = field.currentEditor()
    let text: NSRect = editor.convert(NSIntersectionRect(editor.visibleRect, editor.bounds), to: field.superview)
    check(
        (icon != nil) && editor != nil && NSMaxX(icon!.frame) + 4 <= NSMinX(text)
            && abs(NSMidY(icon!.frame) - NSMidY(field.frame)) <= 1
            && (((field.cell as? NSSearchFieldCell)?.searchButtonCell) == nil)
            && (field.cell as? NSSearchFieldCell)?.cancelButtonCell != nil, "搜索图标、编辑区和原生清空操作独立，不遮挡占位文字与光标")
}
@MainActor func buttonSnapshot(_ button: NSButton!) -> Data? {
    let rep: NSBitmapImageRep! = button.bitmapImageRepForCachingDisplay(in: button.bounds)
    button.cacheDisplay(in: button.bounds, to: rep)
    return rep.representation(using: .png, properties: [:])
}
@MainActor func searchPanelTest(_ cfg: Config!) {
    let win: TerminalWindow! = TerminalWindow(
        contentRect: NSMakeRect(0, 0, 295, 180), styleMask: NSWindow.StyleMask.titled, backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    let ws: Workspace! = Workspace(config: cfg, shell: "/bin/sh")
    win.workspace = ws
    win.contentView = ws
    win.center()
    win.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    ws.newTab(nil)
    let first: Terminal! = win.firstResponder as? Terminal
    let menu = ws.sessionMenu()
    pump(0.5)
    first.consume("\r\nfind-test-output find-test-output\r\n".data(using: .utf8)!)
    let cols = first.cols
    let rows = first.rows
    for appearance in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
        win.appearance = NSAppearance(named: appearance)
        win.makeKeyAndOrderFront(nil)
        check(
            waitFor(2) { () -> Bool in
                return win.isKeyWindow == true && NSApp.isActive
            }, "搜索测试窗口获得焦点")
        menuAction(menu, "搜索历史输出…")
        let field: NSSearchField! = ws._searchField
        let counter: NSTextField! = ws._matchCount
        let bar: NSView! = ws._searchBar
        ws.layoutSubtreeIfNeeded()
        let well: NSBox! = ws._searchWell
        let inner: NSRect = well.convert(well.bounds, to: bar)
        check(
            (bar as! NSBox).cornerRadius == 18 && well.cornerRadius == 14 && abs(NSMinX(inner) - 4) < 1
                && abs(NSHeight(inner) - 28) < 1, "搜索栏内外圆角同心，输入区内缩四点")
        checkSearchInsets(field)
        check(field.focusRingType == .none, "搜索输入框聚焦时关闭系统粗边框")
        check(
            win.attachedSheet == nil && field.currentEditor() == win.firstResponder && first.cols == cols
                && first.rows == rows && NSContainsRect(ws.bounds, bar.frame)
                && NSMaxX(bar.frame) >= NSMaxX(ws.bounds) - 6 && NSMaxY(bar.frame) >= NSMaxY(ws.bounds) - 6,
            String(
                format: "右上角搜索栏 %@，窗口 %@，焦点 %@，网格 %d×%d -> %d×%d", NSStringFromRect(bar.frame),
                NSStringFromRect(ws.bounds), String(describing: win.firstResponder), cols, rows, first.cols, first.rows)
        )
        let editor: NSTextView! = field.currentEditor() as? NSTextView
        editor.selectAll(nil)
        editor.insertText("find-test-output", replacementRange: editor.selectedRange)
        checkSearchInsets(field)
        check((counter.stringValue == "2/2"), "显示当前项和匹配总数")
        ws.layoutSubtreeIfNeeded()
        let input: NSPoint = field.convert(
            NSMakePoint(NSMidX(field.searchTextBounds), NSMidY(field.searchTextBounds)), to: nil)
        let clear: NSPoint = field.convert(
            NSMakePoint(NSMidX(field.cancelButtonBounds), NSMidY(field.cancelButtonBounds)), to: nil)
        check(
            ws.searchCursorAtWindowPoint(input) == NSCursor.iBeam
                && ws.searchCursorAtWindowPoint(clear) == NSCursor.arrow
                && ws.searchCursorAtWindowPoint(well.convert(NSMakePoint(12, 14), to: nil)) == NSCursor.arrow
                && (ws.searchCursorAtWindowPoint(NSMakePoint(8, 8)) == nil), "仅搜索文字区显示 I 形光标，清空与放大镜显示箭头")
        tabMouse(win, NSEvent.EventType.mouseMoved, input, 0)
        check(NSCursor.current == NSCursor.iBeam, "搜索框文字区鼠标显示 I 形")
        let stack: NSStackView! = counter.superview as? NSStackView
        for item in stack.arrangedSubviews {
            if item == well {
                continue
            }
            let center: NSPoint = item.convert(NSMakePoint(NSMidX(item.bounds), NSMidY(item.bounds)), to: nil)
            tabMouse(win, NSEvent.EventType.mouseMoved, center, 0)
            check(
                NSCursor.current == NSCursor.arrow && field.currentEditor() == win.firstResponder,
                "计数、匹配导航和关闭按钮显示箭头且不改变输入焦点")
            if !(item is NSButton) {
                continue
            }
            let action: NSButton! = item as? NSButton
            action.mouseExited(with: NSEvent())
            let rest = buttonSnapshot(action)
            action.mouseEntered(with: NSEvent())
            check(
                NSEqualSizes(action.bounds.size, NSMakeSize(28, 28)) && !action.isBordered
                    && rest != buttonSnapshot(action) && field.currentEditor() == win.firstResponder,
                "搜索操作悬停时出现圆形底色且保留输入焦点")
            action.mouseExited(with: NSEvent())
            check(rest == buttonSnapshot(action), "移出后清除搜索按钮底色")
        }
        editor.doCommand(by: NSSelectorFromString("moveUp:"))
        check((counter.stringValue == "1/2"), "向上切换命中")
        ws._nextMatch.performClick(nil)
        check((counter.stringValue == "2/2"), "向下按钮切换命中")
        win.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.doCommand(by: NSSelectorFromString("insertNewline:"))
        verifyShellInput(win)
        check(bar.window == win && win.firstResponder == first, "搜索栏打开时仍然可以执行 shell 命令")
        menuAction(menu, "搜索历史输出…")
        (field.currentEditor() as? NSTextView)?.doCommand(by: NSSelectorFromString("cancelOperation:"))
        check((bar.window == nil) && win.firstResponder == first, "关闭后返回原分屏")
    }
    win.appearance = nil
    ws.stop()
    win.close()
}
@MainActor func moveTabPointer(_ win: TabHoverTestWindow!, _ ws: Workspace!, _ point: NSPoint) {
    win.testMouse = point
    win.useTestMouse = true
    ws.mouseMoved(
        with: NSEvent.mouseEvent(
            with: NSEvent.EventType.mouseMoved, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
            eventNumber: 0, clickCount: 0, pressure: 0)!)
}
@MainActor func pointAtTab(_ win: TabHoverTestWindow!, _ ws: Workspace!, _ button: NSButton!) {
    moveTabPointer(win, ws, tabCenter(button))
}
@MainActor func tabHoverTest(_ cfg: Config!) {
    let win: TabHoverTestWindow! = TabHoverTestWindow(
        contentRect: NSMakeRect(0, 0, 290, 180), styleMask: NSWindow.StyleMask.titled, backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    let ws: Workspace! = Workspace(config: cfg, shell: "/bin/sh")
    win.contentView = ws
    win.center()
    NSApp.activate(ignoringOtherApps: true)
    win.makeKeyAndOrderFront(nil)
    check(
        waitFor(3) { () -> Bool in
            return NSApp.isActive && win.isKeyWindow
        }, "悬停测试窗口已激活")
    var i: UInt = 0
    while i < 4 {
        defer {
            i += 1
        }
        ws.newTab(nil)
    }
    ws.layoutSubtreeIfNeeded()
    let scroll: NSScrollView! = ws._strip
    let clip: NSClipView! = scroll.contentView
    let glass = ws._selectedGlass!
    let tabs = ws._tabs.compactMap(\.button)
    let material: NSView! = glass.material
    check(
        glass.layer?.masksToBounds == true && glass.layer?.cornerRadius == 15 && glass.layer?.borderWidth == 0
            && NSContainsRect(material.frame, NSInsetRect(glass.bounds, -1, -1)), "玻璃边缘和投影裁切到可见区域之外")
    if #available(macOS 26, *) {
        check((material as? NSGlassEffectView)?.style == .clear, "标签使用透明玻璃材质")
    } else {
        check(material is NSVisualEffectView, "旧系统使用单层磨砂材质")
    }
    let selected = tabs.last!
    let titleFrame: NSRect = tabs[0].titleView.frame
    let originalTheme = cfg.values["appearance"] as? String
    check(NSContainsRect(clip.bounds, selected.frame) && !selected.showsHint, "窄窗口优先显示完整选中标签，收起快捷键")
    let solid: Bool =
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    check(
        glass.isHidden == solid && scroll.borderType == .noBorder && !selected.isBordered
            && selected.focusRingType == .none, "当前标签选中底色稳定，标签栏与焦点无描边")
    let close: NSButton! = tabs[0].closeButton
    let add = ws._add!
    let focus: NSResponder! = win.firstResponder
    win.setContentSize(NSMakeSize(1439, 180))
    ws.layoutSubtreeIfNeeded()
    check(
        NSWidth(scroll.documentView!.frame) == NSWidth(clip.bounds)
            && NSMaxX(selected.frame) == NSWidth(clip.bounds) - 8 && NSMinX(add.frame) == NSMaxX(scroll.frame) + 4
            && NSWidth(add.frame) == 32, "宽窗口四个标签填满可用区域，余数不产生空白或滚动")
    win.setContentSize(NSMakeSize(290, 180))
    ws.layoutSubtreeIfNeeded()
    let other: NSWindow! = NSWindow(
        contentRect: win.frame, styleMask: NSWindow.StyleMask.titled, backing: .buffered, defer: false)
    other.isReleasedWhenClosed = false
    for mode in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
        win.appearance = NSAppearance(named: mode)
        cfg.setValueAt(["appearance"], value: mode == .aqua ? "light" : "dark")
        ws.applyConfig()
        win.backgroundColor = xColor(cfg.colors()["background"] as? String)
        clip.scroll(to: NSZeroPoint)
        let targetPoint: NSPoint = win.convertPoint(toScreen: tabCenter(tabs[0]))
        check(
            waitFor(3) { () -> Bool in
                return NSWindow.windowNumber(at: targetPoint, belowWindowWithWindowNumber: 0) == win.windowNumber
            }, "标签栏测试位置未被其他窗口遮挡")
        pointAtTab(win, ws, tabs[0])
        for index in [0, 1, 0] {
            let target: NSButton! = tabs[index]
            let first = tabs[0]
            clip.scroll(to: NSMakePoint(NSMinX(target.frame) - NSMinX(first.frame), 0))
            check(
                NSMidX(glass.frame) == NSMidX(selected.frame) && NSHeight(glass.frame) == 30
                    && NSEqualRects(titleFrame, first.titleView.frame), "滚动悬停不移动选中标签的玻璃底层，关闭按钮不挤动标题")
            for button in tabs {
                let expected = button == target
                check(
                    button.hover == expected && button.closeButton.isHidden != expected,
                    "期望标签 \(index)，实际标签 \(button.tag) hover=\(button.hover) hidden=\(button.closeButton.isHidden) clip=\(clip.bounds) mouse=\(win.testMouse)"
                )
            }
        }
        let hoverFill: NSView! = tabs[0].fill
        check(
            waitFor(1) { () -> Bool in
                return hoverFill.alphaValue > 0 && (glass.isHidden || hoverFill.alphaValue < 0.5)
                    && tabs[1].fill.alphaValue == 0
            }, "快速悬停仅保留最后一个标签的淡色填充")
        let closeRest = buttonSnapshot(close)
        let addRest = buttonSnapshot(add)
        pointAtTab(win, ws, close)
        check(
            (closeRest != nil) && closeRest != buttonSnapshot(close) && (addRest == buttonSnapshot(add)),
            "只有鼠标下的关闭按钮显示圆形底色")
        pointAtTab(win, ws, tabs[0])
        check(closeRest == buttonSnapshot(close), "鼠标离开关闭按钮时立即清除圆形底色")
        pointAtTab(win, ws, add)
        check(!tabs[0].hover && close.isHidden && addRest != buttonSnapshot(add), "移到加号时只高亮新标签按钮")
        other.makeKeyAndOrderFront(nil)
        check(
            waitFor(3) { () -> Bool in
                return other.isKeyWindow
            } && !add.hover, "其他窗口获得焦点时清除加号的悬停状态")
        other.orderOut(nil)
        win.makeKeyAndOrderFront(nil)
        check(
            waitFor(3) { () -> Bool in
                return win.isKeyWindow
            }, "悬停测试窗口重新获得焦点")
        moveTabPointer(win, ws, NSMakePoint(10, 10))
        check(addRest == buttonSnapshot(add), "鼠标离开加号时立即清除圆形底色")
        check(win.firstResponder == focus, "滚动标签栏保留输入焦点")
    }
    cfg.setValueAt(["appearance"], value: originalTheme)
    verifyShellInput(win)
    other.close()
    ws.stop()
    win.close()
}
// Exercise the SSH pane lifecycle with a real private PTY and no network dependency.
@MainActor func paneMenu(_ pane: Terminal!) -> NSMenu? {
    let win: NSWindow! = pane.window
    let point: NSPoint = pane.convert(NSMakePoint(NSMidX(pane.bounds), NSMidY(pane.bounds)), to: nil)
    let hit: NSView! = win.contentView?.hitTest(win.contentView?.superview?.convert(point, from: nil) ?? point)
    check(hit == pane, "右击终端内容命中对应分屏")
    let event: NSEvent! = NSEvent.mouseEvent(
        with: NSEvent.EventType.rightMouseDown, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil, eventNumber: 0,
        clickCount: 1, pressure: 1)
    return hit.menu(for: event)
}
@MainActor func remoteMenu(_ pane: Terminal!) -> NSMenu? {
    return paneMenu(pane)?.item(withTitle: "连接 SSH 主机")?.submenu
}
@MainActor func tabTransferTest(_ cfg: Config) {
    let app = App(config: cfg, helper: URL(fileURLWithPath: "build/xst.app/Contents/Helpers/xst-settings.app"))
    let previousDelegate = NSApp.delegate
    let previousMenu = NSApp.mainMenu
    let fixture = NSApp as! FixtureApplication
    let requestedExit = fixture.requestedExit
    NSApp.delegate = app
    defer {
        for window in app.windows { window.close() }
        fixture.requestedExit = requestedExit
        NSApp.delegate = previousDelegate
        NSApp.mainMenu = previousMenu
    }
    let screen = NSScreen.main!.visibleFrame
    let left = NSMakeRect(screen.minX + 10, screen.midY - 120, 360, 260)
    let right = NSMakeRect(screen.maxX - 340, screen.midY - 120, 330, 260)
    let outside = NSMakePoint(screen.midX, screen.midY + 210)
    func drag(_ window: TerminalWindow, _ tab: SessionTab, to point: NSPoint,
              preview: Workspace? = nil, cancel: Bool = false) {
        window.makeKeyAndOrderFront(nil)
        pump(0.1)
        let ws = window.workspace!
        let start: NSPoint
        if ws._tabs.count == 1 {
            check(ws._strip?.isHidden != false && window.tabGrip?.window === window, "单标签隐藏标题并提供标题栏拖动入口")
            let grip = window.tabGrip!
            start = grip.convert(NSMakePoint(grip.bounds.midX, grip.bounds.midY), to: nil)
        } else {
            check(ws._strip?.isHidden == false && tab.button?.window === window, "多标签窗口显示可拖动标签")
            start = tabCenter(tab.button)
        }
        let end = window.convertPoint(fromScreen: point)
        tabMouse(window, .leftMouseDown, start, 1)
        tabMouse(window, .leftMouseDragged, end, 1)
        let badgeWindow = ws._tabBadge?.window
        check(badgeWindow !== window && badgeWindow?.isVisible == true && badgeWindow?.ignoresMouseEvents == true
              && badgeWindow?.frame.intersects(window.frame) == false, "胶囊跟随指针移出原窗口且不拦截鼠标")
        if let preview {
            check(preview.mergePreview?.window != nil && preview._tabs.count == 1 && window.isKeyWindow,
                  "悬停时目标显示合并预览，松手前未转移标签或焦点")
        }
        if cancel {
            tabMouse(window, .leftMouseDragged, window.convertPoint(fromScreen: outside), 1)
            check(preview?.mergePreview == nil, "离开目标后预览消失")
            tabMouse(window, .leftMouseDragged, end, 1)
            check(preview?.mergePreview != nil, "重新进入目标恢复预览")
            window.sendEvent(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
            check(preview?.mergePreview == nil && ws._tabBadge == nil, "Esc 立即清理合并预览和拖动胶囊")
            tabMouse(window, .leftMouseDragged, end, 1)
        }
        tabMouse(window, .leftMouseUp, end, 1)
        pump(0.1)
        check(preview?.mergePreview == nil && ws._tabBadge == nil && badgeWindow?.isVisible != true, "松手后无浮层残留")
    }
    app.newWindow(nil)
    let target = app.windows.last!
    let workspace = target.workspace!
    let original = workspace._tabs[0]
    target.setFrame(left, display: true)
    // Exercise the compact file action without opening a network connection.
    original.active.session.remoteHost = ["name": "test", "host": "test.invalid"]
    workspace.refreshTabs()
    let files = target.titlebarAccessoryViewControllers.compactMap { $0.view as? NSButton }
        .first { $0.action == #selector(Workspace.openRemoteFiles(_:)) }
    check(workspace._strip?.isHidden != false && files?.isHidden == false, "SSH 单标签隐藏自动标题，文件入口移至标题栏")
    original.active.session.remoteHost = nil
    workspace.refreshTabs()
    check(files?.isHidden == true && files?.superview === workspace, "退出 SSH 后收起标题栏文件入口")
    workspace.renameTab(nil)
    workspace._titleField.currentEditor()?.string = "Build"
    workspace.finishRename(true)
    check(workspace._strip?.isHidden == false && original.button?.title == "Build", "自定义标题后单标签显示名称")
    workspace.renameTab(nil)
    workspace._titleField.currentEditor()?.string = ""
    workspace.finishRename(true)
    target.makeFirstResponder(original.active)
    check(workspace._strip?.isHidden != false, "清空自定义标题后收起单标签栏")
    app.newWindow(nil)
    let source = app.windows.last!
    source.setFrame(right, display: true)
    let moving = source.workspace!._tabs[0]
    source.workspace!.splitRight(nil)
    let root = moving.root!
    let active = moving.active!
    let session = active.session
    check(terminalLeaves(root).count == 2 && workspace._strip?.isHidden != false && target.tabGrip?.window === target,
          "打开第二个窗口后首窗仍隐藏自动标题并显示拖动入口")
    drag(source, moving, to: outside)
    check(app.windows.count == 2 && source.workspace!._tabs == [moving], "单标签拖到空地保留原窗口")
    let body = NSMakePoint(left.midX, left.midY)
    drag(source, moving, to: body, preview: workspace, cancel: true)
    check(app.windows.count == 2 && workspace._tabs == [original] && source.firstResponder === active,
          "Esc 后继续移动再松手不合并，源窗口保留输入焦点")
    drag(source, moving, to: body, preview: workspace)
    check(app.windows == [target] && workspace._tabs == [original, moving] && target.firstResponder === active,
          "两个单标签窗口合并，源窗口关闭，目标末尾选中原分屏")
    verifyShellInput(target)
    drag(target, moving, to: outside)
    check(app.windows.count == 2 && workspace._tabs == [original] && target.firstResponder === original.active,
          "拆出独立窗口后原窗口保留相邻会话")
    let detached = app.windows.last!
    detached.setFrame(right, display: true)
    check(detached.workspace!._tabs == [moving] && moving.root === root && moving.active.session === session
          && detached.firstResponder === active, "拆出后原分屏树、会话与焦点保持不变")
    verifyShellInput(detached)
    let firstSlot = workspace.convert(NSMakePoint(workspace.bounds.midX / 2, workspace.bounds.maxY - tabBarHeight / 2), to: nil)
    drag(detached, moving, to: target.convertPoint(toScreen: firstSlot), preview: workspace)
    check(app.windows == [target] && workspace._tabs == [moving, original], "拖回标签栏按落点插入首位")
    session.send(Data("exit\r".utf8))
    check(waitFor(4) { terminalLeaves(moving.root).count == 1 && target.firstResponder === moving.active
        && moving.active !== active }, "跨窗转移后退出 shell 只关闭对应分屏并恢复焦点")
    verifyShellInput(target)
    NSLog("PASS 单标签窗口合并、分屏拆出与回拖、输入和退出回调")
}

@MainActor func paneContextMenuTest() {
    let dir: URL! = URL(fileURLWithPath: (NSTemporaryDirectory() as NSString).appendingPathComponent(UUID().uuidString))
    let cfg = Config(directory: dir)
    cfg.saveRemoteHosts([
        ["id": UUID().uuidString, "name": "测试主机", "host": "test.invalid"],
        ["id": UUID().uuidString, "name": "分组主机", "host": "app.invalid", "group": "开发"],
    ], replacing: [])
    let win: NSWindow! = NSWindow(
        contentRect: NSMakeRect(0, 0, 800, 480), styleMask: NSWindow.StyleMask.titled, backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    let ws: ContextMenuWorkspace! = ContextMenuWorkspace(config: cfg, shell: "/bin/sh")
    win.contentView = ws
    win.center()
    win.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    ws.newTab(nil)
    let original: Terminal! = win.firstResponder as? Terminal
    let menu = paneMenu(original)
    check(
        menu?.item(withTitle: "拷贝")?.target === original && menu?.item(withTitle: "粘贴")?.target === original,
        "上下文编辑操作指向命中的终端")
    check(
        menu?.item(withTitle: "设置")?.action == #selector(App.settings(_:))
            && menu?.item(withTitle: "设置分屏标题…")?.action == #selector(Workspace.renameContextPane(_:)),
        "右键菜单区分应用设置与分屏标题")
    menuAction(menu, "向右分屏")
    let other: Terminal! = win.firstResponder as? Terminal
    for name in ["向左分屏", "向右分屏", "向上分屏", "向下分屏"] {
        win.makeFirstResponder(other)
        menuAction(paneMenu(original), name)
        let added: Terminal! = win.firstResponder as? Terminal
        let a: NSRect = added.convert(added.bounds, to: nil)
        let b: NSRect = original.convert(original.bounds, to: nil)
        let positioned =
            (name == "向左分屏")
            ? NSMaxX(a) <= NSMinX(b)
            : (name == "向右分屏")
                ? NSMinX(a) >= NSMaxX(b) : (name == "向上分屏") ? NSMinY(a) >= NSMaxY(b) : NSMaxY(a) <= NSMinY(b)
        check(
            positioned && added.superview == original.superview && other.superview != original.superview,
            "在命中面板的正确一侧创建并聚焦新终端：".appending(name))
        win.makeFirstResponder(other)
        menuAction(paneMenu(added), "关闭当前终端")
        check((added.window == nil) && win.firstResponder == other && original.window == win, "关闭上下文目标保留活动的旁侧终端")
    }
    let file = dir.appendingPathComponent("typed").path
    original.session.send(String(format: "cat > \'%@\'\r", file).data(using: .utf8)!)
    check(
        waitFor(3) { () -> Bool in
            return FileManager.default.fileExists(atPath: file)
        }, "原终端正在运行交互程序")
    let group = remoteMenu(original)?.item(withTitle: "开发")?.submenu
    check(group?.items.map(\.title) == ["分组主机"], "已分组主机放入对应子菜单")
    menuAction(remoteMenu(original), "测试主机")
    var remote: Terminal! = win.firstResponder as? Terminal
    check(
        ws._tabs.count == 1 && (original.window == nil) && remote.window == win && other.window == win
            && remote.session.remoteHost?["name"] as? String == "测试主机" && (readFile(file) == ""),
        "SSH 只替换命中面板的显示，原程序未收到命令")
    ws.newTab(nil)
    let front: Terminal! = win.firstResponder as? Terminal
    remote.session.send("exit\r".data(using: .utf8)!)
    check(
        waitFor(4) { () -> Bool in
            return (remote.session.ended == nil)
        } && win.firstResponder == front, "后台标签 SSH 退出保留当前焦点")
    menuAction(ws.sessionMenu(), "上一个标签页")
    check(win.firstResponder == original && original.window == win && other.window == win, "回到后台恢复的原终端")
    original.session.send("kept\r\u{4}".data(using: .utf8)!)
    check(
        waitFor(3) { () -> Bool in
            return (readFile(file) == "kept\n")
        }, "恢复后继续使用同一个交互程序")
    menuAction(remoteMenu(original), "测试主机")
    remote = win.firstResponder as? Terminal
    menuAction(remoteMenu(remote), "测试主机")
    var nested: Terminal! = win.firstResponder as? Terminal
    remote.session.send("exit\r".data(using: .utf8)!)
    check(
        waitFor(3) { () -> Bool in
            return (remote.session.ended == nil)
        } && win.firstResponder == nested, "被覆盖的 SSH 退出时不会抢占仍在使用的终端")
    menuAction(paneMenu(nested), "关闭当前终端")
    check(nested.window === win, "关闭 SSH 前保留原会话")
    waitForSheetButton(win, "仍然关闭")?.performClick(nil)
    check(waitFor(3) { nested.window == nil }, "确认后关闭 SSH")
    check(
        (original.session.workingDirectory == nil) && (nested.session.workingDirectory == nil)
            && win.firstResponder == other, "关闭整块面板释放覆盖中的 SSH 及原始 PTY")
    menuAction(paneMenu(other), "向右分屏")
    let endingShell: Terminal! = win.firstResponder as? Terminal
    menuAction(remoteMenu(endingShell), "测试主机")
    remote = win.firstResponder as? Terminal
    menuAction(remoteMenu(remote), "测试主机")
    nested = win.firstResponder as? Terminal
    win.makeFirstResponder(other)
    endingShell.session.send("exit\r".data(using: .utf8)!)
    check(
        waitFor(3) { () -> Bool in
            return (endingShell.session.ended == nil)
        }, "覆盖期间退出的底层 shell 已回收")
    nested.session.send("exit\r".data(using: .utf8)!)
    check(
        waitFor(3) { () -> Bool in
            return remote.window == win
        } && win.firstResponder == other, "非活动分屏恢复上一层连接且不影响旁侧焦点")
    remote.session.send("exit\r".data(using: .utf8)!)
    check(
        waitFor(3) { () -> Bool in
            return (remote.window == nil)
        } && (endingShell.window == nil) && win.firstResponder == other, "没有存活的前一会话时移除该分屏，不恢复已退出的 shell")
    ws.stop()
    win.close()
    try! FileManager.default.removeItem(at: dir)
}
@MainActor func dragPaneTo(_ source: Terminal!, _ target: Terminal!, _ x: CGFloat, _ y: CGFloat) {
    let win: NSWindow! = source.window
    win.contentView?.layoutSubtreeIfNeeded()
    if !win.isKeyWindow {
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    check(
        waitFor(3) { () -> Bool in
            return win.isKeyWindow == true && win.occlusionState.contains(.visible) && firstPaintedRow(source) != nil
                && firstPaintedRow(target) != nil
        }, "拖动窗口可见且两侧终端已绘制")
    pump(0.05)
    let start: NSPoint = source.convert(
        NSMakePoint(NSMidX(source.bounds), NSMaxY(source.bounds) - (source.paneTitle?.isEmpty == false ? 14 : 6)),
        to: nil)
    let end: NSPoint = target.convert(NSMakePoint(NSWidth(target.bounds) * x, NSHeight(target.bounds) * y), to: nil)
    let workspace: Workspace! = win.contentView as? Workspace
    let original: NSRect = source.frame
    let destination: NSRect = target.frame
    tabMouse(win, NSEvent.EventType.leftMouseDown, start, 1)
    check((workspace._paneBadge == nil), "单击和双击手柄不会显示胶囊")
    tabMouse(win, NSEvent.EventType.leftMouseDragged, NSMakePoint(start.x + 4, start.y), 1)
    check(workspace._paneBadge != nil && (workspace._panePreview == nil), "达到四点门槛后显示胶囊，仍在原分屏时不显示落点")
    let middle: NSPoint = target.convert(NSMakePoint(NSMidX(target.bounds), NSMidY(target.bounds)), to: nil)
    tabMouse(win, NSEvent.EventType.leftMouseDragged, middle, 1)
    let initialPreview: NSView! = workspace._panePreview
    let entry: CAAnimationGroup! = initialPreview.layer?.animation(forKey: "xst.drop") as? CAAnimationGroup
    check(
        xMotionEnabled() ? entry.animations?.count == 1 && abs(entry.duration - 0.12) < 0.001 : (entry == nil),
        "进入目标时仅淡入高亮，减少动效时立即显示")
    tabMouse(win, NSEvent.EventType.leftMouseDragged, end, 1)
    let preview: NSView! = workspace._panePreview
    let move: CAAnimationGroup! = preview.layer?.animation(forKey: "xst.drop") as? CAAnimationGroup
    check(
        preview == initialPreview && abs(preview.layer!.opacity - 0.18) < 0.001
            && (!xMotionEnabled() || move.animations?.count == ((x == 0.5 && y == 0.5) ? 1 : 3)),
        "同一分屏内从中央移到边缘时复用高亮层并过渡位置和尺寸")
    let badge: NSView! = workspace._paneBadge
    let region: NSRect = preview.convert(preview.bounds, to: target)
    var expected: NSRect = target.bounds
    if x != 0.5 {
        expected.size.width /= 2
    }
    if y != 0.5 {
        expected.size.height /= 2
    }
    if x > 0.5 {
        expected.origin.x += expected.size.width
    }
    if y > 0.5 {
        expected.origin.y += expected.size.height
    }
    check(
        preview != nil && NSContainsRect(target.bounds, region) && abs(NSMidX(region) - NSMidX(expected)) <= 1
            && abs(NSMidY(region) - NSMidY(expected)) <= 1 && abs(NSWidth(region) - NSWidth(expected) + 8) <= 1
            && abs(NSHeight(region) - NSHeight(expected) + 8) <= 1 && preview.layer?.borderWidth == 0
            && (preview.hitTest(preview.frame.origin) == nil), "中央高亮整个目标，四边仅高亮目标对应半区")
    check(
        badge != nil && NSHeight(badge.frame) == 30 && NSWidth(badge.frame) <= 220
            && NSContainsRect(badge.superview!.bounds, badge.frame) && (badge.hitTest(badge.frame.origin) == nil)
            && NSEqualRects(source.frame, original) && NSEqualRects(target.frame, destination),
        "玻璃胶囊跟手且不越界，拖动期间不改变真实终端尺寸")
    let startRect: NSRect = source.convert(source.bounds, to: workspace)
    tabMouse(win, NSEvent.EventType.leftMouseUp, end, 1)
    workspace.layoutSubtreeIfNeeded()
    check((workspace._panePreview == nil) && (workspace._paneBadge == nil), "松手移除高亮和胶囊")
    // Occluded terminals release their backing layers. Only drag after the
    let finalRect: NSRect = source.convert(source.bounds, to: workspace)
    // test window is visible and AppKit has restored both surfaces.
    let placement: CAAnimation! = source.layer?.animation(forKey: "xst.place")
    check(
        (xMotionEnabled() && !NSEqualRects(startRect, finalRect))
            ? placement != nil && abs(placement.duration - 0.2) < 0.001 : (placement == nil),
        "确认换位后分屏从原位置过渡，原位或减少动效时立即完成")
    check(win.firstResponder == source, "拖动后焦点跟随原会话")
}
@MainActor func editPaneByDoubleClick(_ ws: Workspace!, _ pane: Terminal!) -> NSTextView? {
    let beforeEdit: NSRect = pane.frame
    let point: NSPoint = pane.convert(
        NSMakePoint(NSMidX(pane.bounds), NSMaxY(pane.bounds) - (pane.paneTitle?.isEmpty == false ? 14 : 6)), to: nil)
    for clicks in 1...2 {
        tabMouse(pane.window, NSEvent.EventType.leftMouseDown, point, clicks)
        if clicks == 1 {
            tabMouse(pane.window, NSEvent.EventType.leftMouseDragged, NSMakePoint(point.x + 3, point.y + 1), clicks)
            tabMouse(pane.window, NSEvent.EventType.leftMouseDragged, NSMakePoint(point.x - 2, point.y), clicks)
            check((ws._paneBadge == nil) && (ws._panePreview == nil), "双击时轻微往返抖动不触发拖动反馈")
        }
        tabMouse(pane.window, NSEvent.EventType.leftMouseUp, point, clicks)
    }
    pump(0.05)
    let field: NSTextField! = ws._paneTitleField
    let editor: NSTextView! = field.currentEditor() as? NSTextView
    let well: NSBox! = ws._paneTitleWell
    check(NSEqualRects(beforeEdit, pane.frame), "编辑标题不改变分屏宽度或位置")
    let editRect: NSRect = editor.convert(editor.bounds, to: pane)
    check(
        well.borderWidth == 0 && NSHeight(well.frame) == 24 && abs(NSMidY(editRect) - NSMidY(pane.paneTitleRect)) <= 1,
        "编辑文字、光标与分屏标题垂直居中")
    check(
        editor != nil && pane.window?.firstResponder == editor && NSContainsRect(pane.bounds, well.frame),
        "双击手柄或标题后原位编辑，输入框保持焦点且位于分屏内")
    check(
        editor.string == (pane.paneTitle ?? "")
            && NSEqualRanges(editor.selectedRange, NSMakeRange(0, editor.string.utf16.count)), "默认全选已有分屏标题")
    return editor
}
@MainActor func closeDustTest(_ cfg: Config) {
    let win = XSTWindow(contentRect: NSMakeRect(0, 0, 740, 460), styleMask: [.titled, .closable],
                        backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    win.dialogConfig = cfg
    let ws = Workspace(config: cfg, shell: "/bin/zsh")!
    ws.wantsLayer = true
    win.contentView = ws
    win.center()
    win.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    ws.newTab(nil)
    defer { ws.stop(); win.close() }
    let enabled = xMotionEnabled() && !ProcessInfo.processInfo.isLowPowerModeEnabled
    func dust(_ window: NSWindow) -> [CALayer] {
        window.contentView?.layer?.sublayers?.filter { $0.name == "xst.closeDust" } ?? []
    }
    func close(_ panel: DockPanel) {
        let button = panel.subviews.compactMap { $0 as? NSButton }.first { $0.action == NSSelectorFromString("hidePanel") }!
        button.performClick(nil)
    }
    ws.newTab(nil)
    check(waitFor(4) { ws._tabs.count == 2 && ws.runningPrograms().isEmpty }, "两个标签已就绪")
    ws._tabs[1].button.closeFromButton(nil)
    check(ws._tabs.count == 1 && dust(win).count == (enabled ? 1 : 0), "标签立即关闭，减少动效时无粒子")
    ws.toggleMonitor(nil)
    let panel = ws.monitor!
    pump(0.22)
    close(panel)
    check(ws.monitor == nil && panel.handle == nil, "关闭立即停止采集")
    check(dust(win).count == (enabled ? 1 : 0), "面板粒子不叠加")
    if enabled { check(panel.surface?.dissolving == true, "停靠面板保留玻璃") }
    pump(0.75)
    check(dust(win).isEmpty && panel.window == nil, "面板粒子自动回收")
    ws.toggleOTP(nil)
    let otp = ws.otpPanel!
    otp.detach()
    let floating = otp.floating!
    pump(0.25)
    close(otp)
    check(ws.otpPanel == nil && (!floating.isVisible || floating.ignoresMouseEvents), "关闭浮层立即释放交互")
    if enabled { check(otp.surface?.dissolving == true, "浮动面板保留玻璃") }
    check(waitFor(1) { !floating.isVisible && dust(floating).isEmpty }, "浮层消散结束后回收")
    let dialog = GlassDialog("关于 xst", detail: "版本 0.1", branded: true)
    dialog.addButton(withTitle: "关闭")
    dialog.present(on: win)
    let dismiss = waitForSheetButton(win, "关闭")!
    NSApp.sendAction(dismiss.action!, to: dismiss.target, from: dismiss)
    if enabled {
        check(dialog.sheetParent === win && dialog.animationBehavior == .none
            && dialog.contentView?.layer?.mask is CAGradientLayer, "玻璃弹窗使用原位遮罩，不叠加原生滑出")
    }
    if enabled {
        pump(0.24)
        check(dialog.alphaValue == 1 && dust(win).first?.contents != nil, "玻璃仍然可见且只绘制已脱离的粒子")
    }
    check(waitFor(2) { win.attachedSheet == nil }, "粒子完成后释放弹窗")
    check(waitFor(1) { dust(win).isEmpty }, "弹窗动画完成后无残留")
    let previous = cfg.values["closeParticles"]
    cfg.setValueAt(["closeParticles"], value: false)
    ws.toggleMonitor(nil)
    close(ws.monitor!)
    check(ws.monitor == nil && dust(win).isEmpty, "关闭消散开关后不再创建动画图层")
    cfg.setValueAt(["closeParticles"], value: previous)
    NSLog("PASS 关闭动效与回收")
}

@MainActor func closeGuardTest(_ cfg: Config) {
    let win = XSTWindow(contentRect: NSMakeRect(0, 0, 560, 320), styleMask: [.titled, .closable],
                        backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    win.dialogConfig = cfg
    let ws = Workspace(config: cfg, shell: "/bin/zsh")!
    win.contentView = ws
    win.center()
    win.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    ws.newTab(nil)
    defer { ws.stop(); win.close() }
    let pane = win.firstResponder as! Terminal
    check(waitFor(5) { firstPaintedRow(pane) != nil && ws.runningPrograms().isEmpty }, "空闲 shell 不提示")
    pane.session.send(Data(" /bin/sleep 60\r".utf8))
    check(waitFor(4) { ws.runningPrograms().contains { $0.hasPrefix("sleep") } }, "识别前台任务")
    check(waitFor(4) { win.title == "sleep ~" }, "无输出的前台程序也更新标题，省略参数")
    ws.splitRight(nil)
    let other = win.firstResponder as! Terminal
    check(waitFor(4) { win.title == "zsh ~" }, "切换分屏后标题跟随空闲 shell")
    check(waitFor(5) { firstPaintedRow(other) != nil && other.session.runningPrograms.isEmpty }, "新分屏空闲")
    ws.closePane(nil)
    check(other.window == nil && win.attachedSheet == nil, "只关闭空闲分屏不受其他任务影响")
    check(waitFor(4) { win.title == "sleep ~" }, "关闭分屏后恢复前台程序标题")
    check(cfg.values["confirmRunningPrograms"] as? Bool == true, "关闭提醒默认开启")
    cfg.setValueAt(["confirmRunningPrograms"], value: false)
    check(ws.runningPrograms().isEmpty && !pane.session.runningPrograms.isEmpty, "关闭提醒不影响任务")
    cfg.setValueAt(["confirmRunningPrograms"], value: true)
    ws.closeTab(nil)
    let cancel = waitForSheetButton(win, "取消")!
    check(cancel.keyEquivalent == "\r", "回车默认取消关闭")
    cancel.performClick(nil)
    check(waitFor(3) { win.attachedSheet == nil && !ws.runningPrograms().isEmpty }, "取消保留进程")
    pane.session.send(Data([3]))
    check(waitFor(4) { ws.runningPrograms().isEmpty && win.title == "zsh ~" }, "前台程序退出后恢复 shell 标题")
    pane.session.send(Data(" /bin/sleep 60 & /bin/sleep 61\r".utf8))
    check(waitFor(4) { ws.runningPrograms().filter { $0.hasPrefix("sleep") }.count == 2 }, "汇总前后台任务")
    ws.closePane(nil)
    waitForSheetButton(win, "仍然关闭")?.performClick(nil)
    check(waitFor(3) { ws._tabs.isEmpty }, "确认后关闭目标")
    NSLog("PASS 空闲分屏、运行程序、取消和确认关闭")
}

@MainActor func webLinkTest(_ cfg: Config) {
    final class LinkWindow: XSTWindow {
        var pointer = NSPoint.zero
        override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
    }
    let window = LinkWindow(contentRect: NSMakeRect(0, 0, 560, 210), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let term = Terminal(config: cfg, session: Session())
    var opened: URL?
    term.openWebLink = { opened = $0 }
    window.contentView = term
    window.center()
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(term)
    NSApp.activate(ignoringOtherApps: true)
    defer { window.close() }
    check(waitFor(3) { window.isKeyWindow }, "链接测试窗口已激活")
    let url = "http://127.0.0.1:8000/docs"
    term.consume(Data("Server started at http://127.0.0.1:8000\r\nDocs: \(url)\r\n".utf8))
    term.paintTerminal()
    func point(_ column: Int) -> NSPoint {
        term.convert(NSPoint(x: 12 + CGFloat(column) * term._cw + 1, y: term.bounds.height - term.topInset - 1.5 * term._ch), to: nil)
    }
    func mouse(_ type: NSEvent.EventType, _ column: Int, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point(column), modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    window.pointer = point(8)
    term.updateDirectoryCursor([])
    check(NSCursor.current == .iBeam, "普通悬停保留文本光标")
    term.mouseDown(with: mouse(.leftMouseDown, 6))
    term.mouseDragged(with: mouse(.leftMouseDragged, 10))
    term.mouseUp(with: mouse(.leftMouseUp, 10))
    check(opened == nil && term.selectionText() == "http", "普通拖选网址不跳转")
    term.updateDirectoryCursor(.command)
    check(NSCursor.current == .pointingHand, "按住 Command 才显示手形")
    term.mouseDown(with: mouse(.leftMouseDown, 8, .command))
    check(opened?.absoluteString == url, "Command 单击保留端口和路径")
    term.updateDirectoryCursor([])
    check(NSCursor.current == .iBeam, "松开 Command 恢复文本光标")
    NSLog("PASS 终端网址、修饰键与拖选")
}

@MainActor func commandLoginTest(_ cfg: Config, _ dir: URL) {
    let window = XSTWindow(
        contentRect: NSMakeRect(0, 0, 560, 320), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.dialogConfig = cfg
    window.isReleasedWhenClosed = false
    let ws = Workspace(config: cfg, shell: "/bin/zsh")!
    window.contentView = ws
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    ws.newTab(nil)
    defer { ws.stop(); window.close() }
    let pane = window.firstResponder as! Terminal
    var files: NSButton? {
        ws.subviews.compactMap { $0 as? NSButton }.first { $0.action == #selector(Workspace.openRemoteFiles(_:)) }
    }
    check(waitFor(4) { firstPaintedRow(pane) != nil } && files?.isHidden != false, "本地单标签隐藏文件入口")
    let paths = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":") ?? []
    if let node = paths.map({ String($0) + "/node" }).first(where: FileManager.default.isExecutableFile(atPath:)) {
        let script = dir.appendingPathComponent("claude")
        let source = """
            process.chdir('/private/tmp')
            process.stdin.once('data', () => {
                process.title = 'claude'
                process.chdir('/')
                process.stdout.write('ready')
            })
            process.stdin.resume()
            """
        check(writeFile(source, script), "准备本地 Node 入口")
        pane.session.send(Data(" '\(node)' '\(script.path)' --example\r".utf8))
        check(waitFor(5) { window.title == "claude /p/tmp" }, "Node 显示入口名和自身目录，不显示参数")
        pane.session.send(Data("run\r".utf8))
        check(waitFor(4) { window.title == "claude /" }, "Node 改写 process.title 后保留程序名并更新路径")
        pane.session.send(Data([3]))
        check(waitFor(4) { window.title == "zsh ~" }, "退出 Node 后恢复 shell 的目录")
        NSLog("PASS Node 入口与前台工作目录")
    }
    let socketFD = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(socketFD) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var size = socklen_t(MemoryLayout.size(ofValue: address))
    let bound = withUnsafeMutablePointer(to: &address) { addr in
        addr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(socketFD, $0, size) == 0 && getsockname(socketFD, $0, &size) == 0
        }
    }
    check(bound && listen(socketFD, 1) == 0, "启动本机 SSH 识别测试监听")
    let port = UInt16(bigEndian: address.sin_port)
    pane.session.send(Data(" /usr/bin/ssh -F /dev/null -p \(port) -l tester 127.0.0.1\r".utf8))
    check(waitFor(5) { files?.isHidden == false && files?.isEnabled == true && pane.commandLogin?.port == port
        && pane.commandLogin?.destination == "tester@127.0.0.1" }, "前台 ssh 命令显示 SFTP 入口并保留用户和端口")
    check(waitFor(2) { window.title == "127.0.0.1" }, "未收到远程提示符时显示 SSH 目标主机")
    let login = pane.commandLogin!
    check(ws.monitorSession === login && ws.monitorSessions.contains { $0 === login }
        && login.monitorName == "tester@127.0.0.1 · \(port)", "监控主机列表包含命令行登录和自定义端口")
    ws.renameTab(nil)
    (window.firstResponder as? NSTextView)?.string = "Custom SSH"
    ws.finishRename(true)
    window.makeFirstResponder(pane)
    ws.splitRight(nil)
    check(waitFor(2) { files?.isHidden == true && window.firstResponder !== pane }, "自定义标题下新建本地分屏隐藏入口")
    window.makeFirstResponder(pane)
    check(waitFor(2) { files?.isHidden == false }, "切回命令行 SSH 分屏恢复入口")
    pane.session.send(Data([3]))
    check(waitFor(4) { files?.isHidden != false && pane.commandLogin == nil }, "退出 ssh 后隐藏 SFTP 入口")
    check(ws.monitorSession == nil && ws.monitorSessions.isEmpty, "退出命令行 SSH 后移除监控目标")
    check(window.title == "Custom SSH", "切换分屏和退出 SSH 均保留手动标题")
    ws.renameTab(nil)
    ws._titleField.currentEditor()?.string = "  "
    ws.finishRename(true)
    check(waitFor(2) { window.title == "zsh ~" }, "清空手动标题后恢复当前 shell 与路径")
}

@MainActor func toolPanelsTest(_ cfg: Config) {
    func sample(_ cpu: Double?) -> ResourceSample {
        ResourceSample(
            name: "test", system: "Alibaba Cloud Linux 4.0.5 (OpenAnolis Edition)", arch: "x86_64", model: "AMD EPYC",
            cores: 4, uptime: 60, cpu: cpu, temperature: nil, load: nil, network: nil, io: nil,
            memory: 1024, available: 768, swap: 0, swap_free: 0, disks: [], addresses: [])
    }
    let linux = sample(0.2)
    check(linux.cpuText == "0.2%" && sample(0.05).cpuText == "<0.1%" && sample(0).cpuText == "0%"
        && sample(nil).cpuText == "—", "区分低负载、空闲和首轮未采样")
    for width: CGFloat in [216, 246, 388] {
        let lines = linux.systemLines(width: width)
        check(lines.joined(separator: " ").replacingOccurrences(of: "  ·  ", with: " ") == linux.system + " " + linux.arch
            && lines.allSatisfy { $0.size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)]).width <= width },
            "窄面板完整显示系统版本和架构")
    }
    let window = XSTWindow(
        contentRect: NSMakeRect(0, 0, 840, 480), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.dialogConfig = cfg
    window.isReleasedWhenClosed = false
    let ws = Workspace(config: cfg, shell: "/bin/zsh")!
    window.contentView = ws
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    ws.newTab(nil)
    let menu = ws.sessionMenu()
    let pane = window.firstResponder as! Terminal
    check(
        waitFor(4) {
            if !window.isKeyWindow {
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
            return window.isKeyWindow && window.occlusionState.contains(.visible) && firstPaintedRow(pane) != nil
        }, "工具面板测试窗口可见")
    let full = pane.frame.width
    func checkTools(_ monitor: Bool, _ otp: Bool) {
        for (selector, enabled) in [
            (#selector(Workspace.toggleMonitor(_:)), monitor), (#selector(Workspace.toggleOTP(_:)), otp),
        ] {
            let item = menu.items.first { $0.action == selector }!
            check(ws.validateMenuItem(item) && item.state == (enabled ? .on : .off), "勾选状态必须对应已打开的工具")
        }
    }
    checkTools(false, false)
    check(toolDockZone(1137, 1005, 1283, 1287, 1) == ToolDockRight, "右侧距边缘 150 pt 的标题拖动点")
    check(toolDockZone(210, 42, 320, 1020, 1) == ToolDockLeft, "浮层左边先抵达吸附区")
    check(toolDockZone(320, 42, 600, 640, 1) == ToolDockNone, "宽浮层不占用窗口中央自由拖动区")
    check(toolDockZone(-55, -160, 118, 840, 1) == ToolDockNone, "窗口外不扩大吸附区")
    shortcut(menu, window, "M", [.command, .shift], 46)
    let panel = ws.monitor!
    checkTools(true, false)
    check(!panel.hasTabs && ws.otpPanel == nil, "单独打开监控时只显示监控")
    check(panel.surface?.material.isHidden == WindowTheme(cfg.colors()).solid, "玻璃材质遵循辅助功能")
    check((panel.surface?.layer?.animation(forKey: "xst.tool") != nil) == xMotionEnabled(), "面板打开动效遵循系统设置")
    check(waitFor(6) { panel.sample?.cpu != nil && panel.sample?.network != nil }, "资源监控采集本机 CPU 和网络")
    check(panel.sample!.memory > 0 && panel.sample!.uptime > 0 && pane.frame.width < full, "停靠面板留出终端宽度")
    check(panel.sample?.memoryUsage.map { (0...100).contains($0) } == true, "运行内存百分比范围")
    if let t = panel.sample?.temperature { check(t > 0 && t <= 150, "CPU 温度为有效读数") }
    func drag(_ tool: DockPanel, _ destination: NSPoint, from anchor: NSPoint = NSPoint(x: 108, y: 20)) {
        if !window.isKeyWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            pump(0.1)
        }
        let source = tool.window!
        let start = tool.convert(anchor, to: nil)
        let end = source.convertPoint(fromScreen: window.convertPoint(toScreen: destination))
        for type in [NSEvent.EventType.leftMouseUp, .leftMouseDragged] {
            let event = NSEvent.mouseEvent(
                with: type, location: end, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: source.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            NSApp.postEvent(event, atStart: true)
        }
        let hit = source.contentView!.hitTest(source.contentView!.superview!.convert(start, from: nil))
        check(hit === tool, "面板标题区域命中真实面板")
        tabMouse(source, .leftMouseDown, start, 1)
        pump(0.15)
    }
    check(
        panel.pointer(at: NSPoint(x: 108, y: 20)) == .openHand && panel.pointer(at: NSPoint(x: 22, y: 20)) == .arrow,
        "标题显示拖动光标，切换按钮不触发拖动")
    let handle = panel.handle
    drag(panel, NSPoint(x: 260, y: 320))
    check(panel.detached && panel.window !== window && pane.frame.width == full && handle == panel.handle, "拖出监控保留采集")
    drag(panel, NSPoint(x: 690, y: 310), from: NSPoint(x: 132, y: 20))
    check(!panel.detached && pane.frame.width < full && handle == panel.handle, "拖到右侧吸附监控")
    drag(panel, NSPoint(x: 150, y: 310))
    check(panel.side == .left && !panel.detached && pane.frame.width < full && panel.surface!.frame.minX == 6, "左缘停靠")
    let oldWidth = panel.frame.width
    drag(panel, NSPoint(x: oldWidth + 46, y: 180), from: NSPoint(x: oldWidth - 2, y: 90))
    check(panel.panelWidth > oldWidth && panel.frame.height == ws.bounds.height - 12, "左侧只调宽度")
    drag(panel, NSPoint(x: 828, y: 285))
    check(panel.side == .right && !panel.detached, "从左侧直接吸附到右边")
    let vault = OTPVault.shared
    let uri = "otpauth://totp/Test%3Adev?secret=JBSWY3DPEHPK3PXP&algorithm=SHA256&digits=8&period=45"
    let account = OTPAccount.link(uri)!
    let qr = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(uri.utf8)])!.outputImage!
        .transformed(by: CGAffineTransform(scaleX: 6, y: 6))
    let file = cfg.fileURL.deletingLastPathComponent().appendingPathComponent("sample-otp.png")
    try! CIContext().writePNGRepresentation(of: qr, to: file, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    check(OTPAccount.image(file) == account, "二维码与链接导入相同")
    try! FileManager.default.removeItem(at: file)
    var fixture = account
    fixture.counter = 4
    check(vault.save([fixture]), "独立测试钥匙串")
    vault.reload()
    check(vault.accounts == [fixture], "OTP 参数回读")
    check(
        waitFor(3) {
            if !window.isKeyWindow { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
            return window.isKeyWindow
        }, "OTP 快捷键前窗口恢复焦点")
    shortcut(menu, window, "K", [.command, .shift], 40)
    guard let otp = ws.otpPanel else { fatalError("OTP 快捷键未打开面板") }
    checkTools(true, true)
    check(panel.isHidden && panel.handle == nil && otp.hasTabs, "切换到动态口令后停止监控，两工具仍然勾选")
    let button = otp.scroll.documentView!.subviews.compactMap { $0 as? NSButton }.first!
    button.performClick(nil)
    let board = NSPasteboard(name: .init("xst-otp-test-" + String(getpid())))
    check(board.string(forType: .string) == fixture.code(at: 0) && vault.accounts[0].counter == 4, "单击只复制口令，不推进 HOTP")
    var last = fixture
    last.name = "Third"
    last.counter = 7
    let original = [fixture, account, last]
    check(vault.save(original), "保存排序用的测试账号")
    otp.refresh()
    pump(0.2)
    func moveAccount(_ from: Int, _ to: Int, cancel: Bool = false) {
        let host = otp.window!
        let list = otp.scroll.documentView!
        let cards = list.subviews.compactMap { $0 as? NSButton }.filter { !($0 is CircularIconButton) }
        let card = cards[from]
        let start = card.convert(NSPoint(x: 124, y: 48), to: nil)
        let end = cards[to].convert(NSPoint(x: 124, y: 48), to: nil)
        check(otp.pointer(at: otp.convert(start, from: nil)) == .openHand, "OTP 卡片悬停显示可拖动指针")
        let more = list.subviews.compactMap { $0 as? CircularIconButton }[from]
        check(otp.pointer(at: more.convert(NSPoint(x: 14, y: 14), to: otp)) == .arrow, "更多菜单不触发拖动")
        let finish =
            cancel
            ? NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: host.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
            : NSEvent.mouseEvent(
                with: .leftMouseUp, location: end, modifierFlags: [], timestamp: 0, windowNumber: host.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 0)!
        NSApp.postEvent(finish, atStart: true)
        if from != to {
            let movement = NSEvent.mouseEvent(
                with: .leftMouseDragged, location: end, modifierFlags: [], timestamp: 0,
                windowNumber: host.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            NSApp.postEvent(movement, atStart: true)
        }
        tabMouse(host, .leftMouseDown, start, 1)
        pump(0.18)
    }
    let unchanged = board.changeCount
    moveAccount(2, 0)
    vault.reload()
    check(vault.accounts == [last, fixture, account] && board.changeCount == unchanged, "第三项拖到首位后顺序持久化，未触发复制")
    otp.refresh()
    pump(0.15)
    moveAccount(0, 2, cancel: true)
    check(vault.accounts == [last, fixture, account] && board.changeCount == unchanged, "Esc 取消移动")
    moveAccount(0, 0)
    check(board.string(forType: .string) == last.code(at: 0) && vault.accounts[0].counter == 7, "排序后点击复制正确账号且不推进计数")
    let copied = board.changeCount
    drag(otp, NSPoint(x: 250, y: 330))
    check(otp.detached && !panel.isHidden, "动态口令可独立浮动并显示停靠的资源监控")
    check(!panel.hasTabs && !otp.hasTabs, "拆出后双方无另一工具的入口")
    moveAccount(0, 2)
    check(vault.accounts == original && board.changeCount == copied && otp.detached,"浮动面板可向下排序，不移动面板")
    board.releaseGlobally()
    check(vault.save([]), "回收测试凭据")
    let initial = otp.frame.size
    let corner = NSPoint(x: initial.width - 2, y: initial.height - 2)
    let end = window.convertPoint(fromScreen: otp.window!.convertPoint(toScreen: otp.convert(corner, to: nil)))
    drag(otp, NSPoint(x: end.x + 42, y: end.y - 24), from: corner)
    check(otp.frame.width == initial.width + 42 && otp.frame.height == initial.height + 24, "浮层拖右下角调整宽高")
    guard let floating = otp.floating else { fatalError("OTP 浮层丢失") }
    for data in [nil, account] {
        otp.edit(data, index: nil)
        guard let editor = floating.dialog else { fatalError("缺少浮层口令表单") }
        let controls = editor.accessoryView!.subviews
        let fields = controls.compactMap { $0 as? XSTCapsuleField }
        let field = fields.first!
        let well = controls.compactMap { $0 as? NSBox }.first!
        let key = well.contentView!.subviews.compactMap { $0 as? NSSecureTextField }.first!
        check(
            key.frame.height == key.intrinsicContentSize.height && abs(key.frame.midY - well.bounds.midY) <= 0.5,
            "密钥按原生单行高度垂直居中")
        for input in fields.reversed() {
            let line = input.cell!.drawingRect(forBounds: input.bounds)
            check(abs(line.midY - input.bounds.midY) <= 0.5, "账号和周期使用居中的单行文字区域")
            check(editor.makeFirstResponder(input), "表单允许切换焦点")
            let active = input.currentEditor()!
            let editing = input.convert(active.bounds, from: active)
            check(abs(editing.midY - line.midY) <= 0.5, "聚焦前后文字中线一致")
        }
        check(
            waitFor(2) { editor.isVisible && editor.firstResponder is NSTextView && field.currentEditor() != nil },
            "浮动口令表单可输入 \(String(describing:editor.firstResponder))")
        check(
            editor.parent === floating && floating.attachedSheet == nil
                && floating.contentView!.layer?.masksToBounds == true
                && floating.contentView!.layer!.cornerRadius == 16, "无系统直角遮罩，保留父面板圆角")
        if #available(macOS 26, *) {
            check(
                (editor.surface.backdrop as? NSGlassEffectView)?.style == .regular
                    && editor.surface.backdrop.isHidden == WindowTheme(cfg.colors()).solid, "添加和编辑弹窗使用实时液态玻璃")
        }
        editor.cancelOperation(nil)
        check(floating.dialog == nil && floating.contentView!.subviews.count == 1, "取消后移除遮罩")
    }
    drag(otp, NSPoint(x: 8, y: 300))
    check(
        otp.side == .left && panel.side == .right && !panel.isHidden && !otp.isHidden && !panel.hasTabs && !otp.hasTabs,
        "两侧独立停靠")
    let paneRect = pane.convert(pane.bounds, to: ws)
    check(
        paneRect.minX >= otp.surface!.frame.maxX && paneRect.maxX <= panel.surface!.frame.minX && paneRect.width >= 140,
        "默认窗口两侧停靠不遮挡正文")
    window.setContentSize(NSMakeSize(1020, 580))
    ws.layoutSubtreeIfNeeded()
    check(otp.frame.height == 568 && panel.frame.height == 568 && pane.frame.width < 500, "两侧高度自适应，中间留给终端")
    drag(otp, NSPoint(x: 1012, y: 300))
    check(!otp.detached && panel.isHidden && panel.hasTabs && otp.hasTabs, "同侧合并成选项卡")
    ws.showTool(otp: false)
    check(!panel.isHidden && otp.isHidden, "合并后可切回资源监控")
    panel.toggleDock()
    check(!panel.hasTabs && !otp.hasTabs, "从合并面板拆出监控")
    otp.toggleDock()
    check(otp.frame.size == NSMakeSize(initial.width + 42, initial.height + 24), "重新浮动保留上次大小")
    otp.detach(joining: panel.floating)
    check(panel.floating === otp.floating && panel.isHidden && otp.hasTabs, "两块浮层可合并")
    otp.toggleDock()
    check(!otp.detached && !panel.isHidden && !otp.hasTabs, "浮层拆分后入口随之移除")
    panel.toggleDock()
    check(!panel.detached && panel.hasTabs && otp.isHidden, "按钮吸附重新合并")
    checkTools(true, true)
    ws.toggleOTP(nil)
    checkTools(true, false)
    check(ws.otpPanel == nil && !panel.hasTabs && !panel.isHidden, "取消勾选后台口令，删除口令标签")
    ws.toggleOTP(nil)
    ws.toggleMonitor(nil)
    checkTools(false, true)
    check(ws.monitor == nil && ws.otpPanel?.hasTabs == false, "只勾选动态口令时不显示监控入口")
    ws.toggleOTP(nil)
    checkTools(false, false)
    check(ws.otpPanel == nil && pane.frame.width == ws.bounds.width, "全部取消后恢复终端宽度")
    ws.toggleMonitor(nil)
    let reopened = ws.monitor!
    window.setContentSize(NSMakeSize(320, 220))
    window.contentView?.layoutSubtreeIfNeeded()
    check(pane.frame.width == ws.bounds.width && ws.bounds.contains(reopened.surface!.frame), "窄窗口覆盖模式")
    ws.toggleMonitor(nil)
    check(ws.monitor == nil && reopened.handle == nil && window.firstResponder === pane, "关闭回收监控，保留终端输入焦点")
    verifyShellInput(window)
    ws.stop()
    window.close()
    NSLog("PASS 资源监控、动态口令、浮层拖动与吸附")
}

@MainActor func workspaceTest(_ cfg: Config!) {
    let win: TabHoverTestWindow! = TabHoverTestWindow(
        contentRect: NSMakeRect(0, 0, 840, 500), styleMask: [NSWindow.StyleMask.titled, NSWindow.StyleMask.resizable],
        backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    let ws: Workspace! = Workspace(
        config: cfg,
        shell: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/fish")
            ? "/opt/homebrew/bin/fish" : "/bin/sh")
    win.contentView = ws
    win.center()
    win.makeKeyAndOrderFront(nil)
    ws.newTab(nil)
    let menu = ws.sessionMenu()
    let first: Terminal! = win.firstResponder as? Terminal
    check((first != nil), "首个会话焦点")
    menuAction(menu, "重命名标签页…")
    let initialTitle: NSTextField! = ws._titleField
    check(initialTitle.window == win && initialTitle.currentEditor() != nil, "首个隐藏标签栏按需进入重命名")
    (initialTitle.currentEditor() as? NSTextView)?.doCommand(by: NSSelectorFromString("cancelOperation:"))
    let shellName = (first.session.shell as NSString).lastPathComponent
    first.session.send("cd /tmp\r".data(using: .utf8)!)
    check(
        waitFor(5) { () -> Bool in
            return win.title == "\(shellName) /p/tmp"
        }, "标题包含 shell 与缩略工作路径")
    NSApp.activate(ignoringOtherApps: true)
    pump(0.1)
    ws.newTab(nil)
    let rightNeighbor: Terminal! = win.firstResponder as? Terminal
    menuAction(menu, "上一个标签页")
    shortcut(menu, win, "t", NSEvent.ModifierFlags.command, 17)
    let inserted: Terminal! = win.firstResponder as? Terminal
    check(
        waitFor(3) { () -> Bool in
            return (inserted.session.workingDirectory == first.session.workingDirectory)
        }, "新标签继承活动 shell 的工作目录")
    check(inserted != first && inserted != rightNeighbor, "新建标签立即获得焦点")
    menuAction(menu, "下一个标签页")
    check(win.firstResponder == rightNeighbor, "原右侧标签顺延")
    menuAction(menu, "上一个标签页")
    check(win.firstResponder == inserted, "新标签位于当前标签和原右邻之间")
    menuAction(menu, "关闭当前标签页")
    menuAction(menu, "上一个标签页")
    let originalCols = first.cols
    let prefix: String! = String(repeating: "x", count: originalCols - 5)
    let logLine: String! = prefix.appending("尾END")
    first.consume(String(format: "\u{1b}[H\u{1b}[2J%@续", logLine).data(using: .utf8)!)
    var i: Int = 0
    while i < 3 {
        defer {
            i += 1
        }
        menuAction(menu, "下一个标签页")
        let size: NSSize = first.frame.size
        first.setFrameSize(NSMakeSize(size.width - 48, size.height))
        check(first.cols == originalCols, "后台布局过渡保留终端列数")
        menuAction(menu, "上一个标签页")
        let glass = ws._selectedGlass!
        check(
            firstPaintedRow(first) != nil && (glass.layer?.animation(forKey: "xst.reveal") == nil)
                && win.firstResponder == first && (rightNeighbor.window == nil), "连续切换时新标签首帧已有终端内容，选中玻璃不重复淡入")
        let origin = first.boundaryAtPoint(NSMakePoint(0, NSMaxY(first.bounds)))
        first._anchor = origin
        first._head = origin + UInt64(first.cols) + 3
        check(first.cols == originalCols && first.selectionText() == logLine.appending("续"), "切换后保留右边缘及续行的完整文字")
    }
    menuAction(menu, "下一个标签页")
    menuAction(menu, "关闭当前标签页")
    shortcut(menu, win, "d", NSEvent.ModifierFlags.command, 2)
    let rightPane: Terminal! = win.firstResponder as? Terminal
    check(
        waitFor(3) { () -> Bool in
            return (rightPane.session.workingDirectory == first.session.workingDirectory)
        }, "左右分屏继承当前目录")
    rightPane.session.send("cd /\r".data(using: .utf8)!)
    check(
        waitFor(5) { () -> Bool in
            return rightPane.session.workingDirectory == "/" && win.title == "\(shellName) /"
        }, "右侧分屏独立切换目录")
    let originalAppearance: NSAppearance! = win.appearance
    let originalSize = win.contentView!.bounds.size
    win.setContentSize(NSMakeSize(340, 220))
    win.contentView?.layoutSubtreeIfNeeded()
    win.appearance = NSAppearance(named: NSAppearance.Name.darkAqua)
    var paneEditor = editPaneByDoubleClick(ws, rightPane)
    paneEditor?.insertText("编译 · Build", replacementRange: NSMakeRange(NSNotFound, 0))
    paneEditor?.doCommand(by: NSSelectorFromString("insertNewline:"))
    check((rightPane.paneTitle == "编译 · Build") && win.firstResponder == rightPane, "保存标题后回到原终端")
    win.appearance = NSAppearance(named: NSAppearance.Name.aqua)
    paneEditor = editPaneByDoubleClick(ws, rightPane)
    paneEditor?.insertText("取消修改", replacementRange: NSMakeRange(NSNotFound, 0))
    paneEditor?.doCommand(by: NSSelectorFromString("cancelOperation:"))
    // The first tab does not allocate a hidden strip; rename must still create a working field.
    check((rightPane.paneTitle == "编译 · Build") && win.firstResponder == rightPane, "Esc 保留原分屏标题并恢复焦点")
    paneEditor = editPaneByDoubleClick(ws, rightPane)
    paneEditor?.insertText("  ", replacementRange: NSMakeRange(NSNotFound, 0))
    paneEditor?.doCommand(by: NSSelectorFromString("insertNewline:"))
    check(rightPane.paneTitle?.isEmpty != false, "清空分屏标题恢复三点手柄")
    paneEditor = editPaneByDoubleClick(ws, rightPane)
    paneEditor?.insertText("  编译 · Build  ", replacementRange: NSMakeRange(NSNotFound, 0))
    paneEditor?.doCommand(by: NSSelectorFromString("insertNewline:"))
    dragPaneTo(rightPane, first, 0.5, 0.5)
    check(rightPane.superview?.subviews.first == rightPane, "拖到中央交换分屏")
    let pair: NSSplitView! = rightPane.superview as? NSSplitView
    let sourceSurface: NSView! = rightPane._renderer
    let targetSurface: NSView! = first._renderer
    win.setContentSize(NSMakeSize(270, 150))
    win.contentView?.layoutSubtreeIfNeeded()
    pump(0.1)
    let drops = [(0.9, 0.5), (0.1, 0.5), (0.5, 0.9), (0.5, 0.1), (0.5, 0.9), (0.1, 0.5), (0.9, 0.5)]
    for (x, y) in drops {
        let point = NSPoint(x: x, y: y)
        let side = point.x != 0.5
        win.appearance = NSAppearance(named: side ? NSAppearance.Name.aqua : NSAppearance.Name.darkAqua)
        dragPaneTo(rightPane, first, point.x, point.y)
        pump(0.05)
        let a: NSRect = rightPane.convert(rightPane.bounds, to: ws)
        let b: NSRect = first.convert(first.bounds, to: ws)
        check(
            rightPane.superview == pair && first.superview == pair && pair.isVertical == side
                && (side ? (NSMidX(a) < NSMidX(b)) == (point.x < 0.5) : (NSMidY(a) > NSMidY(b)) == (point.y > 0.5))
                && !NSIntersectsRect(a, b) && abs(NSWidth(a) - NSWidth(b)) <= 1 && abs(NSHeight(a) - NSHeight(b)) <= 1,
            "四边停靠切换左右与上下布局，按落点等分并排")
        check(
            rightPane._renderer == sourceSurface && first._renderer == targetSurface
                && firstPaintedRow(rightPane) != nil && firstPaintedRow(first) != nil
                && (rightPane.paneTitle == "编译 · Build"), "切换方向保留两侧终端画面及分屏标题")
    }
    win.appearance = originalAppearance
    win.setContentSize(originalSize)
    win.contentView?.layoutSubtreeIfNeeded()
    win.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    check(
        waitFor(3) { () -> Bool in
            return win.isKeyWindow == true && win.firstResponder == rightPane
        }, "恢复窗口尺寸后原终端接收快捷键")
    verifyShellInput(win)
    shortcut(menu, win, "D", [NSEvent.ModifierFlags.command, NSEvent.ModifierFlags.shift], 2)
    let bottom: Terminal! = win.firstResponder as? Terminal
    check(
        waitFor(3) { () -> Bool in
            return (bottom.session.workingDirectory == "/")
        }, "嵌套分屏从活动分屏继承最新目录")
    check(bottom != rightPane && rightPane != first, "保存前已建立嵌套布局")
    dragPaneTo(bottom, first, 0.5, 0.5)
    check(bottom.superview?.subviews.first == bottom && first.superview == rightPane.superview, "跨层换位保留嵌套结构")
    dragPaneTo(bottom, first, 0.5, 0.5)
    check(bottom.superview == rightPane.superview && bottom.superview?.subviews.last == bottom, "交换后仍能拖回原位置")
    ws.saveLayout(nil)
    ws.restoreLayout(nil)
    let restored: Terminal! = win.firstResponder as? Terminal
    let inner: NSSplitView! = restored.superview as? NSSplitView
    let outer: NSSplitView! = inner.superview as? NSSplitView
    check(
        restored != bottom && (outer != nil) && outer.isVertical && !inner.isVertical
            && inner.subviews.last == restored, "恢复嵌套布局和活动分屏")
    let restoredLeft = outer.subviews.first as! Terminal
    check((inner.subviews.first as? Terminal)?.paneTitle == "编译 · Build", "恢复独立的分屏标题")
    check(
        waitFor(4) { () -> Bool in
            return (restoredLeft.session.workingDirectory == first.session.workingDirectory)
                && restored.session.shell == bottom.session.shell
        }, "恢复各分屏的目录和 shell")
    verifyShellInput(win)
    menuAction(menu, "关闭当前标签页")
    check(win.firstResponder == bottom, "恢复操作保留原标签")
    check(
        waitFor(3) { () -> Bool in
            return bottom._blink != nil && (rightPane._blink == nil) && (first._blink == nil)
                && (rightPane._caret == nil) && (first._caret == nil)
        }, "嵌套分屏只有最新分屏闪烁")
    shortcut(menu, win, "w", NSEvent.ModifierFlags.command, 13)
    check(win.firstResponder == rightPane, "关闭嵌套分屏恢复相邻分屏")
    let survivingSurface: NSView! = first._renderer
    shortcut(menu, win, "w", NSEvent.ModifierFlags.command, 13)
    check(survivingSurface != nil && survivingSurface == first._renderer, "合并时保留终端显示层")
    check(win.firstResponder == first, "⌘W 优先关闭活动分屏")
    check(
        waitFor(3) { () -> Bool in
            return first._blink != nil && first._caret != nil
        }, "合并至单分屏后恢复光标")
    verifyShellInput(win)
    shortcut(menu, win, "d", NSEvent.ModifierFlags.command, 2)
    let second: Terminal! = win.firstResponder as? Terminal
    check(second != first && second.cols > 8 && first.cols > 8 && second.superview == first.superview, "左右拆分")
    shortcut(menu, win, "D", [NSEvent.ModifierFlags.command, NSEvent.ModifierFlags.shift], 2)
    // Each half is smaller than the minimum for a new split, but the pair fits.
    let third: Terminal! = win.firstResponder as? Terminal
    check(third != second && third.rows > 3 && second.rows > 3 && second.superview == third.superview, "嵌套上下拆分")
    // left/right -> left/right
    shortcut(menu, win, "t", NSEvent.ModifierFlags.command, 17)
    // left/right -> top/bottom
    let other: Terminal! = win.firstResponder as? Terminal
    // top/bottom -> top/bottom
    check(other != third && (third.window == nil), "后台标签脱离显示")
    // top/bottom -> left/right, then reorder again
    let tabButtons = ws._tabs.compactMap(\.button)
    let left = tabButtons.first!
    let right = tabButtons.last!
    let start = tabCenter(right)
    var end = tabCenter(left)
    end.x -= 3
    let originalTab: NSRect = right.frame
    tabMouse(win, NSEvent.EventType.leftMouseDown, start, 1)
    tabMouse(win, NSEvent.EventType.leftMouseDragged, NSMakePoint(start.x - 3, start.y), 1)
    check((ws._tabBadge == nil), "轻微抖动不启动标签拖动")
    tabMouse(win, NSEvent.EventType.leftMouseDragged, end, 1)
    let badge: NSView! = ws._tabBadge
    let highlight: NSView! = ws._tabPreview
    check(
        badge != nil && highlight != nil && NSEqualRects(originalTab, right.frame) && right.tag == 1
            && NSContainsRect(ws.bounds, badge.frame) && NSMidX(highlight.frame) == NSMidX(left.frame)
            && (badge.hitTest(badge.frame.origin) == nil) && (highlight.hitTest(highlight.frame.origin) == nil),
        "标签保持原位，跟手胶囊和目标高亮不拦截输入")
    check(ws.cancelTabDrag(), "取消进行中的标签拖动")
    tabMouse(win, NSEvent.EventType.leftMouseUp, end, 1)
    check(
        right.tag == 1 && (badge.superview == nil) && (highlight.superview == nil) && win.firstResponder == other,
        "取消后松手不排序、不残留浮层且保持终端焦点")
    tabMouse(win, NSEvent.EventType.leftMouseDown, start, 1)
    tabMouse(win, NSEvent.EventType.leftMouseDragged, end, 1)
    tabMouse(win, NSEvent.EventType.leftMouseUp, NSMakePoint(10, 10), 1)
    check(right.tag == 1 && (ws._tabBadge == nil), "在标签区外松手取消排序")
    tabMouse(win, NSEvent.EventType.leftMouseDown, start, 1)
    tabMouse(win, NSEvent.EventType.leftMouseDragged, end, 1)
    tabMouse(win, NSEvent.EventType.leftMouseUp, end, 1)
    let slide: CAAnimation! = right.layer?.animation(forKey: "xst.place")
    check(
        xMotionEnabled()
            ? slide != nil && abs(slide.duration - 0.2) < 0.001 && left.layer?.animation(forKey: "xst.place") != nil
            : (slide == nil), "标签松手后被移动项和让位项同步过渡")
    let addTab: NSButton! = ws._add
    let lastTab: NSRect = left.convert(left.bounds, to: ws)
    check(
        abs(NSWidth(right.frame) - NSWidth(left.frame)) <= 1 && abs(NSMinX(addTab.frame) - NSMaxX(lastTab) - 12) <= 1
            && NSMaxX(addTab.frame) == NSWidth(ws.bounds) - 8, "两个标签均分整栏并给右侧加号留出独立空间")
    check(right.tag == 0 && NSMinX(right.frame) < NSMinX(left.frame) && win.firstResponder == other, "拖动排序保留会话")
    menuAction(menu, "上一个标签页")
    check(win.firstResponder == third, "还原标签焦点")
    menuAction(menu, "上一个分屏")
    check(win.firstResponder == second, "分屏切换")
    menuAction(menu, "关闭当前分屏")
    check(win.firstResponder == third && first.superview == third.superview, "合并嵌套分屏")
    menuAction(menu, "下一个标签页")
    tabMouse(win, NSEvent.EventType.leftMouseDown, tabCenter(left), 1)
    tabMouse(win, NSEvent.EventType.leftMouseUp, tabCenter(left), 1)
    check(win.firstResponder == third, "单击选中待重命名标签")
    let displayTitle: NSTextField! = left.titleView
    let titleFrame: NSRect = displayTitle.frame
    tabMouse(win, NSEvent.EventType.leftMouseDown, tabCenter(left), 2)
    var field: NSTextField! = ws._titleField
    check(field.window == win && (win.attachedSheet == nil) && field.currentEditor() != nil, "双击进入标签内编辑")
    check(
        field == displayTitle && NSEqualRects(field.frame, titleFrame) && !field.isBordered && !field.isBezeled
            && !field.drawsBackground && field.focusRingType == .none, "编辑时沿用原位标题且无边框或焦点环")
    field.currentEditor()?.string = "  开发  "
    win.makeFirstResponder(third)
    check((win.title == "开发") && (ws._titleField == nil), "移开焦点保存标签名称")
    menuAction(menu, "重命名标签页…")
    field = ws._titleField
    field.currentEditor()?.string = "取消修改"
    (field.currentEditor() as? NSTextView)?.doCommand(by: NSSelectorFromString("cancelOperation:"))
    check((win.title == "开发") && (ws._titleField == nil), "Esc 保留原名")
    menuAction(menu, "下一个标签页")
    check(win.firstResponder == other, "切换到独立标签")
    third.session.send("exit\r".data(using: .utf8)!)
    check(
        waitFor(10) { () -> Bool in
            return (third.superview == nil) && NSEqualSizes(first.frame.size, first.superview!.bounds.size)
        }, "后台 shell 退出")
    check(win.firstResponder == other, "后台退出保留焦点")
    menuAction(menu, "关闭当前标签页")
    check(win.firstResponder == first && (win.title == "开发"), "关闭标签恢复邻页")
    ws.newTab(nil)
    let fresh: Terminal! = win.firstResponder as? Terminal
    let background: TabButton! = ws._tabs.compactMap(\.button).first { $0.title == "开发" }
    pointAtTab(win, ws, background)
    let closeButton: NSButton! = background.closeButton
    check(closeButton != nil && !closeButton.isHidden, "悬停显示关闭按钮")
    check(NSMidX(closeButton.frame) > NSMidX(background.bounds), "关闭按钮位于标签右侧")
    let hit: NSPoint = background.convert(
        NSMakePoint(NSMidX(closeButton.frame), NSMidY(closeButton.frame)), to: background.superview)
    check(background.hitTest(hit) == closeButton, "右侧按钮单独接收点击")
    closeButton.performClick(nil)
    check(win.firstResponder == fresh && (first.window == nil), "关闭后台标签保留前台焦点")
    // Move the full-height right pane beside the lower left pane, promoting its parent to root.
    shortcut(menu, win, "d", .command, 2)
    let moving = win.firstResponder as! Terminal
    win.makeFirstResponder(fresh)
    shortcut(menu, win, "D", [.command, .shift], 2)
    let lower = win.firstResponder as! Terminal
    win.makeFirstResponder(moving)
    dragPaneTo(moving, lower, 0.9, 0.5)
    pump(0.25)
    let topRect = fresh.convert(fresh.bounds, to: ws)
    let lowerRect = lower.convert(lower.bounds, to: ws)
    let movingRect = moving.convert(moving.bounds, to: ws)
    check(
        topRect.width == ws.bounds.width && topRect.minY >= lowerRect.maxY
            && lowerRect.maxX <= movingRect.minX && abs(lowerRect.width - movingRect.width) <= 1
            && movingRect.maxX == ws.bounds.maxX && movingRect.height == lowerRect.height
            && win.firstResponder == moving && firstPaintedRow(moving) != nil,
        "跨层停靠后上方通栏，下方左右等宽且不越界")
    verifyShellInput(win)
    shortcut(menu, win, "w", .command, 13)
    check(waitFor(3) {
        moving.window == nil && win.firstResponder == lower && lower._caret != nil
            && [fresh!, lower].allSatisfy {
                $0.window == win && $0.visibleRect.width == ws.bounds.width && $0.visibleRect.height > 0
                    && firstPaintedRow($0) != nil
            }
    }, "关闭拖入的分屏后上下终端可见，焦点和光标回到下方")
    verifyShellInput(win)
    shortcut(menu, win, "w", .command, 13)
    check(win.firstResponder == fresh && fresh.visibleRect.width == ws.bounds.width, "继续关闭只保留上方会话")
    verifyShellInput(win)
    var empty = false
    ws.empty = { () -> Void in
        empty = true
    }
    menuAction(menu, "关闭当前分屏")
    check(empty, "最后会话关闭")
    ws.stop()
    win.close()
    NSLog("PASS 多标签嵌套分屏、重命名、后台退出与焦点恢复")
}
@MainActor func settingsSearchTest(_ panel: Settings!) {
    let window: NSWindow! = panel.window
    let previousFrame: NSRect = window.frame
    let previousPage = panel.selectedPage
    window.setContentSize(window.contentMinSize)
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    let field: NSSearchField! = panel._settingsSearch
    let well: NSView! = (field as? CapsuleSearchField)?.well
    let navigation: NSView! = panel._navigation
    window.contentView?.layoutSubtreeIfNeeded()
    check(
        NSHeight(well.frame) == 32 && NSMinY(well.frame) - NSMaxY(navigation.frame) == 12
            && NSMinY(navigation.frame) >= 0, "最小设置窗口保留 32 pt 搜索框和完整侧栏导航")
    check((panel._resultsTable == nil), "首次输入查询时才创建搜索结果列表")
    let content: NSScrollView! = panel._scroll
    let find: NSEvent! = NSEvent.keyEvent(
        with: NSEvent.EventType.keyDown, location: NSZeroPoint, modifierFlags: NSEvent.ModifierFlags.command,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "f",
        charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3)
    check(
        window.performKeyEquivalent(with: find) && field.currentEditor() != nil && field.focusRingType == .none,
        "⌘F 聚焦设置搜索，保留编辑光标并隐藏系统粗焦点框")
    checkSearchInsets(field)
    let query: (String) -> Void = { term in
        field.selectText(nil)
        (field.currentEditor() as? NSTextView)?.insertText(term, replacementRange: NSMakeRange(NSNotFound, 0))
        pump(0.1)
    }
    query("shortcuts.newTab:")
    let results: NSTableView! = panel._resultsTable
    check(content.isHidden && results.numberOfRows == 1, "首次搜索可按完整配置键查找未加载的快捷键页")
    (field.currentEditor() as? NSTextView)?.doCommand(by: NSSelectorFromString("insertNewline:"))
    check(
        panel.responds(to: #selector(NSControlTextEditingDelegate.control(_:textView:doCommandBy:))),
        "设置面板已接入 AppKit 编辑命令")
    let shortcut: NSView! = panel._keyButtons["newTab:"]
    check(
        panel.selectedPage == SettingsPage.shortcuts.rawValue && !content.isHidden
            && !NSIsEmptyRect(shortcut.visibleRect) && window.firstResponder == shortcut, "回车定位快捷键，滚动并聚焦可编辑操作")
    query("appIcon")
    check(results.numberOfRows == 2 && results.selectedRow == 0, "按应用图标键找到两个图标选项")
    (field.currentEditor() as? NSTextView)?.doCommand(by: NSSelectorFromString("moveDown:"))
    check(results.selectedRow == 1 && field.currentEditor() != nil, "搜索框内的下方向键选择下一条结果")
    check(
        results.sendAction(results.action!, to: results.target)
            && panel.selectedPage == SettingsPage.appearance.rawValue
            && (window.firstResponder as? NSView)?.identifier?.rawValue == "classic", "点击结果定位经典图标且不更改配置")
    query("font.family")
    check(results.numberOfRows == 1, "查找字体配置键")
    query("terminalProxy")
    check(results.numberOfRows == 1, "定位网络代理配置")
    query("__unmatched__")
    check(results.numberOfRows == 0 && !panel._noResults.isHidden, "无结果提示")
    (field.currentEditor() as? NSTextView)?.doCommand(by: NSSelectorFromString("cancelOperation:"))
    check(
        !content.isHidden && field.stringValue.isEmpty && panel.selectedPage == SettingsPage.appearance.rawValue,
        "Esc 清空查询并恢复原页")
    window.setFrame(previousFrame, display: true)
    panel.selectedPage = previousPage
}
@MainActor func verifyRecording(_ guide: Settings!, _ cfg: Config!) {
    let button: NSButton! = guide._keyButtons["newTab:"]
    check(button != nil, "录入控件")
    check(button.sendAction(button.action, to: button.target), "开始录入")
    let key: (String, CUnsignedShort) -> NSEvent? = { letter, code in
        return NSEvent.keyEvent(
            with: NSEvent.EventType.keyDown, location: NSZeroPoint, modifierFlags: NSEvent.ModifierFlags.command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: guide.window!.windowNumber, context: nil,
            characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code)
    }
    guide.recordKey(key("w", 13))
    check((((cfg.values["shortcuts"] as? Profile)?["newTab:"]) == nil), "拒绝与关闭分屏冲突的快捷键")
    guide.recordKey(key("j", 38))
    check(((cfg.values["shortcuts"] as? Profile)?["newTab:"] as? Profile)?["key"] as? String == "j", "快捷键写入")
    var tab: NSMenuItem! = NSApp.mainMenu?.item(withTitle: "File")?.submenu?.item(withTitle: "New Tab")
    check((tab.keyEquivalent == "j"), "菜单即时采用新快捷键")
    let reread = Config(directory: cfg.fileURL.deletingLastPathComponent())
    check((reread.values["shortcuts"] as? NSDictionary)?.isEqual(cfg.values["shortcuts"]) == true, "重新读取快捷键")
    check(button.sendAction(button.action, to: button.target), "开始录入")
    guide.recordKey(key("\u{1b}", 53))
    check((tab.keyEquivalent == "j"), "取消录入")
    guide.resetShortcuts(nil)
    tab = NSApp.mainMenu?.item(withTitle: "File")?.submenu?.item(withTitle: "New Tab")
    check((cfg.values["shortcuts"] as? Profile)?.isEmpty == true && tab.keyEquivalent == "t", "恢复默认键位")
}
@MainActor func settingsUpdatePipeTest(_ cfg: Config!) {
    let dir: URL! = cfg.fileURL.deletingLastPathComponent()
    let fixture: URL! = dir.appendingPathComponent("settings-child.sh")
    let script =
        "#!/bin/sh\nprintf U\nIFS= read -r result || exit 0\nprintf \'%s\' \"$result\" > \"$2/result\"\nprintf V\nIFS= read -r result || exit 0\nprintf \'%s\' \"$result\" > \"$2/viewed\"\n"
    check(writeFile(script, fixture, true) && chmod(fixture.path, 0o700) == 0, "创建临时设置助手")
    let process: SettingsProcess! = SettingsProcess(config: cfg, executable: fixture)
    var previous: XSettingsUpdateReply?
    let message = "包含页码 4 与换行\n的状态"
    process.checkUpdates = { reply in
        if previous == nil {
            previous = reply
            return
        }
        previous?("旧助手的回复", "v9.0.0")
        reply(message, "v0.2.0")
    }
    process.viewUpdate = { tag, reply in
        check((tag == "v0.2.0"), "显式查看绑定刚送达当前助手的版本")
        reply("已处理", nil)
    }
    process.showPage(.about)
    check(
        waitFor(3) { () -> Bool in
            return previous != nil
        }, "父进程收到检查请求")
    process.stop()
    process.showPage(.about)
    check(
        waitFor(3) { () -> Bool in
            return readFile(dir.appendingPathComponent("viewed").path)?.isEmpty == false
        }, "设置收到检查结果后可单独请求查看")
    let frame = readFile(dir.appendingPathComponent("result").path)
    let payload = frame.flatMap { try? JSONDecoder().decode([String].self, from: Data($0.dropFirst().utf8)) }
    check(frame?.hasPrefix("R") == true && payload == [message, "v0.2.0"], "回复分帧保留真实详情，关闭的助手不能向新实例投递")
    process.stop()
    let identifier: String! = UUID().uuidString
    let commands: String! = String(
        format: "#!/bin/sh\nprintf H%@\nsleep 0.1\nprintf %@T\n", String(identifier.prefix(12)),
        String(identifier.dropFirst(12)))
    check(writeFile(commands, fixture, false), "写入分段主机命令")
    var connected: String! = nil
    var openedTab = false
    process.connectRemoteHost = { (host: String!) -> Void in
        connected = host
    }
    process.action = { (action: Selector) -> Void in
        openedTab = action == NSSelectorFromString("dockTab:")
    }
    process.showPage(.remoteHosts)
    check(
        waitFor(3) { () -> Bool in
            return (connected == identifier) && openedTab
        }, "分段主机 ID 与紧随的单字节命令分别送达")
    process.stop()
}
@MainActor func commandAlertTest(_ cfg: Config!, _ dir: URL!) {
    let app: FixtureApplication! = NSApp as? FixtureApplication
    let requests = app.attentionRequests
    let win: NSWindow! = NSWindow(
        contentRect: NSMakeRect(0, 0, 290, 180), styleMask: NSWindow.StyleMask.titled, backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    let ws: Workspace! = Workspace(config: cfg, shell: "/bin/zsh")
    win.contentView = ws
    NSApp.activate(ignoringOtherApps: true)
    win.makeKeyAndOrderFront(nil)
    check(
        waitFor(3) { () -> Bool in
            return NSApp.isActive && win.isKeyWindow
        }, "命令提醒测试窗口已激活")
    check(writeFile("xst_startup=env\n", dir.appendingPathComponent(".zshenv"), true), "写入临时测试文件")
    check(
        writeFile("xst_startup+=,rc\nunset HISTFILE\nPROMPT=\'xst-ready> \'\n", dir.appendingPathComponent(".zshrc"), true), "写入临时测试文件")
    check(writeFile("xst_startup+=,login\nxst_login_proxy=${http_proxy-unset}\n", dir.appendingPathComponent(".zlogin"), true), "写入临时测试文件")
    let previous: String! = ProcessInfo.processInfo.environment["ZDOTDIR"]
    setenv("ZDOTDIR", dir.path, 1)
    cfg.setValueAt(["terminalProxy"], value: "http://127.0.0.1:7890")
    ws.newTab(nil)
    let first: Terminal! = win.firstResponder as? Terminal
    cfg.setValueAt(["terminalProxy"], value: "off")
    ws.newTab(nil)
    let second: Terminal! = win.firstResponder as? Terminal
    cfg.setValueAt(["terminalProxy"], value: "")
    if let previous {
        setenv("ZDOTDIR", previous, 1)
    } else {
        unsetenv("ZDOTDIR")
    }
    let buttons = ws._tabs.compactMap(\.button)
    let source = buttons[0]
    let current = buttons[1]
    let menu = ws.sessionMenu()
    check(
        waitFor(4) { () -> Bool in
            return first.findText("xst-ready", backward: true)
        }, "自定义 ZDOTDIR 的提示符生效")
    first.session.send(Data(" print -r -- \"$xst_login_proxy\" > \"$ZDOTDIR/proxy-on\"\r".utf8))
    second.session.send(Data(" print -r -- \"$xst_login_proxy\" > \"$ZDOTDIR/proxy-off\"\r".utf8))
    check(waitFor(4) {
        readFile(dir.appendingPathComponent("proxy-on").path) == "http://127.0.0.1:7890\n"
            && readFile(dir.appendingPathComponent("proxy-off").path) == "unset\n"
    }, "登录 shell 读取启动时的网络代理，既有标签页保持原值")
    for mode in ["light", "dark"] {
        cfg.setValueAt(["appearance"], value: mode)
        win.appearance = NSAppearance(named: (mode == "dark") ? NSAppearance.Name.darkAqua : NSAppearance.Name.aqua)
        win.backgroundColor = xColor(cfg.colors()["background"] as? String)
        ws.applyConfig()
        let rest = buttonSnapshot(source)
        second.commandFinished?(10)
        first.commandFinished?(9.99)
        check(!current.unseenCompletion && !source.unseenCompletion, "当前标签和短命令保持安静")
        first.commandFinished?(10)
        check(
            source.accessibilityLabel()?.contains("命令已结束") == true && (rest != nil) && rest != buttonSnapshot(source)
                && win.firstResponder == second && app.attentionRequests == requests, "小窗口后台标签显示标记并保持当前输入焦点")
        menuAction(menu, "上一个标签页")
        check(!source.unseenCompletion, "查看原标签清除标记")
        menuAction(menu, "下一个标签页")
    }
    menuAction(menu, "上一个标签页")
    committed(first, " sleep 10.3; print -r -- \"$xst_startup\" > \"$ZDOTDIR/startup-result\"; false")
    returnKey(first)
    menuAction(menu, "下一个标签页")
    NSApp.hide(nil)
    check(
        waitFor(3) { () -> Bool in
            return !NSApp.isActive
        }, "终端转入后台")
    check(
        waitFor(15) { () -> Bool in
            return app.attentionRequests == requests + 1
        } && source.unseenCompletion && !NSApp.isActive
            && readFile(dir.appendingPathComponent("startup-result").path) == "env,rc,login\n",
        "真实 zsh 耗时命令结束时请求程序坞提醒并保留用户启动文件")
    second.commandFinished?(10)
    check(current.unseenCompletion && app.attentionRequests == requests + 1, "应用在后台时也标记选中标签，相邻的完成只请求一次程序坞提醒")
    NSApp.unhide(nil)
    NSApp.activate(ignoringOtherApps: true)
    win.makeKeyAndOrderFront(nil)
    check(
        waitFor(3) { () -> Bool in
            return NSApp.isActive && win.isKeyWindow == true && !current.unseenCompletion
        } && source.unseenCompletion, "回到应用只清除可见标签的标记")
    cfg.setValueAt(["commandCompletionAlert"], value: "off")
    ws.applyConfig()
    first.commandFinished?(30)
    check(!source.unseenCompletion, "关闭提醒清除并停用标记")
    cfg.setValueAt(["commandCompletionAlert"], value: "visual")
    cfg.setValueAt(["appearance"], value: "system")
    ws.stop()
    win.close()
    NSLog("PASS 后台命令提醒、程序坞请求、标签标记和焦点恢复")
}
// Exercise the packaged zsh shim with a user's own login and prompt files.
@MainActor func buttonNamed(_ view: NSView!, _ title: String!) -> NSButton? {
    if (view is NSButton) && (view as? NSButton)?.title == title {
        return view as? NSButton
    }
    for child in view.subviews {
        let button = buttonNamed(child, title)
        if button != nil {
            return button
        }
    }
    return nil
}
@MainActor func showsDockIcon(_ view: NSView!, _ style: String!) -> Bool {
    if view.isHiddenOrHasHiddenAncestor || NSIsEmptyRect(view.visibleRect) {
        return false
    }
    if view is NSImageView {
        let image: NSImage! = (view as? NSImageView)?.image
        if let image, let data = image.tiffRepresentation, data == xAppIcon(style, image.size.width)?.tiffRepresentation
        {
            return true
        }
    }
    for child in view.subviews {
        if showsDockIcon(child, style) {
            return true
        }
    }
    return false
}
@MainActor private func checkLocalGlass(_ panel: GlassDialog, in host: NSWindow) {
    check(panel.wallpaperLayer == nil, "实时透光弹窗不叠加壁纸")
    guard #available(macOS 26, *), !panel.surface.backdrop.isHidden else {
        check(panel.hostBlur == nil, "实色与旧系统回退不叠加局部滤镜")
        return
    }
    guard let blur = panel.hostBlur, let canvas = host.contentView else { fatalError("缺少弹窗下方的局部磨砂") }
    let frame = host.convertFromScreen(panel.frame)
    check(
        blur.superview === canvas && blur.backgroundFilters.count == 1 && blur.frame.size == frame.size
            && abs(blur.frame.midX - frame.midX) <= 1 && abs(blur.frame.midY - frame.midY) <= 1, "局部磨砂只覆盖弹窗区域")
}
@MainActor private func checkDialogCorners(_ panel: GlassDialog) {
    check(panel.styleMask.contains(.docModalWindow), "呈现前准备附属弹窗的窗口样式")
    guard let root = panel.contentView, let edge = root.layer else { fatalError("缺少弹窗裁切层") }
    check(
        !panel.hasShadow && edge.borderWidth == 0 && edge.cornerRadius == 24 && edge.cornerCurve == .continuous
            && edge.masksToBounds, "弹窗无外框，按连续圆角裁切")
    for case let backing as NSVisualEffectView in root.superview?.subviews ?? [] where !backing.isHidden {
        check(
            backing.layer?.cornerRadius == edge.cornerRadius && backing.layer?.cornerCurve == edge.cornerCurve
                && backing.layer?.masksToBounds == true, "系统底板与弹窗圆角一致")
    }
}
@discardableResult @MainActor func waitForSheetButton(_ host: NSWindow!, _ title: String!) -> NSButton? {
    check(
        waitFor(3) { () -> Bool in
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
            guard let sheet = host.attachedSheet else { return false }
            return sheet.isVisible == true && sheet.isKeyWindow == true && buttonNamed(sheet.contentView, title) != nil
        }, "窗口附属弹窗显示按钮 ".appending(title))
    guard let panel = host.attachedSheet as? GlassDialog else { fatalError("应用弹窗未使用自绘面板") }
    let solid =
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    checkDialogCorners(panel)
    check(
        panel.animationBehavior == .default
            && panel.contentView?.layer?.animationKeys()?.contains(where: { $0.hasPrefix("xst.sheet.") }) != true,
        "使用 AppKit 原生弹窗动画，不叠加自定义缩放")
    if host is XSTWindow && panel.wallpaperLayer == nil {
        checkLocalGlass(panel, in: host)
    } else {
        check(panel.hostBlur == nil, "壁纸和实时磨砂不重复叠加")
    }
    check(panel.surface.backdrop.isHidden == solid && panel.alphaValue == 1, "弹窗实色回退不改变内容透明度")
    if #available(macOS 26, *) {
        check((panel.surface.backdrop as? NSGlassEffectView)?.style == .clear, "弹窗使用清透液态玻璃")
        if !solid {
            let backing = panel.contentView?.superview?.subviews.compactMap { $0 as? NSVisualEffectView }.first
            check(
                backing?.material == .hudWindow && backing?.blendingMode == .behindWindow && backing?.isHidden == false,
                "应用主题后仍保留透光磨砂")
            check((panel.surface.veil.layer?.backgroundColor?.alpha ?? 1) <= 0.17, "主题底色不会遮住玻璃")
        }
    } else {
        check((panel.surface.backdrop as? NSVisualEffectView)?.material == .menu, "旧系统弹窗使用菜单磨砂")
    }
    check(
        panel.buttons.allSatisfy {
            !$0.isBordered && $0.focusRingType == .none && panel.contentView!.bounds.contains($0.frame)
        }, "按钮在弹窗内完整显示且无描边")
    return buttonNamed(panel.contentView, title)
}
@MainActor func glassDialogTest(_ cfg: Config) {
    let host = XSTWindow(
        contentRect: NSRect(x: 0, y: 0, width: 270, height: 150), styleMask: [.titled, .closable], backing: .buffered,
        defer: false)
    host.dialogConfig = cfg
    host.isReleasedWhenClosed = false
    host.center()
    host.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    defer { host.close() }
    let photo = CALayer()
    photo.contents = xAppIcon("cursor-cat", 128)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    photo.contentsGravity = .resizeAspectFill
    photo.opacity = 0.28
    host.dialogWallpaper = photo
    let dialog = GlassDialog("删除远程项目", detail: "确认删除此文件？")
    checkDialogCorners(dialog)
    dialog.addButton(withTitle: "取消")
    dialog.addButton(withTitle: "删除").hasDestructiveAction = true
    var choice: NSApplication.ModalResponse?
    dialog.present(on: host) { result in
        check(dialog.hostBlur == nil, "关闭回调前释放弹窗局部磨砂")
        choice = result
    }
    let cancel = waitForSheetButton(host, "取消")
    let theme = WindowTheme(cfg.colors())
    if theme.solid {
        check(dialog.wallpaperLayer == nil, "辅助功能实色模式不透出壁纸")
    } else {
        guard let sampled = dialog.wallpaperLayer else { fatalError("缺少弹窗壁纸") }
        check(
            sampled.opacity == 0.28 && sampled.filters?.isEmpty == false
                && (sampled.contents as AnyObject?) === (photo.contents as AnyObject?), "仅复用并模糊壁纸")
        host.setContentSize(NSSize(width: 840, height: 510))
        check(waitFor(2) { sampled.frame.size == host.contentView?.bounds.size }, "弹窗背景跟随窗口尺寸")
        photo.opacity = 0
        host.refreshDialog(theme)
        checkLocalGlass(dialog, in: host)
        photo.opacity = 0.28
        host.refreshDialog(theme)
        check(dialog.hostBlur == nil && dialog.wallpaperLayer != nil, "恢复壁纸时移除实时磨砂")
        photo.contents = nil
        host.refreshDialog(theme)
        checkLocalGlass(dialog, in: host)
    }
    check(cancel?.keyEquivalent == "\r" && dialog.buttons.last?.keyEquivalent.isEmpty == true, "删除弹窗回车默认取消")
    let escape = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: dialog.windowNumber,
        context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
    check(
        dialog.performKeyEquivalent(with: escape) && waitFor(2) { choice == .cancel && host.attachedSheet == nil },
        "Esc 不执行破坏性操作")
    let quick = GlassDialog("快速关闭")
    var responses: [NSApplication.ModalResponse] = []
    quick.present(on: host) { responses.append($0) }
    checkLocalGlass(quick, in: host)
    let region = quick.hostBlur
    quick.cancelOperation(nil)
    check(region?.superview == nil && quick.hostBlur == nil, "原生滑出前清理固定磨砂")
    quick.dismiss(with: .alertFirstButtonReturn)
    check(waitFor(2) { host.attachedSheet == nil && quick.hostBlur == nil && responses == [.cancel] }, "快速关闭只响应一次并清理磨砂")
    let networkConfig = URLSessionConfiguration.ephemeral
    networkConfig.protocolClasses = [ReleaseFixture.self]
    let session = URLSession(configuration: networkConfig)
    defer { session.finishTasksAndInvalidate() }
    releaseTag = "v0.1.55"
    let updates = Updates(repository: "example/xst", version: "0.1.55", session: session)
    let progress = GlassDialog("检查更新", branded: true)
    progress.addButton(withTitle: "关闭")
    var aborted = false
    updates.presentAlert(progress) { _, response in
        aborted = response == .abort && progress.hostBlur == nil
    }
    waitForSheetButton(host, "关闭")
    updates.message("测试完成", detail: nil, url: nil)
    let close = waitForSheetButton(host, "好")
    check(aborted && progress.sheetParent == nil && host.sheets.count == 1, "更新结果替换进度面板时只保留一层")
    close?.performClick(nil)
    check(waitFor(2) { host.attachedSheet == nil }, "关闭替换后的面板")
    updates.check(in: host)
    let done = waitForSheetButton(host, "好")
    check(host.attachedSheet?.title == "当前已是最新版本", "检查结束后以应用弹窗显示结果")
    done?.performClick(nil)
    check(waitFor(3) { host.attachedSheet == nil }, "关闭检查结果后释放窗口")
    updates._state["tag"] = "v0.1.56"
    updates._state["sha256"] = armUpdateHash
    updates.presentTag("v0.1.56", notes: String(repeating: "长版本说明 中文 abcdefghijklmnopqrstuvwxyz ", count: 42))
    waitForSheetButton(host, "稍后")
    guard let release = host.attachedSheet as? GlassDialog else { fatalError("更新弹窗缺失") }
    check(release.contentView?.subviews.contains { $0 is NSScrollView } == true, "长版本说明使用滚动区域")
    release.cancelOperation(nil)
    check(waitFor(2) { host.attachedSheet == nil } && updates._download == nil, "取消后不开始下载")
    updates.stopMonitoring()
    NSLog("PASS 玻璃弹窗、安全默认按钮、长版本说明")
}

@MainActor func restartPromptTest() {
    let application = NSApp as! FixtureApplication
    application.requestedExit = false
    let host: NSWindow! = NSWindow(
        contentRect: NSMakeRect(0, 0, 270, 150),
        styleMask: [NSWindow.StyleMask.titled, NSWindow.StyleMask.closable, NSWindow.StyleMask.resizable],
        backing: .buffered, defer: false)
    host.isReleasedWhenClosed = false
    host.center()
    host.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    check(
        waitFor(3) { () -> Bool in
            return NSApp.isActive && host.isKeyWindow
        }, "更新测试窗口获得焦点")
    let updates = Updates(repository: "example/xst", version: "0.1.0", session: nil)
    updates._transferTag = "v0.2.0"
    let other = GlassDialog("其他弹窗")
    other.addButton(withTitle: "关闭其他弹窗")
    other.present(on: host)
    waitForSheetButton(host, "关闭其他弹窗")
    NSApp.hide(nil)
    check(
        waitFor(3) { () -> Bool in
            return !NSApp.isActive
        }, "xst 已切到后台")
    let pipe: Pipe! = Pipe()
    var readyHandled = false
    DispatchQueue.main.async { () -> Void in
        updates.updateReadyWithConsent(pipe.fileHandleForWriting)
        DispatchQueue.main.async { () -> Void in
            readyHandled = true
        }
    }
    check(
        waitFor(3) { () -> Bool in
            return readyHandled
        } && !NSApp.isActive && (NSApp.modalWindow == nil), "后台准备完成后主队列继续处理事件，xst 留在后台")
    NSApp.unhide(nil)
    NSApp.activate(ignoringOtherApps: true)
    waitForSheetButton(host, "关闭其他弹窗")?.performClick(nil)
    let later = waitForSheetButton(host, "稍后重启")
    let restart: NSWindow! = host.attachedSheet
    updates.check()
    updates.showAvailableRelease()
    var handledWhileShowing = false
    DispatchQueue.main.async { () -> Void in
        handledWhileShowing = true
    }
    check(
        waitFor(3) { () -> Bool in
            return handledWhileShowing
        } && host.attachedSheet == restart, "弹窗显示时主队列继续执行，重复检查复用重启提示")
    check(later?.keyEquivalent == "\r", String(format: "回车默认稍后重启 (%@)", later?.keyEquivalent ?? ""))
    let enter: NSEvent! = NSEvent.keyEvent(
        with: NSEvent.EventType.keyDown, location: NSZeroPoint, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: restart.windowNumber, context: nil,
        characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
    check(restart.performKeyEquivalent(with: enter), "重启确认响应回车")
    check(
        waitFor(3) { () -> Bool in
            return (host.attachedSheet == nil)
        }, "回车关闭重启提示")
    pump(0.2)
    check((host.attachedSheet == nil), "取消后没有重复重启提示")
    check(!application.requestedExit && (updates.availabilitySymbol == "arrow.clockwise.circle.fill"), "稍后重启保留已准备好的更新")
    host.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    updates.check()
    waitForSheetButton(host, "立即重启")?.performClick(nil)
    var bytes = [CChar](repeating: 0, count: 2)
    let fd: CInt = pipe.fileHandleForReading.fileDescriptor
    _ = fcntl(fd, F_SETFL, O_NONBLOCK)
    check(
        waitFor(3) { () -> Bool in
            return application.requestedExit
        } && read(fd, &bytes, 2) == 1 && bytes[0] == 89 && read(fd, &bytes, 2) == 0, "立即重启只向安装助手发送一次确认并关闭管道")
    application.requestedExit = false
    updates.stopMonitoring()
    check(
        waitFor(3) { () -> Bool in
            return (host.attachedSheet == nil)
        }, "重启确认已关闭")
    host.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    updates._transferTag = "v0.2.0"
    updates.check()
    waitForSheetButton(host, "关闭")
    let prepared: Pipe! = Pipe()
    updates.updateReadyWithConsent(prepared.fileHandleForWriting)
    waitForSheetButton(host, "立即重启")
    updates.stopMonitoring()
    check(
        waitFor(3) { () -> Bool in
            return (host.attachedSheet == nil)
        } && !application.requestedExit, "重启确认替换下载提示，退出时清理弹窗")
    host.close()
    NSLog("PASS 后台更新、弹窗排队、键盘焦点和重启确认")
}
@MainActor func closeRootSplitTest(_ win: NSWindow!, _ cfg: Config!) {
    let appearance = cfg.values["appearance"] as? String
    let originalSize: NSSize = win.contentRect(forFrameRect: win.frame).size
    for mode in ["dark", "light"] {
        let compact: Bool = (mode == "light")
        cfg.setValueAt(["appearance"], value: mode)
        if compact {
            win.setContentSize(NSMakeSize(290, 182))
        }
        win.contentView?.layoutSubtreeIfNeeded()
        let menu: NSMenu! = NSApp.mainMenu
        let left: Terminal! = win.firstResponder as? Terminal
        shortcut(menu, win, "D", [NSEvent.ModifierFlags.command, NSEvent.ModifierFlags.shift], 2)
        let bottom: Terminal! = win.firstResponder as? Terminal
        win.makeFirstResponder(left)
        shortcut(menu, win, "d", NSEvent.ModifierFlags.command, 2)
        let right: Terminal! = win.firstResponder as? Terminal
        let top: NSSplitView! = left.superview as? NSSplitView
        let root: NSSplitView! = bottom.superview as? NSSplitView
        check(
            (top != nil) && top.isVertical && top == right.superview && (root != nil) && !root.isVertical
                && root.subviews.first == top && root.subviews.last == bottom && win.makeFirstResponder(bottom)
                && win.firstResponder == bottom, "上方两个分屏、下方通栏并聚焦底部")
        verifyShellInput(win)
        let topHeight: CGFloat = NSHeight(left.bounds)
        if compact {
            committed(bottom, " exit")
            returnKey(bottom)
        } else {
            shortcut(menu, win, "w", NSEvent.ModifierFlags.command, 13)
        }
        check(
            waitFor(3) { () -> Bool in
                return (bottom.window == nil) && left.window == win && right.window == win
                    && NSHeight(left.visibleRect) > topHeight && NSHeight(right.visibleRect) > topHeight
                    && firstPaintedRow(left) != nil && firstPaintedRow(right) != nil && win.firstResponder == left
                    && left._caret != nil
            }, "关闭底部分屏后左右终端填满窗口并恢复绘制和光标")
        verifyShellInput(win)
        check(win.makeFirstResponder(right) && win.firstResponder == right, "右侧分屏可获得键盘焦点")
        verifyShellInput(win)
        shortcut(menu, win, "w", NSEvent.ModifierFlags.command, 13)
        check(win.firstResponder == left && (right.window == nil), "再次关闭分屏后恢复到左侧终端")
    }
    win.setContentSize(originalSize)
    cfg.setValueAt(["appearance"], value: appearance)
}
// AppKit returns the Dock image in the display's color space and pixel format.
@MainActor func dockShowsIcon(_ style: String!) -> Bool {
    func sample(_ icon: NSImage?) -> [UInt8] {
        guard let image = icon?.cgImage(forProposedRect: nil, context: nil, hints: nil),
            let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { fatalError("程序坞图标资源可读取") }
        var pixels = [UInt8](repeating: 0, count: 4096)
        pixels.withUnsafeMutableBytes { bytes in
            guard
                let c = CGContext(
                    data: bytes.baseAddress, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { fatalError("图标位图") }
            c.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        return pixels
    }
    let left = sample(NSApp.applicationIconImage)
    let right = sample(xAppIcon(style, 512))
    return zip(left, right).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } < 3 * left.count
}
@MainActor func downloadProgressTest(_ app: App!, _ window: NSWindow!) {
    let updates: Updates! = app.updates
    let task = DownloadFixture()
    updates._transferTag = "v0.2.0"
    updates._download = task
    let focus: NSResponder! = window.firstResponder
    let size: NSSize = window.contentRect(forFrameRect: window.frame).size
    window.setContentSize(NSMakeSize(290, 182))
    let appearance: NSAppearance! = window.appearance
    for mode in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
        window.appearance = NSAppearance(named: mode)
        task.countOfBytesReceived = 1024
        task.countOfBytesExpectedToReceive = -1
        updates.sampleDownload()
        check((updates.downloadPercent == nil) && !updates.availabilityText.contains("%"), "未知总量不显示虚假百分比")
        task.countOfBytesReceived = 0
        task.countOfBytesExpectedToReceive = 4096
        updates.sampleDownload()
        check(updates.downloadPercent == 0, "已知总量且尚未收到数据时显示零进度")
        task.countOfBytesReceived = 1024
        updates.sampleDownload()
        pump(0.1)
        let accessory: NSTitlebarAccessoryViewController! = (window as? TerminalWindow)?.releaseAccessory
        let button: NSButton! = accessory.view as? NSButton
        let quarter = buttonSnapshot(button)
        check(button.accessibilityLabel()?.contains("25%") == true && !NSIsEmptyRect(button.visibleRect), "小窗口显示下载进度")
        task.countOfBytesReceived = 3072
        updates.sampleDownload()
        pump(0.1)
        check(
            button.toolTip?.contains("75%") == true && (quarter != nil) && quarter != buttonSnapshot(button)
                && window.firstResponder == focus, "圆环随下载变化并保持终端焦点")
    }
    updates.showAvailableRelease()
    let close = waitForSheetButton(window, "关闭")
    let bar: NSProgressIndicator! = updates._progressBar
    check(!bar.isIndeterminate && bar.doubleValue == 75, "详情同步当前下载进度")
    task.countOfBytesReceived = 4096
    updates.sampleDownload()
    check(bar.doubleValue == 100, "打开的详情实时更新")
    close?.performClick(nil)
    check(
        waitFor(3) { () -> Bool in
            return (window.attachedSheet == nil)
        } && updates.downloadPercent?.intValue == 100, "关闭详情保留后台下载")
    updates._download = nil
    updates._transferTag = nil
    updates.sampleDownload()
    window.appearance = appearance
    window.setContentSize(size)
    window.makeKeyAndOrderFront(nil)
    NSLog("PASS 后台下载圆环、详情与终端焦点")
}
@MainActor func dockTest(_ cfg: Config!) {
    cfg.setValueAt(["appIcon"], value: "classic")
    let helper: URL! = URL(
        fileURLWithPath: "build/xst.app/Contents/Helpers/xst-settings.app/Contents/MacOS/xst-settings")
    let app: App! = App(config: cfg, helper: helper)
    let previousDelegate = NSApp.delegate
    NSApp.delegate = app
    defer { NSApp.delegate = previousDelegate }
    app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: NSApp))
    check(NSApp.mainMenu?.items.map(\.title) == ["xst", "文件", "编辑", "视图", "窗口", "帮助"], "中文菜单顺序")
    check(
        waitFor(3) { () -> Bool in
            return NSApp.keyWindow?.contentView is WindowTint
        }, "终端窗口已完成显示")
    let first: NSWindow! = NSApp.keyWindow
    downloadProgressTest(app, first)
    check(dockShowsIcon("classic"), "启动时使用已保存的经典图标")
    let preferences = Config(directory: cfg.fileURL.deletingLastPathComponent())
    preferences.setValueAt(["menuBarExtra"], value: true)
    for style in ["cursor-cat", "classic", "cursor-cat"] {
        preferences.setValueAt(["appIcon"], value: style)
        let menuIcon: Data! = xMenuIcon(style)?.tiffRepresentation
        check(
            waitFor(3) { () -> Bool in
                let extra: NSStatusItem! = app.extra
                return (cfg.values["appIcon"] as? String == style) && dockShowsIcon(style)
                    && extra.button?.image?.isTemplate == true && extra.button?.image?.tiffRepresentation == menuIcon
            }, "外部设置切换后立即更新程序坞和菜单栏图标")
    }
    cfg.setValueAt(["menuBarExtra"], value: false)
    let appMenu: NSMenu! = NSApp.mainMenu?.items.first?.submenu
    check(
        appMenu.item(withTitle: "设置")?.keyEquivalent == ","
            && appMenu.item(withTitle: "检查更新")?.action == NSSelectorFromString("updates:"), "应用菜单完整显示设置和检查更新")
    let appearance: NSAppearance! = NSApp.appearance
    let native: NSWindow! = NSWindow(
        contentRect: NSMakeRect(0, 0, 270, 150),
        styleMask: [
            NSWindow.StyleMask.titled, NSWindow.StyleMask.closable, NSWindow.StyleMask.resizable,
            NSWindow.StyleMask.miniaturizable,
        ], backing: .buffered, defer: false)
    native.isReleasedWhenClosed = false
    for mode in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
        NSApp.appearance = NSAppearance(named: mode)
        for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            let button: NSButton! = first.standardWindowButton(kind)
            let reference: NSButton! = native.standardWindowButton(kind)
            check(
                button != nil && reference != nil && !button.isHidden && button.controlSize == reference.controlSize
                    && NSEqualSizes(button.frame.size, reference.frame.size), "终端窗口按钮使用系统默认尺寸")
        }
        first.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        menuAction(appMenu, "关于 xst")
        waitForSheetButton(first, "GitHub")
        if #available(macOS 26, *), let tint = first.contentView as? WindowTint,
            tint.surface?.backdrop.isHidden == false
        {
            let saved = cfg.values["opacity"] as? Double ?? 1.0
            check(tint.ground.mask != nil, "无壁纸时关于面板局部透出环境光")
            cfg.setValueAt(["opacity"], value: 1.0)
            check(tint.ground.mask == nil, "不透明终端不透出桌面")
            cfg.setValueAt(["opacity"], value: saved)
            check(tint.ground.mask != nil, "恢复半透明后面板再次透光")
        }
        check(showsDockIcon(first.attachedSheet?.contentView, cfg.values["appIcon"] as? String), "关于弹窗显示程序坞图标")
        waitForSheetButton(first, "好")?.performClick(nil)
        check(
            waitFor(3) { () -> Bool in
                return (first.attachedSheet == nil)
            }, "关于弹窗正常关闭")
        check((first.contentView as? WindowTint)?.ground.mask == nil, "关闭后恢复整窗底色")
        first.makeKeyAndOrderFront(nil)
    }
    native.close()
    NSApp.appearance = appearance
    let originalOpacity: CGFloat = ((cfg.values["opacity"] as? NSNumber)?.doubleValue ?? 0)
    let tint = first.contentView as! WindowTint
    let originalMode = cfg.values["appearance"] as? String ?? "system"
    let focus = first.firstResponder
    var material: NSView?
    for mode in ["light", "dark"] {
        cfg.setValueAt(["appearance"], value: mode)
        let theme = WindowTheme(cfg.colors())
        for level in [1.0, 0.95, 0.5, 0.45, 0.0] {
            cfg.setValueAt(["opacity"], value: level)
            first.displayIfNeeded()
            let expected = theme.solid ? 1.0 : level
            let glass = expected > 0 && expected < 1
            let ground = tint.ground
            let backdrop = tint.surface?.backdrop
            if glass {
                guard let backdrop else { fatalError("半透明终端缺少玻璃背景") }
                if #available(macOS 26, *) {
                    check((backdrop as? NSGlassEffectView)?.style == .regular, "终端使用常规液态玻璃")
                } else {
                    check((backdrop as? NSVisualEffectView)?.blendingMode == .behindWindow, "旧系统使用窗口背后的磨砂")
                }
                check(material == nil || material === backdrop, "切换配色和透明度复用同一个背景")
                material = backdrop
                check(
                    !backdrop.isHidden && backdrop.superview === tint && tint.subviews.first === backdrop
                        && backdrop.frame.contains(tint.bounds), "单层玻璃位于所有终端内容下方并覆盖标题栏")
                check(
                    backdrop.appearance?.name == (theme.dark ? .darkAqua : .aqua)
                        && abs(backdrop.alphaValue - min(1, level * 2)) < 0.001, "玻璃明暗和透光跟随配置")
            } else {
                check(backdrop?.isHidden != false, "全透明、实色和辅助功能回退时不叠加玻璃")
            }
            // WindowServer composites the glass. Sample the independently drawn tint and wallpaper above it.
            var pixel = [UInt8](repeating: 0, count: 4)
            pixel.withUnsafeMutableBytes { bytes in
                guard
                    let c = CGContext(
                        data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                    let layer = glass ? ground.superlayer : tint.layer
                else { fatalError("窗口背景采样") }
                c.translateBy(x: -layer.bounds.midX, y: -layer.bounds.midY)
                layer.render(in: c)
            }
            let wash: Double = glass ? (theme.dark ? 0.72 : 0.64) : 1
            check(abs(Double(pixel[3]) / 255 - expected * wash) < 0.02, "终端主题底色和背景不透明度按层合成")
            check(
                !first.isOpaque && first.backgroundColor.alphaComponent == 0
                    && abs(ground.opacity - Float(expected)) < 0.001
                    && first.alphaValue == 1 && first.firstResponder === focus, "玻璃不改变窗口、终端文字透明度或输入焦点")
        }
    }
    cfg.setValueAt(["appearance"], value: originalMode)
    cfg.setValueAt(["opacity"], value: originalOpacity)
    var dock: NSMenu! = app.applicationDockMenu(NSApp)
    menuAction(dock, "新建窗口")
    let second: NSWindow! = NSApp.keyWindow
    check(second != nil && second != first, "Dock 新建独立窗口")
    menuAction(dock, "新建标签页")
    let homeTitle = (xDefaultShell() as NSString).lastPathComponent + " ~"
    check(second == NSApp.keyWindow && second.title == homeTitle + " · 2", "Dock 新建标签路由")
    cfg.setValueAt(["language"], value: "en")
    dock = app.applicationDockMenu(NSApp)
    check(
        dock.indexOfItem(withTitle: "New Tab") >= 0
            && NSApp.mainMenu?.items.map(\.title) == ["xst", "File", "Edit", "View", "Window", "Help"], "切换英文菜单")
    guard let active = second.firstResponder as? Terminal, let context = paneMenu(active) else {
        fatalError("未找到终端右键菜单")
    }
    let entry = context.item(withTitle: "Settings")
    check(entry?.target === app && entry?.action == #selector(App.settings(_:)), "英文右键设置使用应用菜单的动作")
    menuAction(context, "Settings")
    let contextPID = app.settings?.pid ?? 0
    check(contextPID > 0 && second.firstResponder === active, "右键设置打开助手且保留终端焦点")
    menuAction(NSApp.helpMenu, "Keyboard Shortcuts…")
    let panel: SettingsProcess! = app.settings
    let panelPID: pid_t = panel.pid
    check(panelPID == contextPID && panelPID > 0, "帮助与右键设置复用同一设置进程")
    panel.showPage(SettingsPage.current)
    check(panel.pid == panelPID, "重复打开复用同一个设置进程")
    panel.stop()
    check(
        waitFor(5) { () -> Bool in
            return kill(panelPID, 0) == -1 && errno == ESRCH
        }, "关闭通道后设置进程完全退出")
    let guide: Settings! = Settings(config: cfg)
    guide.showShortcuts()
    guide.showWindow(nil)
    check(guide.selectedPage == 3, "快捷键页")
    verifyRecording(guide, cfg)
    let navigation = guide._navigation.arrangedSubviews.compactMap { $0 as? NSButton }
    check(
        navigation.count == SettingsPage.count.rawValue && navigation[4].title == "Remote Hosts"
            && navigation[5].title == "Network Proxy" && navigation.last?.title == "About", "代理排在远程主机和关于之间")
    navigation[4].performClick(nil)
    check(guide.selectedPage == SettingsPage.remoteHosts.rawValue && guide._remoteHosts != nil, "第五项打开远程主机")
    navigation[5].performClick(nil)
    check(guide.selectedPage == SettingsPage.proxy.rawValue && guide.proxyForm != nil, "第六项打开网络代理")
    navigation.last?.performClick(nil)
    check(guide.selectedPage == SettingsPage.about.rawValue, "最后一项打开关于")
    let github = buttonNamed(guide.window?.contentView, "GitHub")
    guide.window?.setContentSize(guide.window!.contentMinSize)
    guide.window?.contentView?.layoutSubtreeIfNeeded()
    let aboutPage: NSView! = guide._pages[SettingsPage.about.rawValue]
    check(showsDockIcon(aboutPage, cfg.values["appIcon"] as? String), "最小窗口下的关于设置页显示程序坞图标")
    check(
        github?.target === guide && github?.action == NSSelectorFromString("openRepository:")
            && NSContainsRect(
                guide.window!.contentView!.bounds, github!.convert(github!.bounds, to: guide.window?.contentView))
            && guide.window?.makeFirstResponder(github) == true, "最小窗口下 GitHub 按钮可见且可获得焦点")
    guide.close()
    NSApp.activate(ignoringOtherApps: true)
    second.makeKeyAndOrderFront(nil)
    check(
        waitFor(3) { () -> Bool in
            return NSApp.isActive && second.isKeyWindow
        }, "终端窗口重新获得键盘焦点")
    let baseSize: Int = ((cfg.values["font"] as? Profile)?["size"] as? Int ?? 0)
    shortcut(NSApp.mainMenu, second, "=", NSEvent.ModifierFlags.command, 24)
    check(((cfg.values["font"] as? Profile)?["size"] as? Int ?? 0) == baseSize + 1, "⌘= 放大字号")
    shortcut(NSApp.mainMenu, second, "+", [NSEvent.ModifierFlags.command, NSEvent.ModifierFlags.shift], 24)
    check(((cfg.values["font"] as? Profile)?["size"] as? Int ?? 0) == baseSize + 2, "⌘+ 放大字号")
    shortcut(NSApp.mainMenu, second, "-", NSEvent.ModifierFlags.command, 27)
    check(((cfg.values["font"] as? Profile)?["size"] as? Int ?? 0) == baseSize + 1, "⌘− 缩小字号")
    cfg.setValueAt(["font", "size"], value: baseSize)
    let jump: NSMenu! = NSApp.mainMenu?.item(withTitle: "Window")?.submenu?.item(withTitle: "Go to Tab")?.submenu
    shortcut(jump, second, "1", NSEvent.ModifierFlags.command, 18)
    check((second.title == homeTitle), "按位置跳转第一个标签")
    shortcut(jump, second, "9", NSEvent.ModifierFlags.command, 25)
    check(second.title.hasSuffix(" · 2"), "跳转最后一个标签")
    let closing: Terminal! = second.firstResponder as? Terminal
    shortcut(NSApp.mainMenu, second, "d", NSEvent.ModifierFlags.command, 2)
    shortcut(NSApp.mainMenu, second, "w", NSEvent.ModifierFlags.command, 13)
    check(second.firstResponder == closing, "⌘W 优先关闭活动分屏")
    shortcut(NSApp.mainMenu, second, "w", NSEvent.ModifierFlags.command, 13)
    let survivor: Terminal! = second.firstResponder as? Terminal
    check(
        (survivor != nil) && survivor != closing && survivor.window == second && (closing.window == nil)
            && survivor._hasFocus && (second.title == homeTitle), "关闭第二个标签后焦点回到仅剩的终端")
    check(
        waitFor(3) { () -> Bool in
            return survivor._renderer != nil && survivor._caret != nil
        }, "剩余终端已绘制光标")
    shortcut(NSApp.mainMenu, second, "a", .command, 0)
    check(survivor._head > survivor._anchor && second.firstResponder == survivor, "⌘A 全选当前终端并保留焦点")
    verifyShellInput(second)
    closeRootSplitTest(second, cfg)
    let original: NSRect = second.frame
    var top: NSPoint = NSMakePoint(NSWidth(second.frame) / 2, NSMaxY(second.contentLayoutRect) + 8)
    tabMouse(second, NSEvent.EventType.leftMouseDown, top, 2)
    pump(0.3)
    check(!NSEqualRects(original, second.frame), "标题栏双击缩放")
    top = NSMakePoint(NSWidth(second.frame) / 2, NSMaxY(second.contentLayoutRect) + 8)
    tabMouse(second, NSEvent.EventType.leftMouseDown, top, 2)
    pump(0.3)
    check(NSEqualRects(original, second.frame), "标题栏双击恢复")
    let windowList: NSMenu! = NSApp.mainMenu?.item(withTitle: "Window")?.submenu
    windowList.delegate?.menuNeedsUpdate?(windowList)
    var firstItem: NSMenuItem! = nil
    for item in windowList.items {
        if item.target === first {
            firstItem = item
        }
    }
    check(
        (firstItem != nil) && ((firstItem?.representedObject) == nil)
            && NSApp.sendAction(firstItem!.action!, to: firstItem?.target, from: firstItem)
            && waitFor(2) { () -> Bool in
                return NSApp.keyWindow == first
            }, "窗口菜单通过弱目标激活对应窗口")
    second.close()
    check((NSApp as? FixtureApplication)?.requestedExit == false, "其他窗口还有标签时继续运行")
    first.close()
    check((NSApp as? FixtureApplication)?.requestedExit == true, "最后一个终端关闭时退出应用")
    cfg.setValueAt(["language"], value: "zh-Hans")
    app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification, object: NSApp))
    cfg.changed = nil
    NSLog("PASS 数字切换、标题栏缩放、设置进程回收与最后标签退出")
}
@MainActor func fontPicker(_ view: NSView!) -> NSPopUpButton? {
    if view.identifier?.rawValue == "font.family" {
        return view as? NSPopUpButton
    }
    for child in view.subviews {
        let found = fontPicker(child)
        if found != nil {
            return found
        }
    }
    return nil
}
@MainActor func fontMenuTest(_ cfg: Config!) {
    hasMeslo = false
    let panel = FontListFixture(config: cfg)
    let picker = fontPicker(panel?.window?.contentView)
    check(picker?.selectedItem?.representedObject as? String == "System Mono", "默认系统等宽字体")
    check(picker?.numberOfItems == 1, "展开字体菜单前只加载已选字体")
    NotificationCenter.default.post(name: NSPopUpButton.willPopUpNotification, object: picker)
    var entry: NSMenuItem! = picker?.item(at: 1)
    check(
        entry.action == NSSelectorFromString("downloadMeslo:") && entry.toolTip?.hasSuffix("/Meslo.zip") == true,
        "未安装时官方下载入口")
    hasMeslo = true
    NotificationCenter.default.post(name: NSFont.fontSetChangedNotification, object: nil)
    NotificationCenter.default.post(name: NSPopUpButton.willPopUpNotification, object: picker)
    entry = picker?.item(at: 1)
    check(entry.title.contains("推荐") && (entry.representedObject as? String == "MesloLGS Nerd Font Mono"), "安装后显示推荐标记")
    check(picker?.selectedItem?.representedObject as? String == "System Mono", "安装不改变设置")
}
@MainActor func caretInTerminal(_ term: Terminal!) -> NSRect {
    let caret: CALayer! = term._caret
    let renderer: NSView! = term._renderer
    check(caret != nil && caret.superlayer == renderer.layer, "活动终端已绘制光标")
    return renderer.convert(renderer.convertFromLayer(caret.frame), to: term)
}
@MainActor func clipboardSelectionTest(_ cfg: Config!) {
    let session: Session! = Session()
    let term = Terminal(config: cfg, session: session)
    let win: NSWindow! = NSWindow(
        contentRect: NSMakeRect(0, 0, 400, 160), styleMask: NSWindow.StyleMask.titled, backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    win.contentView = term
    win.makeKeyAndOrderFront(nil)
    win.makeFirstResponder(term)
    pump(0.1)
    term.consume("中文  A\r\n\r\nlast".data(using: .utf8)!)
    let ch: CGFloat = term._ch
    let cw: CGFloat = term._cw
    let start: NSPoint = term.convert(NSMakePoint(12, NSHeight(term.bounds) - 12 - ch / 2), to: nil)
    let end: NSPoint = term.convert(NSMakePoint(12 + 4 * cw, NSHeight(term.bounds) - 12 - 2.5 * ch), to: nil)
    NSApp.activate(ignoringOtherApps: true)
    win.makeKeyAndOrderFront(nil)
    pump(0.2)
    let renderer: NSView! = term._renderer
    let originalCaret = caretInTerminal(term)
    check(NSEqualRects(renderer.frame, term.bounds), "少量输出时保持分屏画布")
    tabMouse(win, NSEvent.EventType.leftMouseDown, start, 1)
    tabMouse(win, NSEvent.EventType.leftMouseDragged, end, 1)
    tabMouse(win, NSEvent.EventType.leftMouseUp, end, 1)
    check(
        NSEqualRects(renderer.frame, term.bounds) && NSEqualRects(originalCaret, caretInTerminal(term)),
        "跨行拖选时光标留在原输入位置")
    let board: NSPasteboard! = NSPasteboard.withUniqueName()
    term.copyToBoard(board)
    check(
        (board.string(forType: .string) == "中文  A\n\nlast"),
        String(
            format: "选择复制一次，起点 %@ 终点 %@，文本 %@", NSNumber(value: term._anchor), NSNumber(value: term._head),
            board.string(forType: .string) ?? ""))
    tabMouse(win, NSEvent.EventType.leftMouseDown, end, 1)
    tabMouse(win, NSEvent.EventType.leftMouseUp, end, 1)
    check(NSEqualRects(renderer.frame, term.bounds) && NSEqualRects(originalCaret, caretInTerminal(term)), "清除选区后光标仍对齐")
    let word: NSPoint = NSMakePoint(start.x + cw * 3.8, start.y)
    tabMouse(win, NSEvent.EventType.leftMouseDown, word, 2)
    tabMouse(win, NSEvent.EventType.leftMouseUp, word, 2)
    term.copyToBoard(board)
    check((board.string(forType: .string) == "中文"), "双击宽字符右半格选择并复制词块")
    term.consume("\u{1b}[0m\u{1b}[2J\u{1b}[Hx".data(using: .utf8)!)
    let backingBounds: NSRect = renderer.convertToBacking(renderer.bounds)
    var i: Int = 0
    while i < 20 {
        defer {
            i += 1
        }
        term.consume("\r\n\u{1b}[44m ~ \u{1b}[0m ".data(using: .utf8)!)
        check(
            NSEqualRects(renderer.frame, term.bounds)
                && NSEqualRects(renderer.convertToBacking(renderer.bounds), backingBounds), "彩色提示符连续换行和滚屏时保持画布尺寸")
    }
    let colsBefore: Int = Int(term.cols)
    let rowsBefore: Int = term.rows
    let edge: String! = String(format: "\u{1b}7\u{1b}[%ld;%ldH中\u{1b}8", CLong(term.rows), CLong(term.cols) - 1)
    term.consume(edge.data(using: .utf8)!)
    check(
        NSEqualRects(term._renderer.frame, term.bounds) && term.cols == colsBefore && term.rows == rowsBefore,
        "右下角内容保留原画布和网格")
    let log = "\u{1b}[H\u{1b}[2J\u{1b}[3J" + (0..<120).map { String(format: "line %03d\r\n", $0) }.joined()
    term.consume(log.data(using: .utf8)!)
    let firstRow: () -> String? = {
        let origin = term.boundaryAtPoint(NSMakePoint(0, NSMaxY(term.bounds)))
        term._anchor = origin
        term._head = origin + UInt64(term.cols)
        term.copyToBoard(board)
        return board.string(forType: .string)
    }
    let outputBar: NSControl! = term._scroller
    check(outputBar.window == win, "日志自动滚动时也显示滑块")
    let rep: NSBitmapImageRep! = outputBar.bitmapImageRepForCachingDisplay(in: outputBar.bounds)
    outputBar.cacheDisplay(in: outputBar.bounds, to: rep)
    let thumb: NSColor! = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh - 12)
    let opposite: NSColor! = rep.colorAt(x: rep.pixelsWide / 2, y: 12)
    check(abs(thumb.alphaComponent - opposite.alphaComponent) > 0.3, "滑块和轨道实际绘制不同透明度")
    let latest = firstRow()
    func wheel(_ units: CGScrollEventUnit, _ delta: Int32) {
        guard
            let cg = CGEvent(
                scrollWheelEvent2Source: nil, units: units, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0),
            let event = NSEvent(cgEvent: cg)
        else { fatalError("创建滚轮事件") }
        term.scrollWheel(with: event)
    }
    wheel(.line, 500)
    let indicator: HistoryScroller! = term._scroller
    check(
        indicator.window == win && indicator.doubleValue == 0 && indicator.knobProportion < 1
            && NSHeight(indicator.knobRect()) >= 28, "滚动到顶部显示滑块")
    check((firstRow() == "line 000") && latest != "line 000", "滚轮可向上查看并复制最早输出")
    term.selectAll(nil)
    term.copyToBoard(board)
    check(board.string(forType: .string) == (0..<120).map { String(format: "line %03d", $0) }.joined(separator: "\n"),
        "从历史顶部全选复制到最新输出，不附加空白行")
    let top: NSPoint = term.convert(NSMakePoint(12, NSMaxY(term.bounds) - 8), to: nil)
    let bottom: NSPoint = term.convert(NSMakePoint(12 + 8 * cw, 8), to: nil)
    tabMouse(win, NSEvent.EventType.leftMouseDown, top, 1)
    tabMouse(win, NSEvent.EventType.leftMouseDragged, bottom, 1)
    check(
        waitFor(3) { () -> Bool in
            return term.selectionText()?.contains("line 015") == true
        }, "拖到下边缘并停住可选中屏外行")
    tabMouse(win, NSEvent.EventType.leftMouseUp, bottom, 1)
    term.copyToBoard(board)
    let across: String! = board.string(forType: .string)
    pump(0.15)
    check(across.hasPrefix("line 000\nline 001") && across == term.selectionText(), "跨屏复制包含起始行，松手后停止滚动")
    tabMouse(win, NSEvent.EventType.leftMouseDown, bottom, 1)
    tabMouse(win, NSEvent.EventType.leftMouseDragged, top, 1)
    check(
        waitFor(3) { () -> Bool in
            return term.selectionText()?.hasPrefix("line 000\n") == true
        }, "向上拖选回到首行")
    tabMouse(win, NSEvent.EventType.leftMouseUp, top, 1)
    term.copyToBoard(board)
    check((board.string(forType: .string) == across), "反向跨屏拖选复制相同文本")
    indicator.doubleValue = 0.5
    indicator.sendAction(indicator.action, to: indicator.target)
    let middle = firstRow()
    check(middle != nil && middle != "line 000" && middle != latest, "滑块可定位中间历史")
    wheel(.pixel, -10000)
    check((firstRow() == latest) && indicator.doubleValue == 1, "连续像素滚动返回底部")
    check(
        waitFor(2) { () -> Bool in
            return (indicator.superview == nil)
        }, "停止滚动后隐藏滑块")
    check(term.findText("line 037", backward: true) && (term.selectionText() == "line 037"), "搜索定位并选中历史行")
    board.releaseGlobally()
    win.close()
}
@MainActor func presetTest(_ cfg: Config!) {
    cfg.setValueAt(["appearance"], value: "dark")
    let custom = cfg.colors()
    cfg.setValueAt(["dark", "preset"], value: "Catppuccin")
    check(
        (cfg.colors()["background"] as? String == "#1E1E2E") && (cfg.colors()["ansi"] as? [String])?[4] == "#89B4FA",
        "Codex 源配色映射")
    cfg.setValueAt(["dark", "preset"], value: "")
    check(cfg.colors()["foreground"] as? String == custom["foreground"] as? String, "恢复自定义配色")
    cfg.setValueAt(["dark", "preset"], value: "Dracula")
    cfg.setValueAt(["dark", "accent"], value: "#123456")
    check(
        (cfg.colors()["background"] as? String == "#282A36") && (cfg.colors()["accent"] as? String == "#123456")
            && ((cfg.values["dark"] as? Profile)?["preset"] as? String)?.isEmpty != false, "编辑预设派生自定义主题")
    cfg.setValueAt(["appearance"], value: "system")
}
@main @MainActor enum IntegrationTests {
    static func main() {
        autoreleasepool { () -> Void in
            _ = FixtureApplication.shared
            NSApp.setActivationPolicy(.regular)
            NSApp.finishLaunching()
            let dir: URL! = URL(
                fileURLWithPath: (NSTemporaryDirectory() as NSString).appendingPathComponent(UUID().uuidString))
            let cfg = Config(directory: dir)
            let file: URL! = dir.appendingPathComponent("config.json")
            let defaults = cfg.values
            check(defaults["opacity"] as? Double == 0.5, "新配置默认背景不透明度为 50%")
            check((defaults["appIcon"] as? String == "cursor-cat"), "新配置默认使用幻彩光标猫")
            let cases: [(String, ComparisonResult)] = [
                ("v0.2.0", ComparisonResult.orderedDescending), ("0.0.9", ComparisonResult.orderedAscending),
                ("0.1.0", ComparisonResult.orderedSame), ("v0.10.0", ComparisonResult.orderedDescending),
            ]
            for tc in cases {
                var valid = false
                check(xCompareRelease(tc.0, "0.1.0", &valid) == tc.1 && valid, "版本比较")
            }
            updateTests()
            settingsUpdateChecks()
            settingsUpdatePipeTest(cfg)
            capsuleAlignmentTest()
            terminalProxyTest()
            try! sharedStorageTest()
            savedRemoteHostsTest()
            sftpWindowTest(dir)
            var valid = false
            _ = xCompareRelease("v1.2.beta", "0.1.0", &valid)
            check(!valid, "无效标签")
            cfg.setValueAt(["opacity"], value: 0.75)
            check(readFile(file.path)?.contains("0.75") == true, "设置写入磁盘")
            check(writeFile("{", file, false), "写入临时测试文件")
            check(
                waitFor(2) { () -> Bool in
                    return cfg.errorMessage?.isEmpty == false
                }, "原地编辑触发无效 JSON 提示")
            cfg.setValueAt(["opacity"], value: 1)
            check((readFile(file.path) == "{") && cfg.values["opacity"] as? Double == 0.75, "无效文件保留")
            var legacy = defaults
            legacy.removeValue(forKey: "commandCompletionAlert")
            legacy.removeValue(forKey: "appIcon")
            legacy.removeValue(forKey: "terminalProxy")
            legacy["language"] = "en"
            try! JSONSerialization.data(withJSONObject: legacy).write(to: file, options: .atomic)
            check(
                waitFor(2) { () -> Bool in
                    return cfg.errorMessage == nil && (cfg.values["language"] as? String == "en")
                } && (cfg.values["commandCompletionAlert"] as? String == "visual"), "旧配置自动采用视觉提醒并保留所选语言")
            check((cfg.values["appIcon"] as? String == "cursor-cat"), "旧配置缺少图标项时使用幻彩光标猫")
            check(cfg.terminalProxy == TerminalProxy(), "旧配置缺少代理项时跟随系统代理")
            cfg.setValueAt(["appIcon"], value: "unknown")
            check((cfg.values["appIcon"] as? String == "cursor-cat"), "拒绝未提供的图标")
            try! JSONSerialization.data(withJSONObject: defaults).write(to: file, options: .atomic)
            check(
                waitFor(2) { () -> Bool in
                    return cfg.errorMessage == nil && ((cfg.values as NSDictionary).isEqual(to: defaults) == true)
                }, "原子替换恢复")
            liveResizeTest(cfg)
            compositionStabilityTest(cfg)
            clipboardSelectionTest(cfg)
            presetTest(cfg)
            fontMenuTest(cfg)
            let settings: Settings! = Settings(config: cfg)
            settings.showWindow(nil)
            let preferences: NSWindow! = settings.window
            settingsSearchTest(settings)
            let iconChoices = settings._iconChoices!
            check(
                (iconChoices[0].identifier?.rawValue == "cursor-cat") && iconChoices[0].image != nil
                    && iconChoices[1].image != nil && iconChoices[0].state == NSControl.StateValue.on, "两张预览卡默认选中幻彩光标猫")
            let sidebarLogo: NSImageView! = settings._sidebarLogo
            check(
                sidebarLogo.image?.isTemplate == false
                    && sidebarLogo.image?.tiffRepresentation == iconChoices[0].image?.tiffRepresentation
                    && sidebarLogo.contentTintColor == nil && xMenuIcon("cursor-cat")?.isTemplate == true,
                "侧栏复用彩色猫预览，菜单栏仍使用独立的单色模板")
            let classicChoice = iconChoices[1]
            let originalChoiceFrame: NSRect = classicChoice.frame
            let originalFocus: NSResponder! = preferences.firstResponder
            classicChoice.mouseEntered(with: NSEvent())
            check(
                classicChoice.layer!.borderWidth == 0 && classicChoice.focusRingType == .none
                    && (classicChoice.layer?.backgroundColor?.alpha ?? 0) > 0
                    && iconChoices[0].state == NSControl.StateValue.on && preferences.firstResponder == originalFocus
                    && (cfg.values["appIcon"] as? String == "cursor-cat"), "悬停只改变底色，不切换图标或抢占焦点")
            classicChoice.mouseExited(with: NSEvent())
            check(
                NSEqualRects(originalChoiceFrame, classicChoice.frame) && preferences.makeFirstResponder(classicChoice),
                "图标选项悬停前后位置稳定并支持键盘聚焦")
            for choice in iconChoices.reversed() {
                let preview: NSImageView! = choice.preview
                let center: NSPoint = preview.convert(
                    NSMakePoint(NSMidX(preview.bounds), NSMidY(preview.bounds)), to: choice.superview)
                check(choice.hitTest(center) == choice, "点击预览图仍命中整个图标选项")
                choice.performClick(nil)
                let pulse: CAKeyframeAnimation! = preview.layer?.animation(forKey: "xst.icon") as? CAKeyframeAnimation
                check(
                    sidebarLogo.layer?.animation(forKey: "xst.icon") == nil
                        && (xMotionEnabled()
                            ? pulse?.values?.count == 3 && abs(pulse.duration - 0.18) < 0.001 : pulse == nil),
                    "只在选项内的图标播放缩放反馈")
                settings.refresh()
                check(sidebarLogo.image?.tiffRepresentation == choice.image?.tiffRepresentation, "切换图标后侧栏与当前选项一致")
                let reopened = Config(directory: dir)
                check(
                    reopened.values["appIcon"] as? String == choice.identifier?.rawValue
                        && choice.state == NSControl.StateValue.on, "图标预览卡保存选择，重新读取一致")
            }
            for mode in ["light", "dark"] {
                cfg.setValueAt(["appearance"], value: mode)
                settings.refresh()
                let backdrop: NSView! = settings.surface.backdrop
                let solid: Bool =
                    NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                    || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                let selection: NSView! = settings._selectionGlass
                let active: NSButton! = settings._navButtons[settings.selectedPage]
                check(
                    selection.isHidden == solid && selection.layer?.borderWidth == 0
                        && NSEqualRects(selection.frame, active.convert(active.bounds, to: selection.superview))
                        && selection.hitTest(NSMakePoint(NSMidX(selection.frame), NSMidY(selection.frame))) == nil,
                    "侧栏选中玻璃与当前分类对齐且不拦截点击")
                let veil: NSView! = settings.surface.veil
                let expectedAlpha: CGFloat = (mode == "dark") ? 0.42 : 0.5
                if #available(macOS 26, *) {
                    let glass = backdrop as? NSGlassEffectView
                    check(glass?.style == .regular && glass?.contentView === veil, "设置窗口使用常规液态玻璃，保留局部透光")
                } else {
                    check((backdrop as? NSVisualEffectView)?.blendingMode == .behindWindow, "旧系统设置窗口使用桌面磨砂")
                }
                check(
                    backdrop.alphaValue == 1 && NSEqualRects(veil.frame, backdrop.bounds)
                        && abs((veil.layer?.backgroundColor?.alpha ?? 0) - expectedAlpha) < 0.01,
                    "设置窗口保持完整磨砂，只在主题底色上调整透明度")
                check(
                    backdrop.isHidden == solid && preferences.isOpaque == solid && preferences.alphaValue == 1
                        && NSContainsRect(backdrop.frame, preferences.contentView!.bounds)
                        && NSContainsRect(preferences.contentLayoutRect, settings._rail.frame),
                    "设置背景覆盖标题栏，侧栏避开窗口按钮，控件保持不透明")
                check(
                    solid
                        ? xHex(preferences.backgroundColor) == xHex(xColor(cfg.colors()["background"] as? String))
                        : preferences.backgroundColor.alphaComponent == 0, "设置窗口使用透明背景或主题实色回退")
                for surface in settings._groupSurfaces {
                    check(
                        surface.borderWidth == 0
                            && (solid ? surface.fillColor.alphaComponent == 1 : surface.fillColor.alphaComponent < 1),
                        "设置分组无边框，透明效果跟随系统")
                }
            }
            cfg.setValueAt(["appearance"], value: "system")
            settings.refresh()
            let hexField: NSTextField! = settings._cursorHex
            check(hexField.currentEditor() == nil, "打开设置不聚焦色值")
            preferences.makeFirstResponder(hexField)
            check(hexField.currentEditor() != nil, "色值可主动编辑")
            let editor: NSTextView! = hexField.currentEditor() as? NSTextView
            let editorRect: NSRect = hexField.convert(editor.bounds, from: editor)
            check(abs(NSMidY(editorRect) - NSMidY(hexField.bounds)) <= 1, "编辑文字垂直居中")
            settings.selectedPage = SettingsPage.terminal.rawValue
            settings.selectedPage = SettingsPage.appearance.rawValue
            check(
                hexField.currentEditor() == nil && NSWidth(hexField.bounds) >= 120 && NSHeight(hexField.bounds) >= 28,
                "切回外观保留留白并移开色值焦点")
            preferences.setContentSize(NSMakeSize(800, 490))
            let chosen: NSRect = preferences.frame
            settings.selectedPage = SettingsPage.shortcuts.rawValue
            let scroll: NSScrollView! = settings._scroll
            check(
                NSEqualRects(chosen, preferences.frame)
                    && abs(NSWidth(scroll.documentView!.frame) - scroll.contentSize.width) < 1
                    && NSHeight(scroll.documentView!.frame) > scroll.contentSize.height, "设置调整大小后切页保留尺寸并可滚动")
            var i: Int = 0
            while i < 2 {
                defer {
                    i += 1
                }
                let top: NSPoint = NSMakePoint(
                    NSWidth(preferences.frame) * 0.75, NSMaxY(preferences.contentLayoutRect) + 8)
                tabMouse(preferences, NSEvent.EventType.leftMouseDown, top, 2)
                pump(0.3)
                check(
                    NSEqualRects(chosen, preferences.frame) == (i == 1),
                    String(
                        format: "设置标题栏双击缩放与恢复 %d %@ -> %@", i, NSStringFromRect(chosen),
                        NSStringFromRect(preferences.frame)))
            }
            preferences.performMiniaturize(nil)
            check(
                waitFor(2) { () -> Bool in
                    return preferences.isMiniaturized
                }, "设置最小化")
            preferences.deminiaturize(nil)
            check(
                waitFor(2) { () -> Bool in
                    return !preferences.isMiniaturized
                }, "设置还原")
            settings.selectedPage = SettingsPage.terminal.rawValue
            let controls = settings._controls
            let alerts = controls.first { $0.identifier?.rawValue == "commandCompletionAlert" } as! NSPopUpButton
            check((alerts.selectedItem?.representedObject as? String == "visual"), "默认使用静音视觉提醒")
            for mode in ["sound", "off", "visual"] {
                alerts.selectItem(at: alerts.indexOfItem(withRepresentedObject: mode))
                alerts.sendAction(alerts.action, to: alerts.target)
                settings.refresh()
                check(
                    (cfg.values["commandCompletionAlert"] as? String == mode)
                        && alerts.selectedItem?.representedObject as? String == mode, "命令完成提醒设置保存并回显")
            }
            for key in ["cursor.follow", "cursor.blink", "menuBarExtra", "confirmRunningPrograms", "closeParticles"] {
                let control = controls.first { $0.identifier?.rawValue == key }
                check(control is NSSwitch, key)
                let toggle = control as! NSSwitch
                settings.window?.contentView?.layoutSubtreeIfNeeded()
                let visibleFrame: NSRect = toggle.convert(toggle.bounds, to: nil)
                check(
                    NSWidth(visibleFrame) > 0 && NSWidth(visibleFrame) < toggle.intrinsicContentSize.width
                        && NSHeight(visibleFrame) > 0 && NSHeight(visibleFrame) < toggle.intrinsicContentSize.height,
                    "设置开关宽高均小于原生默认尺寸")
                let original: NSControl.StateValue = toggle.state
                for state in [original == .on ? NSControl.StateValue.off : .on, original] {
                    toggle.state = state
                    toggle.sendAction(toggle.action, to: toggle.target)
                    let saved =
                        (key == "cursor.follow")
                        ? ((cfg.values["cursor"] as? Profile)?["color"] as? String == "accent")
                        : (cfg.values as NSDictionary).value(forKeyPath: key) as? Bool
                    check(saved == (state == .on), "开关写入配置")
                    settings.refresh()
                    check(toggle.state == state, "开关回显配置")
                }
            }
            settings.refresh()
            pump(0.15)
            settings.selectedPage = SettingsPage.appearance.rawValue
            preferences.makeFirstResponder(hexField)
            let blank: NSPoint = NSMakePoint(90, 80)
            tabMouse(preferences, NSEvent.EventType.leftMouseDown, blank, 1)
            tabMouse(preferences, NSEvent.EventType.leftMouseUp, blank, 1)
            check(hexField.currentEditor() == nil, "点击空白处结束色值编辑")
            let well = settings._controls.first { $0.identifier?.rawValue == "cursor.color" } as! NSColorWell
            NSApp.activate(ignoringOtherApps: true)
            preferences.makeKeyAndOrderFront(nil)
            well.scrollToVisible(well.bounds)
            pump(0.2)
            NSApp.sendAction(well.pulldownAction!, to: well.pulldownTarget, from: well)
            let palette: NSPopover! = settings._palettePopover
            let chips = palette.contentViewController?.view.subviews.compactMap { $0 as? PaletteChip } ?? []
            check(palette.isShown && chips.filter { $0.chosen }.count == 1, "色盘用单个标记显示当前选色")
            let chip: NSButton! = chips.last
            chip?.performClick(nil)
            check((cfg.values["cursor"] as? Profile)?["color"] as? String == chip?.toolTip, "点击色块保存光标颜色")
            settings.close()
            check(cfg.fileURL.path == file.path, "配置文件实际路径")
            tabHoverTest(cfg)
            paneContextMenuTest()
            workspaceTest(cfg)
            tabTransferTest(cfg)
            closeDustTest(cfg)
            closeGuardTest(cfg)
            webLinkTest(cfg)
            commandLoginTest(cfg, dir)
            toolPanelsTest(cfg)
            searchPanelTest(cfg)
            dockTest(cfg)
            shellTest("/bin/zsh", cfg, dir)
            let fish: String! = ProcessInfo.processInfo.environment["XST_TEST_FISH"] ?? "/opt/homebrew/bin/fish"
            if FileManager.default.isExecutableFile(atPath: fish) {
                shellTest(fish, cfg, dir)
            } else {
                NSLog("SKIP fish 未安装")
            }
            glassDialogTest(cfg)
            restartPromptTest()
            commandAlertTest(cfg, dir)
            try! FileManager.default.removeItem(at: dir)
            NSLog("PASS 配置、设置面板、版本比较及 AppKit/PTY 集成")
        }
    }
}
final class ReleaseFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let tag = releaseTag else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        var manifest: Profile = ["version": tag, "notes": "release notes"]
        if releaseHasAssets {
            manifest["macos_arm64"] = ["file": "xst-0.2.0-macos-arm64.dmg", "sha256": armUpdateHash]
            manifest["macos_x86_64"] = ["file": "xst-0.2.0-macos-amd64.dmg", "sha256": intelUpdateHash]
        }
        let fallback = request.httpMethod == "HEAD"
        let expected = fallback ? "/example/xst/releases/latest" : "/example/xst/releases/latest/download/latest.json"
        precondition(request.url?.host == "github.com" && request.url?.path == expected, "更新请求地址")
        let url = fallback ? URL(string: "https://github.com/example/xst/releases/tag/v0.1.0") : request.url
        guard let url,
            let response = HTTPURLResponse(
                url: url, statusCode: tag == "404" || (!fallback && tag == "legacy") ? 404 : 200,
                httpVersion: "HTTP/1.1", headerFields: nil),
            let data = try? JSONSerialization.data(withJSONObject: manifest)
        else { fatalError("更新测试数据") }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
class UpdateProbe: Updates {
    var result: String!
    var releasePage: URL!
    override func message(_ message: String, detail: String?, url: URL?) {
        self.result = message
        self.releasePage = url
    }
}
class ResizeProbe: Session {
    var changes: UInt = 0
    override func resizeCols(_ cols: Int, rows: Int) {
        self.changes += 1
    }
}
class TabHoverTestWindow: NSWindow {
    var testMouse: NSPoint = .zero
    var useTestMouse: Bool = false
    override var mouseLocationOutsideOfEventStream: NSPoint {
        return self.useTestMouse ? self.testMouse : super.mouseLocationOutsideOfEventStream
    }
}
class ContextMenuWorkspace: Workspace {
    override func start(_ pane: Terminal!, shell: String!) -> String? {
        let profile = pane.session.remoteHost
        pane.session.remoteHost = nil
        let error = super.start(pane, shell: shell)
        pane.session.remoteHost = profile
        return error
    }
}
class FixtureApplication: NSApplication {
    var requestedExit: Bool = false
    var attentionRequests: UInt = 0
    override func requestUserAttention(_ type: NSApplication.RequestUserAttentionType) -> Int {
        if type == .informationalRequest {
            self.attentionRequests += 1
        }
        return super.requestUserAttention(type)
    }
    override func terminate(_ sender: Any?) {
        self.requestedExit = true
    }
}
final class DownloadFixture: DownloadProgress {
    var countOfBytesReceived: Int64 = 0
    var countOfBytesExpectedToReceive: Int64 = -1
    func cancel() {}
}
class FontListFixture: Settings {
    override func installedMonospaceFamilies() -> Set<String> {
        hasMeslo ? ["Menlo", "MesloLGS Nerd Font Mono"] : ["Menlo"]
    }
}
