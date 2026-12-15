import AppKit

@MainActor extension NSMenu {
    func group(_ title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        xStyleMenu(menu)
        addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
        return menu
    }

    @discardableResult
    func command(_ title: String, _ action: Selector, _ key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let item = addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = target
        return item
    }
}

#if TERMINAL
extension App {
    func menus() {
        let workspace = windows.last?.workspace
        let overrides = config.values["shortcuts"] as? [AnyHashable: Any] ?? [:]
        let language = config.values["language"] as? String
        if let installedMenu, NSApp.mainMenu === installedMenu, menuWorkspace === workspace,
            menuLanguage == language, menuShortcuts?.isEqual(to: overrides) == true
        {
            return
        }
        let bar = NSMenu()
        xStyleMenu(bar)
        let app = bar.group("xst")
        app.command(XText("关于 xst", "About xst"), #selector(about), target: self)
        app.command(XText("设置", "Settings"), #selector(settings(_:)), ",", target: self)
        app.command(XText("检查更新", "Check for Updates"), #selector(updates(_:)), target: self)
        app.command(XText("退出 xst", "Quit xst"), #selector(NSApplication.terminate(_:)), "q", target: NSApp)
        let file = bar.group(XText("文件", "File"))
        let edit = bar.group(XText("编辑", "Edit"))
        let view = bar.group(XText("视图", "View"))
        let window = bar.group(XText("窗口", "Window"))
        let help = bar.group(XText("帮助", "Help"))
        file.command(XText("新建窗口", "New Window"), #selector(newWindow), "n", target: self)
        file.command(XText("新建标签页", "New Tab"), #selector(dockTab), "t", target: self)
        file.command(XText("远程主机…", "Remote Hosts…"), #selector(remoteHosts), target: self)
        file.command(XText("SFTP 文件…", "SFTP Files…"), #selector(Workspace.openRemoteFiles(_:)), target: workspace)
        file.command(XText("保存当前布局", "Save Current Layout"), #selector(Workspace.saveLayout(_:)), target: workspace)
        file.command(XText("恢复已存布局", "Restore Saved Layout"), #selector(Workspace.restoreLayout(_:)), target: workspace)
        file.addItem(.separator())
        edit.command(XText("拷贝", "Copy"), #selector(NSText.copy(_:)), "c")
        edit.command(XText("粘贴", "Paste"), #selector(NSText.paste(_:)), "v")
        edit.command(XText("全选", "Select All"), #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        let destinations = [
            "findOutput:": edit, "findNext:": edit, "findPrevious:": edit, "renameTab:": edit,
            "toggleMonitor:": view, "toggleOTP:": view, "increaseFont:": view, "decreaseFont:": view, "closePane:": file, "closeTab:": file,
            "splitRight:": view, "splitDown:": view, "previousPane:": view, "nextPane:": view,
            "previousTab:": window, "nextTab:": window,
        ]
        for cmd in xSessionCommands() {
            guard let menu = destinations[cmd.action] else { continue }
            menu.command(cmd.title, NSSelectorFromString(cmd.action), cmd.key, target: workspace)
                .keyEquivalentModifierMask = cmd.modifiers
        }
        edit.command(XText("打开配置文件…", "Open Config File…"), #selector(openFile), target: self)
        file.command(XText("关闭窗口", "Close Window"), #selector(closeKeyWindow), target: self)
        let jumps = window.group(XText("跳转到标签页", "Go to Tab"))
        for cmd in xTabJumpCommands() {
            jumps.command(cmd.title, #selector(Workspace.jumpToTab(_:)), cmd.key, target: workspace).tag =
                Int(cmd.key) ?? 0
        }
        window.addItem(.separator())
        window.command(XText("最小化", "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m")
        window.command(XText("缩放", "Zoom"), #selector(NSWindow.performZoom(_:)))
        windowMenu = window
        window.delegate = self
        help.command(XText("快捷键说明…", "Keyboard Shortcuts…"), #selector(shortcuts), target: self)
        for menu in [app, file, edit, view, help] {
            for item in menu.items { item.identifier = .init("xst.command") }
            menu.delegate = self
        }
        NSApp.helpMenu = help
        xApplyShortcuts(bar, overrides)
        if let increase = view.item(withTitle: XText("放大字号", "Increase Font Size")),
            increase.keyEquivalent == "+", increase.keyEquivalentModifierMask == .command,
            let action = increase.action,
            !xShortcutCommands().contains(where: { cmd in
                let binding = xBinding(cmd, overrides)
                return binding["key"] as? String == "="
                    && binding["modifiers"] as? UInt == NSEvent.ModifierFlags.command.rawValue
            })
        {
            let alias = view.command(increase.title, action, "=", target: workspace)
            alias.identifier = .init("xst.command")
            alias.isHidden = true
            alias.allowsKeyEquivalentWhenHidden = true
        }
        NSApp.mainMenu = bar
        installedMenu = bar
        menuWorkspace = workspace
        menuLanguage = language
        menuShortcuts = overrides as NSDictionary
    }

    @objc private func closeKeyWindow(_ sender: Any?) { NSApp.keyWindow?.performClose(sender) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(closeKeyWindow) else { return true }
        return NSApp.keyWindow?.styleMask.contains(.closable) == true && NSApp.keyWindow?.attachedSheet == nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === windowMenu else {
            // AppKit may append services in the system language.
            for item in menu.items where item.identifier?.rawValue != "xst.command" { menu.removeItem(item) }
            return
        }
        let select = #selector(TerminalWindow.selectFromWindowMenu(_:))
        while let item = menu.items.last, item.action == select || item.tag == 101 { menu.removeItem(item) }
        guard !windows.isEmpty else { return }
        let separator = NSMenuItem.separator()
        separator.tag = 101
        menu.addItem(separator)
        for window in windows {
            menu.command(window.title, select, target: window).state = window.isMainWindow ? .on : .off
        }
    }

    func dockMenu() -> NSMenu {
        let menu = NSMenu()
        xStyleMenu(menu)
        menu.command(XText("新建窗口", "New Window"), #selector(newWindow), target: self)
        menu.command(XText("新建标签页", "New Tab"), #selector(dockTab), target: self)
        return menu
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { dockMenu() }
}
#endif
