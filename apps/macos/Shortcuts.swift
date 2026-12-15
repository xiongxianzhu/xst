import AppKit

struct Shortcut {
    let title: String
    let action: String
    let key: String
    let modifiers: NSEvent.ModifierFlags
    init(_ title: String, _ action: String, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) {
        self.title = title
        self.action = action
        self.key = key
        self.modifiers = modifiers
    }
}

@MainActor func xSessionCommands() -> [Shortcut] {
    [
        Shortcut(XText("新建标签页", "New Tab"), "newTab:", "t"),
        Shortcut(XText("搜索历史输出…", "Find in Output…"), "findOutput:", "f"),
        Shortcut(XText("下一个匹配项", "Find Next"), "findNext:", "g"),
        Shortcut(XText("上一个匹配项", "Find Previous"), "findPrevious:", "G", [.command, .shift]),
        Shortcut(XText("重命名标签页…", "Rename Tab…"), "renameTab:", "R", [.command, .shift]),
        Shortcut(XText("上一个标签页", "Previous Tab"), "previousTab:", "[", [.command, .option]),
        Shortcut(XText("下一个标签页", "Next Tab"), "nextTab:", "]", [.command, .option]),
        Shortcut(XText("动态口令", "OTP"), "toggleOTP:", "K", [.command, .shift]),
        Shortcut(XText("资源监控", "Resource Monitor"), "toggleMonitor:", "M", [.command, .shift]),
        Shortcut(XText("放大字号", "Increase Font Size"), "increaseFont:", "+"),
        Shortcut(XText("缩小字号", "Decrease Font Size"), "decreaseFont:", "-"),
        Shortcut(XText("左右分屏", "Split Left and Right"), "splitRight:", "d"),
        Shortcut(XText("上下分屏", "Split Top and Bottom"), "splitDown:", "D", [.command, .shift]),
        Shortcut(XText("上一个分屏", "Previous Pane"), "previousPane:", "["),
        Shortcut(XText("下一个分屏", "Next Pane"), "nextPane:", "]"),
        Shortcut(XText("关闭当前分屏", "Close Current Pane"), "closePane:", "w"),
        Shortcut(XText("关闭当前标签页", "Close Current Tab"), "closeTab:", "W", [.command, .shift]),
    ]
}

@MainActor func xShortcutCommands() -> [Shortcut] {
    [
        Shortcut(XText("拷贝", "Copy"), "copy:", "c"),
        Shortcut(XText("粘贴", "Paste"), "paste:", "v"),
        Shortcut(XText("全选", "Select All"), "selectAll:", "a"),
        Shortcut(XText("设置", "Settings"), "settings:", ","),
        Shortcut(XText("新建窗口", "New Window"), "newWindow:", "n"),
        Shortcut(XText("保存当前布局", "Save Current Layout"), "saveLayout:", "s", [.command, .shift]),
        Shortcut(XText("恢复已存布局", "Restore Saved Layout"), "restoreLayout:", "o", [.command, .shift]),
        Shortcut(XText("最小化", "Minimize"), "performMiniaturize:", "m"),
        Shortcut(XText("退出 xst", "Quit xst"), "terminate:", "q"),
    ] + xSessionCommands() + xTabJumpCommands()
}

@MainActor func xTabJumpCommands() -> [Shortcut] {
    (1...9).map { n in
        let label = n == 9 ? XText("最后一个标签页", "Last Tab") : String(format: XText("切换到标签页 %d", "Go to Tab %d"), n)
        return Shortcut(label, "gotoTab" + String(n), String(n))
    }
}

