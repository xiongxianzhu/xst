import AppKit

typealias Profile = [String: Any]
func xColor(_ hex: String?) -> NSColor {
    let rgb = UInt32((hex ?? "").dropFirst(), radix: 16) ?? 0
    return NSColor(
        srgbRed: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
        blue: CGFloat(rgb & 255) / 255, alpha: 1)
}
func xHex(_ color: NSColor) -> String {
    guard let c = color.usingColorSpace(.sRGB) else { return "#000000" }
    return String(
        format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()),
        Int((c.blueComponent * 255).rounded()))
}

private func defaults() -> Profile {
    let dark =
        "#20252B #F48686 #95CCA0 #E5C489 #8DAFE8 #C6A2D8 #83C8C0 #D9DCE0 #838C96 #FFA2A2 #B2E8BA #FFE0A4 #AEC9FF #E2BEF4 #A4E4DD #FFFFFF"
        .components(separatedBy: " ")
    let light =
        "#262A31 #AA3239 #286A40 #835E12 #315E99 #815394 #226A70 #C4C8CA #616A74 #B93F47 #39774B #906917 #496CA4 #9066A1 #35797F #E3E5E7"
        .components(separatedBy: " ")
    return [
        "language": "zh-Hans",
        "menuBarExtra": false,
        "confirmRunningPrograms": true,
        "closeParticles": true,
        "commandCompletionAlert": "visual",
        "shortcuts": [String: Any](),
        "shell": "",
        "font": ["family": "System Mono", "size": 14],
        "opacity": 0.5,
        "backgroundImagePath": "",
        "backgroundImageOpacity": 0.22,
        "appearance": "system",
        "appIcon": "cursor-cat",
        "remoteHosts": [[String: Any]](),
        "cursor": ["shape": "bar", "blink": true, "color": "accent"],
        "dark": [
            "preset": "Codex",
            "background": "#181818",
            "foreground": "#FFFFFF",
            "accent": "#339CFF",
            "ansi": dark,
        ],
        "light": [
            "preset": "Codex",
            "background": "#FFFFFF",
            "foreground": "#1A1C1F",
            "accent": "#339CFF",
            "ansi": light,
        ],
    ]
}

@MainActor private let themes: [String: [String: Profile]] = {
    guard let url = Bundle.main.url(forResource: "colors", withExtension: "json"),
        let data = try? Data(contentsOf: url),
        let roles = try? JSONDecoder().decode([String: [String: [String]]].self, from: data)
    else {
        NSLog("xst: missing or invalid colors.json")
        return [:]
    }
    let base = defaults()
    var result: [String: [String: Profile]] = [:]
    for (name, variants) in roles {
        for (mode, row) in variants {
            guard row.count == 8, var ansi = (base[mode] as? Profile)?["ansi"] as? [String] else { continue }
            for i in 3..<8 where !row[i].isEmpty { ansi[i - 2] = row[i] }
            result[mode, default: [:]][name] = [
                "background": row[0], "foreground": row[1], "accent": row[2], "ansi": ansi,
            ]
        }
    }
    return result
}()
@MainActor func xThemePresets(_ mode: String) -> [String: Profile] { themes[mode] ?? [:] }

private func hex(_ value: Any?) -> Bool {
    guard let s = value as? String, s.utf8.count == 7, s.first == "#" else { return false }
    return s.dropFirst().allSatisfy { $0.isASCII && $0.isHexDigit }
}
private func number(_ value: Any?, _ range: ClosedRange<Double>) -> Bool {
    guard let n = value as? NSNumber else { return false }
    return CFGetTypeID(n) != CFBooleanGetTypeID() && range.contains(n.doubleValue)
}
private func boolean(_ value: Any?) -> Bool {
    guard let n = value as? NSNumber else { return false }
    return CFGetTypeID(n) == CFBooleanGetTypeID()
}
private let letters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"
let hostCharacters = CharacterSet(charactersIn: letters + ":[]%")
func sshDestination(_ profile: Profile) -> String {
    let user = profile["user"] as? String ?? ""
    return (user.isEmpty ? "" : user + "@") + (profile["host"] as? String ?? "")
}
func sshPasswordAccount(_ profile: Profile) -> String? {
    guard let ref = profile["passwordRef"] as? String, !ref.isEmpty, ref != "prompt", let id = profile["id"] as? String
    else { return nil }
    return [id, ref, String(profile["port"] as? Int ?? 0), sshDestination(profile)].joined(separator: "/")
}
let sshProxySchemes = ["http", "https", "socks5"]

func validSSHProxy(_ proxy: String) -> Bool {
    let parts = proxy.components(separatedBy: "://")
    guard parts.count == 2, sshProxySchemes.contains(parts[0]), let colon = parts[1].lastIndex(of: ":") else {
        return false
    }
    let host = String(parts[1][..<colon])
    let port = parts[1][parts[1].index(after: colon)...]
    guard port.utf8.allSatisfy({ (48...57).contains($0) }), let number = UInt16(port), number > 0 else { return false }
    if host.hasPrefix("["), host.hasSuffix("]") {
        var address = in6_addr()
        return !host.utf8.contains(0) && inet_pton(AF_INET6, String(host.dropFirst().dropLast()), &address) == 1
    }
    return !host.isEmpty && !host.hasPrefix("-") && host.utf8.count <= 253
        && host.rangeOfCharacter(from: CharacterSet(charactersIn: letters).inverted) == nil
}

