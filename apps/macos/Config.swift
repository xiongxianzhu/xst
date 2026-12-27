import AppKit
import Security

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
        "terminalProxy": "",
        "font": ["family": "System Mono", "size": 14],
        "opacity": 0.5,
        "backgroundImagePath": "",
        "backgroundImageOpacity": 0.22,
        "appearance": "system",
        "appIcon": "cursor-cat",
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

// Only the endpoint, username and a random Keychain reference go into config.json.
struct TerminalProxy: Equatable {
    let endpoint: String
    let user: String
    var reference: String

    init(endpoint: String = "", user: String = "", reference: String = "") {
        self.endpoint = endpoint
        self.user = user
        self.reference = reference
    }
    init?(_ values: Profile) {
        guard let endpoint = (values["terminalProxy"] ?? "") as? String,
            let user = (values["terminalProxyUser"] ?? "") as? String,
            let reference = (values["terminalProxyRef"] ?? "") as? String,
            values["terminalProxyPassword"] == nil,
            user.isEmpty == reference.isEmpty
        else { return nil }
        if endpoint.isEmpty || endpoint == "off" {
            guard user.isEmpty else { return nil }
        } else {
            guard Self.validEndpoint(endpoint) else { return nil }
            if !user.isEmpty {
                guard UUID(uuidString: reference) != nil, user.utf8.count <= 255,
                    user.rangeOfCharacter(from: .controlCharacters) == nil,
                    endpoint.hasPrefix("socks5://") || !user.contains(":")
                else { return nil }
            }
        }
        self.init(endpoint: endpoint, user: user, reference: reference)
    }

