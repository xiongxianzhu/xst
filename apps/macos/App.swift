import AppKit

@MainActor
final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    let config: Config
    private let wallpaper = Wallpaper()
    private var appliedIcon: String?
    private let helper: URL
    private(set) var settings: SettingsProcess?
    private(set) var extra: NSStatusItem?
    let updates = Updates()
    private(set) var windows: [TerminalWindow] = []
    weak var windowMenu: NSMenu?
    weak var installedMenu: NSMenu?
    weak var menuWorkspace: Workspace?
    var menuLanguage: String?
    var menuShortcuts: NSDictionary?

    init(config: Config, helper: URL) {
        self.config = config
        self.helper = helper
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        config.changed = { [weak self] in self?.apply() }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displaySettings),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        apply()
        newWindow(nil)
        updates.availabilityChanged = { [weak self] in self?.refreshReleaseButtons() }
        updates.startMonitoring()
        if config.errorMessage != nil { settings(nil) }
    }

    @objc private func displaySettings(_ note: Notification) { apply() }

    private func apply() {
        let values = config.values
        if let style = values["appIcon"] as? String, style != appliedIcon, let icon = xAppIcon(style, 128) {
            NSApp.applicationIconImage = icon
            appliedIcon = style
        }
        let mode = values["appearance"] as? String
        NSApp.appearance = mode == "system" ? nil : NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        wallpaper.loadPath(values["backgroundImagePath"] as? String, pixelLimit: 2048) { [weak self] in
            guard let self else { return }
            for window in windows { window.tint?.updateBackground() }
        }
        xSetLanguage(values["language"] as? String)
        for window in windows {
            window.tint?.updateBackground()
            window.workspace?.applyConfig()
        }
        refreshReleaseButtons()
        if !windows.isEmpty { menus() }
        updateStatusItem()
    }

    @objc func newWindow(_ sender: Any?) {
        createWindow()
    }

    private func createWindow(moving: (tab: SessionTab, source: Workspace, point: NSPoint)? = nil) {
        let window = TerminalWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 510),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.dialogConfig = config
        window.title = "xst"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 270, height: 150)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.tabbingMode = .disallowed
        let tint = WindowTint(window: window, config: config, wallpaper: wallpaper)
        window.tint = tint

        var shell = config.values["shell"] as? String ?? ""
        if !shell.isEmpty && !xShells().contains(shell) {
            let alert = GlassDialog(
                XText("已选 shell 不可用", "Selected shell unavailable"),
                detail: XText("本次会话使用账户默认 shell。", "This session will use your default login shell."))
            alert.present(on: window)
            shell = ""
        }
        guard let workspace = Workspace(config: config, shell: shell.isEmpty ? xDefaultShell() : shell) else {
            window.close()
            return
        }
        workspace.translatesAutoresizingMaskIntoConstraints = false
        tint.addSubview(workspace)
        let guide = window.contentLayoutGuide as? NSLayoutGuide
        NSLayoutConstraint.activate([
            workspace.topAnchor.constraint(equalTo: guide?.topAnchor ?? tint.topAnchor),
            workspace.bottomAnchor.constraint(equalTo: tint.bottomAnchor),
            workspace.leadingAnchor.constraint(equalTo: tint.leadingAnchor),
            workspace.trailingAnchor.constraint(equalTo: tint.trailingAnchor),
        ])
        workspace.empty = { [weak window] in window?.performClose(nil) }
        window.workspace = workspace
        window.center()
        if let moving {
            let point = moving.point
            window.setFrameTopLeftPoint(NSPoint(x: point.x - window.frame.width / 2, y: point.y + 48))
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
                window.setFrame(window.constrainFrameRect(window.frame, to: screen), display: false)
            }
        } else if let last = windows.last?.frame {
            window.cascadeTopLeft(from: NSPoint(x: last.minX + 20, y: last.maxY - 20))
        }
        windows.append(window)
        // Give the PTY its actual grid before activating the new window.
        tint.layoutSubtreeIfNeeded()
        if let moving {
            guard moving.source.takeTab(moving.tab) else { return window.close() }
            workspace.adoptTab(moving.tab)
        } else {
            workspace.newTab(nil)
            if windows.count == 2 { windows.first?.workspace?.refreshTabs() }
        }
        tint.updateBackground()
        refreshReleaseButtons()
        menus()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func tabTarget(at point: NSPoint, from origin: NSWindow) -> Workspace? {
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        return windows.first {
            $0 !== origin && $0.windowNumber == number && $0.isVisible && !$0.isMiniaturized && $0.attachedSheet == nil
        }?.workspace
    }

    // Completes a drag after the pointer leaves the source window.
    func finishTabDrag(_ tab: SessionTab, from source: Workspace, screenPoint: NSPoint) {
        guard let origin = source.window, origin.attachedSheet == nil,
            windows.contains(where: { $0 === origin }), source._tabs.contains(tab) else { return }
        guard let workspace = tabTarget(at: screenPoint, from: origin), let target = workspace.window else {
            guard source._tabs.count > 1 else { return }
            createWindow(moving: (tab, source, screenPoint))
            return
        }
        let index = workspace.tabInsertionIndex(screenPoint: screenPoint)
        guard source.takeTab(tab) else { return }
        workspace.adoptTab(tab, at: index)
        target.makeKeyAndOrderFront(nil)
        source.closeWhenEmpty()
    }

    @objc func dockTab(_ sender: Any?) {
        guard let window = windows.last else { return newWindow(sender) }
        window.selectFromWindowMenu(sender)
        NSApp.activate(ignoringOtherApps: true)
        window.workspace?.newTab(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows visible: Bool) -> Bool {
        if windows.isEmpty { newWindow(nil) } else if !visible { windows.last?.selectFromWindowMenu(nil) }
        return true
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? TerminalWindow, let index = windows.firstIndex(of: window) else {
            return
        }
        windows.remove(at: index)
        windows.append(window)
        menus()
    }

    @discardableResult
    private func activateTerminalWindow() -> TerminalWindow? {
        let window = windows.last
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window?.isMiniaturized == true { window?.selectFromWindowMenu(nil) }
        if !NSApp.isActive { NSApp.activate() }
        return window
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let window = sender as? TerminalWindow, let workspace = window.workspace else { return true }
        let programs = workspace.runningPrograms()
        guard !programs.isEmpty else { return true }
        Workspace.confirmClose(programs, on: window) { [weak window] confirmed in
            if confirmed { window?.close() }
        }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !updates.restarting else { return .terminateNow }
        let programs = windows.flatMap { $0.workspace?.runningPrograms() ?? [] }
        guard !programs.isEmpty, let host = activateTerminalWindow() else { return .terminateNow }
        guard host.attachedSheet == nil else { return .terminateCancel }
        Workspace.confirmClose(programs, on: host, quitting: true) { sender.reply(toApplicationShouldTerminate: $0) }
        return .terminateLater
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? TerminalWindow else { return }
        window.workspace?.stop()
        windows.removeAll { $0 === window }
        if windows.count == 1 { windows.first?.workspace?.refreshTabs() }
        if windows.isEmpty { NSApp.terminate(self) } else { menus() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        updates.stopMonitoring()
        settings?.stop()
        for window in windows { window.workspace?.stop() }
    }

    @objc func settings(_ sender: Any?) { openSettings(.current) }
    @objc func remoteHosts(_ sender: Any?) { openSettings(.remoteHosts) }
    @objc func shortcuts(_ sender: Any?) { openSettings(.shortcuts) }
    @objc func openFile(_ sender: Any?) { config.openFile() }
    @objc func updates(_ sender: Any?) {
        updates.check(in: activateTerminalWindow())
    }

    private func openSettings(_ page: SettingsPage) {
        if let settings { return settings.showPage(page) }
        let process = SettingsProcess(config: config, executable: helper)
        process.connectRemoteHost = { [weak self] id in
            guard let self else { return }
            // The helper may have saved a new host ahead of the file watcher.
            config.reload()
            let hosts = config.values["remoteHosts"] as? [[String: Any]]
            if activateTerminalWindow() == nil { newWindow(nil) }
            guard let window = windows.last else { return }
            window.makeKeyAndOrderFront(nil)
            if let host = hosts?.first(where: { $0["id"] as? String == id }) {
                window.workspace?.openRemoteHost(host)
            } else {
                let alert = GlassDialog(XText("此远程主机配置已不可用。", "This remote host configuration is no longer available."))
                alert.present(on: window)
            }
        }
        process.checkUpdates = { [weak self] reply in self?.updates.checkWithReply(reply) }
        process.viewUpdate = { [weak self] tag, reply in
            guard let self, let window = windows.last, window.isVisible || window.isMiniaturized || NSApp.isHidden
            else {
                return reply(XText("请先打开终端窗口，再查看更新。", "Open a terminal window to view the update."), tag)
            }
            guard NSApp.modalWindow == nil, window.attachedSheet == nil else {
                return reply(XText("请先关闭终端窗口中的对话框，再查看更新。", "Close the terminal dialog before viewing the update."), tag)
            }
            guard updates.showReleaseForTag(tag) else {
                return reply(XText("更新状态已改变，请重新检查。", "The update status changed. Check again."), nil)
            }
            activateTerminalWindow()
            window.makeKeyAndOrderFront(nil)
        }
        process.action = { [weak self] action in
            let target: AnyObject? = action == #selector(NSApplication.terminate(_:)) ? NSApp : self
            NSApp.sendAction(action, to: target, from: nil)
        }
        process.launchFailed = { [weak self] error in
            if let window = self?.activateTerminalWindow() { GlassDialog.show(error, on: window) }
        }
        settings = process
        process.showPage(page)
    }

    @objc func about(_ sender: Any?) {
        guard let window = activateTerminalWindow() else { return }
        if window.attachedSheet != nil { return }
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let version = xAppVersion()
        let detail = String(
            format: XText("版本 %@", "Version %@"), build.isEmpty ? version : version + " (" + build + ")")
        let alert = GlassDialog(XText("关于 xst", "About xst"), detail: detail, branded: true)
        alert.addButton(withTitle: XText("好", "OK"))
        alert.addButton(withTitle: "GitHub")
        alert.present(on: window) { if $0 == .alertSecondButtonReturn { xOpenProjectRepository() } }
    }

    private func updateStatusItem() {
        guard config.values["menuBarExtra"] as? Bool == true else {
            if let extra { NSStatusBar.system.removeStatusItem(extra) }
            extra = nil
            return
        }
        if extra == nil { extra = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) }
        extra?.button?.toolTip = "xst"
        extra?.button?.setAccessibilityLabel("xst")
        extra?.button?.image = xMenuIcon(config.values["appIcon"] as? String)
        let menu = dockMenu()
        menu.addItem(.separator())
        menu.command(XText("设置", "Settings"), #selector(settings(_:)), target: self)
        menu.command(XText("关于 xst", "About xst"), #selector(about), target: self)
        menu.command(XText("退出 xst", "Quit xst"), #selector(NSApplication.terminate(_:)), target: NSApp)
        extra?.menu = menu
    }
}