func groupedHosts(_ profiles: [Profile]) -> [(String, [Profile])] {
    var order = [String]()
    var groups = [String: [Profile]]()
    for profile in profiles {
        let group = profile["group"] as? String ?? ""
        if groups[group] == nil { order.append(group) }
        groups[group, default: []].append(profile)
    }
    return order.map { ($0, groups[$0] ?? []) }
}

@MainActor func xRemoteHostError(_ p: Profile) -> String? {
    guard let id = p["id"] as? String, UUID(uuidString: id) != nil else { return "remoteHosts.id" }
    guard let name = p["name"] as? String, !name.isEmpty, name.rangeOfCharacter(from: .controlCharacters) == nil else {
        return XText("请输入主机名称。", "Enter a host name for this entry.")
    }
    guard let group = (p["group"] ?? "") as? String, group.rangeOfCharacter(from: .controlCharacters) == nil else {
        return XText("请输入单行分组名称。", "Enter a single-line group name.")
    }
    if let proxy = p["proxy"], (proxy as? String).map(validSSHProxy) != true {
        return XText("代理地址请填写主机和端口，例如 127.0.0.1:1080。", "Enter a proxy host and port, e.g. 127.0.0.1:1080.")
    }
    if p["proxyUser"] != nil || p["proxyPasswordRef"] != nil || p["proxyPassword"] != nil {
        guard let proxy = p["proxy"] as? String, let user = p["proxyUser"] as? String, !user.isEmpty,
            user.utf8.count <= 255, user.rangeOfCharacter(from: .controlCharacters) == nil,
            proxy.hasPrefix("socks5://") || !user.contains(":"), p["proxyPassword"] == nil,
            let ref = p["proxyPasswordRef"] as? String, UUID(uuidString: ref) != nil
        else { return XText("请检查代理账号和密码，HTTP 账号不能包含冒号。", "Check proxy credentials. HTTP usernames cannot contain a colon.") }
    }
    guard let host = p["host"] as? String, !host.isEmpty, !host.hasPrefix("-"),
        host.rangeOfCharacter(from: hostCharacters.inverted) == nil
    else {
        return XText("请输入有效的主机地址或 SSH 别名。", "Enter a valid host address or SSH alias.")
    }
    guard let user = (p["user"] ?? "") as? String, !user.hasPrefix("-"),
        user.rangeOfCharacter(from: CharacterSet(charactersIn: letters + "+").inverted) == nil
    else {
        return XText("请输入有效的 SSH 用户名。", "Enter a valid SSH username.")
    }
    if let port = p["port"], !number(port, 0...65535) || !(port is Int) {
        return XText("端口可留空，或填写 1–65535 的整数。", "Leave the port blank, or enter an integer from 1 to 65535.")
    }
    guard let key = (p["identityFile"] ?? "") as? String,
        key.isEmpty
            || ((key as NSString).expandingTildeInPath.hasPrefix("/")
                && key.rangeOfCharacter(from: .controlCharacters) == nil)
    else {
        return XText("私钥文件需要使用绝对路径或 ~/ 路径。", "Use an absolute or ~/ path for the identity file.")
    }
    let ref = p["passwordRef"] as? String
    if p["password"] != nil
        || (p["passwordRef"] != nil && (!key.isEmpty || (ref != "prompt" && UUID(uuidString: ref ?? "") == nil)))
    {
        return XText(
            "请在设置中选择密码或私钥，配置文件不能包含明文密码。", "Choose a password or key in Settings. Plaintext passwords are not allowed.")
    }
    return nil
}