func xBinding(_ command: Shortcut, _ overrides: Any?) -> Profile {
    let all = overrides as? Profile ?? [:]
    let action = command.action
    if let custom = all[action] { return custom as? Profile ?? [:] }
    let key = command.key.lowercased()
    let mask = command.modifiers.rawValue
    if ["copy:", "paste:", "selectAll:", "saveLayout:", "restoreLayout:", "toggleMonitor:", "toggleOTP:"].contains(action) || action.hasPrefix("find")
        || action.hasSuffix("Font:") || action.hasPrefix("gotoTab")
    {
        for case let binding as Profile in all.values
        where binding["key"] as? String == key && binding["modifiers"] as? UInt == mask {
            return ["key": "", "modifiers": 0]
        }
    }
    return ["key": key, "modifiers": mask]
}
private func specialKey(_ value: String) -> String? {
    guard value.utf16.count == 1, let code = value.utf16.first else { return nil }
    if (0xf704...0xf717).contains(code) { return "F" + String(code - 0xf704 + 1) }
    return [0xf702: "←", 0xf703: "→", 0xf700: "↑", 0xf701: "↓", 9: "⇥", 13: "↩"][code]
}
func xKeyLabel(_ binding: Profile) -> String {
    guard let key = binding["key"] as? String, !key.isEmpty else { return "—" }
    let flags = NSEvent.ModifierFlags(rawValue: binding["modifiers"] as? UInt ?? 0)
    let symbols: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
    return symbols.compactMap { flags.contains($0.0) ? $0.1 : nil }.joined() + (specialKey(key) ?? key.uppercased())
}
@MainActor func xBindingError(_ overrides: Any?) -> String? {
    guard let overrides else { return nil }
    guard let all = overrides as? Profile else { return "shortcuts" }
    let allowed: NSEvent.ModifierFlags = [.command, .shift, .control, .option]
    let keys = "abcdefghijklmnopqrstuvwxyz0123456789+[]{}<>(),./?;:'\"-=+_!@#$%^&*|~`\\"
    var assigned = [String: String]()
    let commands = xShortcutCommands()
    for command in commands {
        let binding = xBinding(command, all)
        if all[command.action] == nil && binding["key"] as? String == "" { continue }
        guard let key = binding["key"] as? String, key.utf16.count == 1,
            keys.contains(key) || specialKey(key) != nil, let mask = binding["modifiers"] as? UInt
        else {
            return XText("请使用修饰键加字母、数字或标点。", "Use modifiers with a letter, digit or punctuation key.")
        }
        let flags = NSEvent.ModifierFlags(rawValue: mask)
        guard flags.isSubset(of: allowed), !flags.subtracting(.shift).isEmpty else {
            return XText("组合键需包含 ⌘、⌥ 或 ⌃。", "Include Command, Option or Control.")
        }
        let label = xKeyLabel(binding)
        if let previous = assigned[label] {
            return String(
                format: XText("%@ 已同时分配给「%@」和「%@」。", "%@ is assigned to both %@ and %@."), label, previous,
                command.title)
        }
        assigned[label] = command.title
    }
    return Set(all.keys).isSubset(of: Set(commands.map(\.action))) ? nil : "shortcuts"
}
@MainActor func xApplyShortcuts(_ menu: NSMenu?, _ overrides: Any?) {
    let bindings = Dictionary(uniqueKeysWithValues: xShortcutCommands().map { ($0.action, xBinding($0, overrides)) })
    func apply(_ menu: NSMenu) {
        for item in menu.items {
            if let submenu = item.submenu {
                apply(submenu)
                continue
            }
            guard let selector = item.action else { continue }
            var action = NSStringFromSelector(selector)
            if action == "jumpToTab:" { action = "gotoTab" + String(item.tag) }
            if action == "dockTab:" { action = "newTab:" }
            guard let binding = bindings[action], let key = binding["key"] as? String else { continue }
            let flags = NSEvent.ModifierFlags(rawValue: binding["modifiers"] as? UInt ?? 0)
            item.keyEquivalent = flags.contains(.shift) ? key.uppercased() : key
            item.keyEquivalentModifierMask = flags
        }
    }
    if let menu { apply(menu) }
}