    static func validEndpoint(_ endpoint: String) -> Bool {
        // Keep the field and the test helper's input bounded even for a zero-padded port.
        endpoint.utf8.count <= 268 && validSSHProxy(endpoint)
    }
    func validPassword(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= (endpoint.hasPrefix("socks5://") ? 255 : 1022)
            && value.rangeOfCharacter(from: .controlCharacters) == nil
    }
    #if SETTINGS && TERMINAL
        private static let service = "com.quwei.xst.terminal-proxy.tests." + UUID().uuidString
    #else
        private static let service = "com.quwei.xst.terminal-proxy"
    #endif
    private var query: Profile {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: endpoint + "#" + reference + "/" + user,
        ]
    }
    func password() -> String? {
        if user.isEmpty { return "" }
        var lookup = query
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data, let secret = String(data: data, encoding: .utf8),
            validPassword(secret) else { return nil }
        return secret
    }
    fileprivate func store(_ password: String) -> Bool {
        var item = query
        item[kSecAttrLabel as String] = "xst · " + endpoint
        item[kSecValueData as String] = Data(password.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
    @discardableResult fileprivate func remove() -> Bool {
        if reference.isEmpty { return true }
        let result = SecItemDelete(query as CFDictionary)
        return result == errSecSuccess || result == errSecItemNotFound
    }
}

@MainActor func proxyPasswordError() -> String {
    XText("无法读取网络代理密码，请检查钥匙串权限或重新保存密码。",
          "Could not read the proxy password. Check Keychain access or save the password again.")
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

@MainActor func xRemoteHostError(_ p: Profile, importing: Bool = false) -> String? {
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
    guard let key = (p["identityFile"] ?? "") as? String, key.rangeOfCharacter(from: .controlCharacters) == nil,
        key.isEmpty || (key as NSString).expandingTildeInPath.hasPrefix("/")
            || (importing && (key.hasPrefix("\\\\") || key.range(of: #"^[a-zA-Z]:[/\\]"#, options: .regularExpression) != nil))
    else {
        return XText("请选择本机私钥文件，使用绝对路径或 ~/ 路径。", "Choose a local identity file with an absolute or ~/ path.")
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

@MainActor private func hostListError(_ hosts: [Profile]) -> String? {
    var ids = Set<UUID>()
    for host in hosts {
        if let issue = xRemoteHostError(host, importing: true) { return issue }
        guard let id = UUID(uuidString: host["id"] as? String ?? ""), ids.insert(id).inserted else {
            return XText("主机标识重复。", "Duplicate host identifier.")
        }
    }
    return nil
}

func jsonData(_ object: Profile) throws -> Data {
    guard JSONSerialization.isValidJSONObject(object) else { throw CocoaError(.fileWriteUnknown) }
    return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
}

// A settings helper and a terminal may start concurrently. Publish only a
// complete file, without replacing a destination the other process created.
private func publishJSON(_ data: Data, to target: URL) throws {
    let temporary = target.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
    try data.write(to: temporary, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: temporary) }
    do {
        try FileManager.default.linkItem(at: temporary, to: target)
    } catch CocoaError.fileWriteFileExists {
        // The caller reads the winner before retiring any previous representation.
    }
}

// Decode the whole tree, including hidden SSH sessions, before starting any PTY.
@MainActor struct SavedLayout {
    static let maximumBytes = 4 * 1024 * 1024
    struct Leaf {
        let shell: String
        let directory: String
        let hostID: UUID?
        let snapshot: Profile?
    }
    indirect enum Node {
        case split(Bool, Double, Node, Node)
        case pane(String?, [Leaf])
    }
    let name: String
    let active: Int
    let root: Node
    let isLocal: Bool

    init(_ object: Any) throws {
        let invalid = CocoaError(.fileReadCorruptFile)
        func line(_ value: Any?) -> String? {
            guard let text = value as? String, !text.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 })
            else { return nil }
            return text
        }
        guard let doc = object as? Profile, number(doc["version"], 1...1),
            let name = line(doc["name"]), let platform = doc["platform"] as? String,
            platform == "macos" || platform == "windows",
            number(doc["active"], 0...255), let active = doc["active"] as? Int
        else { throw invalid }
        var nodes = 0, visible = 0
        func leaf(_ node: Profile) throws -> Leaf {
            guard let shell = line(node["shell"]), !shell.isEmpty, let directory = line(node["directory"]),
                node["vertical"] == nil, node["first"] == nil, node["second"] == nil, node["ratio"] == nil,
                node["sftp"] == nil || boolean(node["sftp"])
            else { throw invalid }
            if node["sftp"] as? Bool == true {
                throw NSError(domain: "xst", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    XText("此布局包含 macOS 暂不支持的独立 SFTP 终端。", "This layout contains a standalone SFTP terminal, unsupported on macOS.")])
            }
            var id: UUID?, snapshot: Profile?
            if let value = node["remoteHost"] {
                guard let text = value as? String, let uuid = UUID(uuidString: text), node["profile"] == nil else { throw invalid }
                id = uuid
            } else if let value = node["profile"] {
                guard var host = value as? Profile else { throw invalid }
                if host["id"] == nil { host["id"] = UUID().uuidString }
                guard xRemoteHostError(host, importing: true) == nil else { throw invalid }
                snapshot = host
            }
            return Leaf(shell: shell, directory: directory, hostID: id, snapshot: snapshot)
        }
        func parse(_ input: Any?, depth: Int) throws -> Node {
            nodes += 1
            guard nodes <= 511, depth <= 64, let node = input as? Profile else { throw invalid }
            if node["shell"] != nil {
                guard let title = line(node["title"] ?? ""), title.utf16.count <= 128,
                    let layers = (node["underneath"] ?? []) as? [Profile], layers.count <= 511 - nodes,
                    !layers.contains(where: { $0["underneath"] != nil })
                else { throw invalid }
                nodes += layers.count
                visible += 1
                var sessions = try layers.map { try leaf($0) }
                sessions.append(try leaf(node))
                return .pane(title.isEmpty ? nil : title, sessions)
            }
            guard boolean(node["vertical"]), let vertical = node["vertical"] as? Bool,
                number(node["ratio"], 0...1), let ratio = (node["ratio"] as? NSNumber)?.doubleValue,
                node["underneath"] == nil, node["remoteHost"] == nil, node["profile"] == nil,
                node["sftp"] == nil, node["directory"] == nil, node["title"] == nil
            else { throw invalid }
            let first = try parse(node["first"], depth: depth + 1)
            return .split(vertical, ratio, first, try parse(node["second"], depth: depth + 1))
        }
        root = try parse(doc["root"], depth: 0)
        guard active < visible else { throw invalid }
        self.active = active
        self.name = name
        isLocal = platform == "macos"
    }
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
    guard TerminalProxy(v) != nil else { return "terminalProxy" }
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
    private(set) var remoteHosts: [Profile] = []
    private(set) var hostsError: String?
    private(set) var errorMessage: String?
    private(set) var layoutError: String?
    var diagnostic: String? { errorMessage ?? hostsError ?? layoutError }
    var changed: (() -> Void)?
    let fileURL: URL
    let hostsURL: URL
    let layoutURL: URL
    private var last: Data?
    private var lastHosts: Data?
    private var directoryWatch: DispatchSourceFileSystemObject?
    private var fileWatch: DispatchSourceFileSystemObject?
    private var hostsWatch: DispatchSourceFileSystemObject?

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/xst")) {
        fileURL = directory.appendingPathComponent("config.json")
        hostsURL = directory.appendingPathComponent("ssh-hosts.json")
        layoutURL = directory.appendingPathComponent("layout.json")
        super.init()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: fileURL.path) { write(values) }
            reload()
        } catch { errorMessage = error.localizedDescription }
        do { try migrateLayout() } catch { layoutError = "layout.plist · " + error.localizedDescription }
        directoryWatch = watch(directory)
        fileWatch = watch(fileURL)
        hostsWatch = watch(hostsURL)
    }

    // Previous releases already represented the tree using JSON-compatible
    // values. Convert the container only, retaining the plist as a backup.
    func migrateLayout() throws {
        let old = layoutURL.deletingLastPathComponent().appendingPathComponent("layout.plist")
        layoutError = nil
        guard !FileManager.default.fileExists(atPath: layoutURL.path),
            FileManager.default.fileExists(atPath: old.path)
        else { return }
        let data = try Data(contentsOf: old, options: .mappedIfSafe)
        guard data.count <= SavedLayout.maximumBytes,
            var layout = try PropertyListSerialization.propertyList(from: data, format: nil) as? Profile
        else { throw CocoaError(.fileReadCorruptFile) }
        layout["platform"] = "macos"
        _ = try SavedLayout(layout)
        let converted = try jsonData(layout)
        guard converted.count <= SavedLayout.maximumBytes else { throw CocoaError(.fileReadTooLarge) }
        try publishJSON(converted, to: layoutURL)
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
        hostsWatch?.cancel()
        hostsWatch = watch(hostsURL)
    }

    private func loadHosts() {
        let legacy = values["remoteHosts"]
        do {
            if !FileManager.default.fileExists(atPath: hostsURL.path) {
                guard let legacy else {
                    lastHosts = nil
                    remoteHosts = []
                    hostsError = nil
                    return
                }
                guard let profiles = legacy as? [Profile], hostListError(profiles) == nil else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                try publishJSON(jsonData(["version": 1, "hosts": profiles]), to: hostsURL)
            }
            let data = try Data(contentsOf: hostsURL)
            if data != lastHosts || hostsError != nil {
                guard let doc = try JSONSerialization.jsonObject(with: data) as? Profile,
                    number(doc["version"], 1...1), let profiles = doc["hosts"] as? [Profile]
                else { throw CocoaError(.fileReadCorruptFile) }
                if let issue = hostListError(profiles) {
                    remoteHosts = []
                    hostsError = "ssh-hosts.json · " + issue
                    return
                }
                remoteHosts = profiles
                lastHosts = data
                hostsError = nil
            }
            // Only remove a legacy list after reading an identical copy back.
            // A different existing list takes priority and is never overwritten.
            if let previous = legacy as? NSArray, previous.isEqual(to: remoteHosts), errorMessage == nil,
                try Data(contentsOf: fileURL) == last
            {
                var next = values
                next.removeValue(forKey: "remoteHosts")
                do { try store(next) } catch { errorMessage = error.localizedDescription }
            }
        } catch {
            remoteHosts = []
            hostsError = "ssh-hosts.json · " + error.localizedDescription
        }
    }

    @discardableResult func saveRemoteHosts(_ profiles: [Profile], replacing original: [Profile]) -> String? {
        reload()
        if let hostsError { return hostsError }
        if let issue = hostListError(profiles) { return issue }
        guard (remoteHosts as NSArray).isEqual(to: original) else {
            return XText("主机列表已更改，请重新编辑。", "The host list changed. Reopen it to edit.")
        }
        do {
            var document: Profile = ["version": 1]
            if let lastHosts, let previous = try JSONSerialization.jsonObject(with: lastHosts) as? Profile {
                document = previous
            }
            document["hosts"] = profiles
            let data = try jsonData(document)
            try data.write(to: hostsURL, options: .atomic)
            lastHosts = data
            remoteHosts = profiles
            changed?()
            return nil
        } catch { return error.localizedDescription }
    }

    func reload() {
        let previous = last, previousHosts = lastHosts, previousError = diagnostic
        defer {
            loadHosts()
            if previous != last || previousHosts != lastHosts || previousError != diagnostic { changed?() }
        }
        do {
            let data = try Data(contentsOf: fileURL)
            if data == last && errorMessage == nil { return }
            guard var next = try JSONSerialization.jsonObject(with: data) as? Profile else {
                errorMessage = XText("配置根节点应为对象", "The configuration root must be an object.")
                return
            }
            for key in ["language", "commandCompletionAlert", "appIcon", "confirmRunningPrograms", "closeParticles", "terminalProxy"] where next[key] == nil {
                next[key] = defaults()[key]
            }
            errorMessage = validate(next)
            if errorMessage == nil {
                values = next
                last = data
            }
        } catch { errorMessage = error.localizedDescription }
    }
    private func store(_ next: Profile) throws {
        let data = try jsonData(next)
        try data.write(to: fileURL, options: .atomic)
        values = next
        last = data
        errorMessage = nil
    }
    private func write(_ next: Profile) {
        do { try store(next) } catch { errorMessage = error.localizedDescription }
        changed?()
    }
    func setValueAt(_ path: [String], value: Any?) {
        reload()
        guard errorMessage == nil, let key = path.first, key != "remoteHosts" else {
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
    var terminalProxy: TerminalProxy { TerminalProxy(values) ?? TerminalProxy() }

    // Publish the three fields atomically, retaining the old credential until the write succeeds.
    func saveTerminalProxy(_ proxy: TerminalProxy, newPassword: String) -> String? {
        reload()
        if let errorMessage { return errorMessage }
        let old = terminalProxy
        var updated = proxy
        if !newPassword.isEmpty {
            updated.reference = UUID().uuidString
        } else if !updated.user.isEmpty && (updated != old || updated.password() == nil) {
            return proxyPasswordError()
        }
        var next = values
        next["terminalProxy"] = updated.endpoint
        next["terminalProxyUser"] = updated.user.isEmpty ? nil : updated.user
        next["terminalProxyRef"] = updated.reference.isEmpty ? nil : updated.reference
        if let issue = validate(next) { return issue }
        if !newPassword.isEmpty && (!updated.validPassword(newPassword) || !updated.store(newPassword)) {
            return XText("无法将代理密码保存到钥匙串。", "Could not save the proxy password in Keychain.")
        }
        write(next)
        if let errorMessage {
            if !newPassword.isEmpty { updated.remove() }
            return errorMessage
        }
        if old != updated && !old.remove() {
            return XText("设置已保存，旧密码未能移除，请在钥匙串中清理。", "Saved. Remove the old password in Keychain.")
        }
        return nil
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
        hostsWatch?.cancel()
    }
}