@MainActor private func validate(_ v: Profile) -> String? {
    for key in ["dark", "light", "font", "cursor"] where !(v[key] is Profile) { return key }
    if let value = v["closeParticles"], !boolean(value) { return "closeParticles" }
    if let value = v["confirmRunningPrograms"], !boolean(value) { return "confirmRunningPrograms" }
    if let value = v["menuBarExtra"], !boolean(value) { return "menuBarExtra" }
    for (key, choices) in [
        ("commandCompletionAlert", ["off", "visual", "sound"]), ("language", ["zh-Hans", "en"]),
        ("appIcon", ["cursor-cat", "classic"]),
    ] {
        if !choices.contains(v[key] as? String ?? "") { return key + " (" + choices.joined(separator: " / ") + ")" }
    }
    if let error = xBindingError(v["shortcuts"]) { return error }
    guard v["shell"] is String else { return "shell" }
    guard let path = (v["backgroundImagePath"] ?? "") as? String,
        path.isEmpty || (path as NSString).expandingTildeInPath.hasPrefix("/")
    else { return "backgroundImagePath" }
    if let opacity = v["backgroundImageOpacity"], !number(opacity, 0...1) { return "backgroundImageOpacity (0–1)" }
    guard number(v["opacity"], 0...1) else { return "opacity（0.00–1.00）" }
    guard let font = v["font"] as? Profile, let family = font["family"] as? String, !family.isEmpty else {
        return "font.family"
    }
    guard number(font["size"], 9...36) else { return "font.size（9–36）" }
    guard ["system", "dark", "light"].contains(v["appearance"] as? String ?? "") else { return "appearance" }
    guard let hosts = (v["remoteHosts"] ?? []) as? [Profile] else { return "remoteHosts" }
    var ids = Set<String>()
    for host in hosts {
        if let issue = xRemoteHostError(host) { return issue }
        guard let id = host["id"] as? String, ids.insert(id).inserted else { return "remoteHosts.id" }
    }
    guard let c = v["cursor"] as? Profile, ["block", "bar", "underline"].contains(c["shape"] as? String ?? "") else {
        return "cursor.shape"
    }
    guard boolean(c["blink"]) else { return "cursor.blink" }
    guard c["color"] as? String == "accent" || hex(c["color"]) else { return "cursor.color" }
    for mode in ["dark", "light"] {
        guard let t = v[mode] as? Profile, let name = (t["preset"] ?? "") as? String,
            name.isEmpty || xThemePresets(mode)[name] != nil
        else { return mode + ".preset" }
        for key in ["background", "foreground", "accent"] where !hex(t[key]) { return mode + "." + key }
        guard let ansi = t["ansi"] as? [String], ansi.count == 16 else {
            return mode + XText(".ansi（16 色）", ".ansi (16 colors)")
        }
        if !ansi.allSatisfy(hex) { return mode + ".ansi" }
    }
    return nil
}

@MainActor final class Config: NSObject {
    private(set) var values = defaults()
    private(set) var errorMessage: String?
    var changed: (() -> Void)?
    let fileURL: URL
    private var last: Data?
    private var directoryWatch: DispatchSourceFileSystemObject?
    private var fileWatch: DispatchSourceFileSystemObject?

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/xst")) {
        fileURL = directory.appendingPathComponent("config.json")
        super.init()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: fileURL.path) { reload() } else { write(values) }
        } catch { errorMessage = error.localizedDescription }
        directoryWatch = watch(directory)
        fileWatch = watch(fileURL)
    }

    private func watch(_ url: URL) -> DispatchSourceFileSystemObject? {
        let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            NSObject.cancelPreviousPerformRequests(
                withTarget: self, selector: #selector(self.reloadAndWatch), object: nil)
            self.perform(#selector(self.reloadAndWatch), with: nil, afterDelay: 0.12)
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    @objc private func reloadAndWatch() {
        reload()
        fileWatch?.cancel()
        fileWatch = watch(fileURL)
    }

    func reload() {
        do {
            let data = try Data(contentsOf: fileURL)
            if data == last && errorMessage == nil { return }
            guard var next = try JSONSerialization.jsonObject(with: data) as? Profile else {
                errorMessage = XText("配置根节点应为对象", "The configuration root must be an object.")
                changed?()
                return
            }
            for key in ["language", "commandCompletionAlert", "appIcon", "confirmRunningPrograms", "closeParticles"] where next[key] == nil {
                next[key] = defaults()[key]
            }
            errorMessage = validate(next)
            if errorMessage == nil {
                values = next
                last = data
            }
        } catch { errorMessage = error.localizedDescription }
        changed?()
    }
    private func write(_ next: Profile) {
        do {
            let data = try JSONSerialization.data(withJSONObject: next, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: fileURL, options: .atomic)
            values = next
            last = data
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
        changed?()
    }
    func setValueAt(_ path: [String], value: Any?) {
        reload()
        guard errorMessage == nil, let key = path.first else {
            NSSound.beep()
            return
        }
        var next = values
        if path.count == 1 {
            next[key] = value
        } else {
            guard path.count == 2, var child = next[key] as? Profile else { return }
            if path[1] != "preset", let name = child["preset"] as? String, let preset = xThemePresets(key)[name] {
                child = preset
            }
            child[path[1]] = value
            next[key] = child
        }
        if validate(next) == nil { write(next) }
    }
    var themeName: String {
        let mode = values["appearance"] as? String ?? "system"
        if mode != "system" { return mode }
        return NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? "dark" : "light"
    }
    func colors() -> Profile {
        let mode = themeName
        let custom = values[mode] as? Profile ?? [:]
        return xThemePresets(mode)[custom["preset"] as? String ?? ""] ?? custom
    }
    @objc func openDirectory() {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        } else {
            NSWorkspace.shared.open(fileURL.deletingLastPathComponent())
        }
    }
    @objc func openFile() {
        if let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
            NSWorkspace.shared.open(
                [fileURL], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        }
    }
    isolated deinit {
        directoryWatch?.cancel()
        fileWatch?.cancel()
    }
}
