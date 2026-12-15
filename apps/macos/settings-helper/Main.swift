import AppKit

@main
@MainActor
final class SettingsPanelApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let config: Config
    private var page: SettingsPage
    private var panel: Settings?
    private var reader: DispatchSourceRead?
    private var incoming = Data()
    private var message: String?
    private var checking = false
    private var canView = false

    static func main() {
        let args = CommandLine.arguments
        if args.count == 2, getenv("XST_SFTP_ASKPASS_HOST") != nil { exit(connectionAskPass(args[1])) }
        if args.count == 2, getenv("XST_SSH_ACCOUNT") != nil { exit(sshAskPass(args[1])) }
        guard args.count == 4, args[1] == "--settings-panel" else { exit(2) }
        autoreleasepool {
            let delegate = autoreleasepool {
                let app = NSApplication.shared
                app.setActivationPolicy(.accessory)
                _ = fcntl(STDOUT_FILENO, F_SETNOSIGPIPE, 1)
                let index = min(UInt(args[3]) ?? 0, UInt(SettingsPage.count.rawValue - 1))
                let delegate = SettingsPanelApp(
                    directory: args[2], page: SettingsPage(rawValue: Int(index)) ?? .appearance)
                app.delegate = delegate
                return delegate
            }
            withExtendedLifetime(delegate) { NSApp.run() }
        }
    }

    private init(directory: String, page: SettingsPage) {
        config = Config(directory: URL(fileURLWithPath: directory, isDirectory: true))
        self.page = page
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        config.changed = { [weak self] in self?.apply() }
        apply()
        reader = SettingsPipe.listen(.standardInput) { [weak self] data in
            if data.isEmpty { NSApp.terminate(nil) } else { self?.receive(data) }
        }
    }

    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        if let panel { _ = SettingsPipe.send(Data([UInt8(panel.selectedPage)]), to: STDOUT_FILENO) }
        reader?.cancel()
    }

    private func installMenus() {
        let bar = NSMenu()
        xStyleMenu(bar)
        let app = bar.group("xst")
        let file = bar.group(XText("文件", "File"))
        let edit = bar.group(XText("编辑", "Edit"))
        let view = bar.group(XText("视图", "View"))
        let window = bar.group(XText("窗口", "Window"))
        let help = bar.group(XText("帮助", "Help"))
        app.command(XText("关于 xst", "About xst"), #selector(about), target: self)
        app.command(XText("检查更新", "Check for Updates"), #selector(updates), target: self)
        app.command(XText("退出 xst", "Quit xst"), #selector(terminate), "q", target: self)
        file.command(XText("新建窗口", "New Window"), #selector(newWindow), "n", target: self)
        file.command(XText("新建标签页", "New Tab"), #selector(dockTab), "t", target: self)
        edit.command(XText("拷贝", "Copy"), #selector(NSText.copy(_:)), "c")
        edit.command(XText("粘贴", "Paste"), #selector(NSText.paste(_:)), "v")
        edit.command(XText("全选", "Select All"), #selector(NSText.selectAll(_:)), "a")
        edit.command(XText("打开配置文件…", "Open Config File…"), #selector(Config.openFile), target: config)
        let pages: [String] = [
            XText("外观", "Appearance"), XText("配色", "Colors"), XText("终端", "Terminal"),
            XText("快捷键", "Shortcuts"), XText("远程主机", "Remote Hosts"), XText("关于", "About"),
        ]
        for (index, title) in pages.enumerated() {
            let item = view.command(title, #selector(selectPage), target: self)
            item.tag = index
        }
        window.command(XText("最小化", "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m")
        window.command(XText("缩放", "Zoom"), #selector(NSWindow.performZoom(_:)))
        window.command(XText("关闭设置", "Close Settings"), #selector(NSWindow.performClose(_:)), "w")
        let guide = help.command(XText("快捷键说明…", "Keyboard Shortcuts…"), #selector(selectPage), target: self)
        guide.tag = SettingsPage.shortcuts.rawValue
        NSApp.mainMenu = bar
    }

    @objc private func selectPage(_ item: NSMenuItem) { panel?.selectedPage = item.tag }
    @objc private func newWindow(_ sender: Any?) { send("N") }
    @objc private func dockTab(_ sender: Any?) { send("T") }
    @objc private func terminate(_ sender: Any?) { send("Q") }
    @objc private func about(_ sender: Any?) { send("A", activateParent: true) }
    @objc private func viewUpdate(_ sender: Any?) {
        if canView { send("V", activateParent: true) }
    }

    @discardableResult
    private func send(_ command: String, activateParent: Bool = false) -> Bool {
        if activateParent, let parent = NSRunningApplication(processIdentifier: getppid()) {
            NSApp.yieldActivation(to: parent)
        }
        return SettingsPipe.send(Data(command.utf8), to: STDOUT_FILENO)
    }

    @objc private func updates(_ sender: Any?) {
        if panel?.selectedPage != SettingsPage.about.rawValue {
            panel?.selectedPage = SettingsPage.about.rawValue
        }
        guard !checking else { return }
        canView = false
        checking = send("U")
        message =
            checking
            ? XText("正在检查更新…", "Checking for updates…")
            : XText("无法联系主程序。请重新打开设置。", "Could not contact xst. Reopen Settings.")
        showStatus()
    }

    private func showStatus() {
        if let message { panel?.showUpdateStatus(message, checking: checking, canView: canView) }
    }

    private func apply() {
        let values = config.values
        let mode = values["appearance"] as? String
        NSApp.appearance = mode == "system" ? nil : NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        if xSetLanguage(values["language"] as? String), let panel {
            page = SettingsPage(rawValue: Int(panel.selectedPage)) ?? .appearance
            panel.window?.delegate = nil
            panel.close()
            self.panel = nil
        }
        if let panel {
            panel.refresh()
        } else {
            installMenus()
            panel = Settings(config: config, page: page)
            panel?.connectRemoteHost = { [weak self] identifier in
                guard let identifier, UUID(uuidString: identifier) != nil else { return }
                if self?.send("H" + identifier, activateParent: true) == false { NSSound.beep() }
            }
            panel?.window?.delegate = self
            showStatus()
            reveal()
        }
        xApplyShortcuts(NSApp.mainMenu, values["shortcuts"] as? [AnyHashable: Any])
    }

    private func reveal() {
        if panel?.window?.isMiniaturized == true { panel?.window?.deminiaturize(nil) }
        panel?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func receive(_ data: Data) {
        incoming.append(data)
        var shouldReveal = false
        while let byte = incoming.first {
            if byte == UInt8(ascii: "R") {
                // A newline terminates the JSON frame, even when split over several reads.
                guard let end = incoming.firstIndex(of: 10) else { break }
                let json = incoming[incoming.startIndex..<end].dropFirst()
                incoming.removeSubrange(...end)
                guard let result = try? JSONDecoder().decode([String].self, from: json), result.count == 2 else {
                    continue
                }
                message = result[0]
                canView = !result[1].isEmpty
                checking = false
                showStatus()
            } else {
                incoming.removeFirst()
                let index = Int(byte) - Int(UInt8(ascii: "0"))
                if (0..<SettingsPage.count.rawValue).contains(index) {
                    panel?.selectedPage = index
                    shouldReveal = true
                } else if byte == UInt8(ascii: "S") {
                    shouldReveal = true
                }
            }
        }
        if shouldReveal { reveal() }
    }
}
