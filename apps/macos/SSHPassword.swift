import AppKit
import Security
import XstPlatform

private func passwordQuery(_ account: String) -> [String: Any] {
    [
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.quwei.xst.ssh",
        kSecAttrAccount as String: account,
    ]
}
func xStoreSSHPassword(_ profile: [String: Any], _ password: String) -> Bool {
    guard let account = sshPasswordAccount(profile), !password.isEmpty else { return false }
    var query = passwordQuery(account)
    query[kSecAttrLabel as String] = "xst SSH · " + sshDestination(profile)
    query[kSecValueData as String] = Data(password.utf8)
    return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
}
@discardableResult func xDeleteSSHPassword(_ profile: [String: Any]) -> Bool {
    guard let account = sshPasswordAccount(profile) else { return true }
    let result = SecItemDelete(passwordQuery(account) as CFDictionary)
    return result == errSecSuccess || result == errSecItemNotFound
}

// Let the same signed helper create and read its own Keychain items.
func proxyCredentialKey(_ profile: Profile) -> String? {
    guard let url = profile["proxy"] as? String, let ref = profile["proxyPasswordRef"] as? String else { return nil }
    return url + "#" + ref
}

@discardableResult func updateProxyCredential(_ key: String, user: String = "", password: String? = nil) -> Bool {
    let task = Process()
    task.executableURL = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("xst-proxy")
    task.arguments = [password == nil ? "--delete" : "--store", key]
    let pipe = Pipe()
    task.standardInput = pipe
    do {
        if let password {
            try pipe.fileHandleForWriting.write(contentsOf: Data((user + "\0" + password).utf8))
        }
        try pipe.fileHandleForWriting.close()
        try task.run()
        task.waitUntilExit()
        return task.terminationStatus == 0
    } catch { return false }
}

private func executable(_ pid: pid_t) -> String? {
    var path = [UInt8](repeating: 0, count: Int(XSTPathCapacity))
    let count = proc_pidpath(pid, &path, UInt32(path.count))
    guard count > 0 else { return nil }
    return String(bytes: path.prefix(Int(count)), encoding: .utf8)
}

// A direct invocation or a ProxyCommand must never receive a stored password.
private func isSessionSSH() -> Bool {
    let parent = getppid()
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout.size(ofValue: info))
    let contents = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
    return executable(parent) == "/usr/bin/ssh" && proc_pidinfo(parent, PROC_PIDTBSDINFO, 0, &info, size) == size
        && executable(pid_t(info.pbi_ppid))
            == contents.appendingPathComponent("MacOS/xst").resolvingSymlinksInPath().path
}

func sshAskPass(_ prompt: String) -> Int32 {
    let env = ProcessInfo.processInfo.environment
    guard let account = env["XST_SSH_ACCOUNT"], !account.isEmpty, isSessionSSH() else { return 1 }
    let kind = env["SSH_ASKPASS_PROMPT"] ?? ""
    if kind.isEmpty, prompt.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("'s password:") {
        var query = passwordQuery(account)
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess, let data = value as? Data, !data.isEmpty
        {
            do {
                try FileHandle.standardOutput.write(contentsOf: data)
                return 0
            } catch { return 1 }
        }
    }
    if kind == "none" {
        do {
            try FileHandle.standardError.write(contentsOf: Data((prompt + "\n").utf8))
            return 0
        } catch { return 1 }
    }
    let flags = RPP_REQUIRE_TTY | (kind == "confirm" ? RPP_ECHO_ON : RPP_ECHO_OFF)
    return withUnsafeTemporaryAllocation(of: CChar.self, capacity: 1024) { buffer in
        guard let base = buffer.baseAddress else { return 1 }
        defer { memset_s(base, buffer.count, 0, buffer.count) }
        guard readpassphrase(prompt, base, buffer.count, flags) != nil else { return 1 }
        let count = strlen(base)
        return write(STDOUT_FILENO, base, count) == count ? 0 : 1
    }
}

@MainActor func secureField(_ input: NSRect, _ caption: String, delegate: NSTextFieldDelegate? = nil) -> (NSBox, NSSecureTextField) {
    let well = NSBox(frame: input)
    well.boxType = .custom
    well.borderWidth = 0
    well.titlePosition = .noTitle
    well.cornerRadius = input.height / 2
    well.contentViewMargins = NSZeroSize
    well.fillColor = NSColor.labelColor.withAlphaComponent(0.09)
    let secret = NSSecureTextField()
    secret.isBordered = false
    secret.isBezeled = false
    secret.drawsBackground = false
    secret.focusRingType = .none
    secret.font = xInterfaceFont(13, NSFont.Weight.regular)
    secret.delegate = delegate
    secret.setAccessibilityLabel(caption)
    let h: CGFloat = secret.intrinsicContentSize.height
    secret.frame = NSMakeRect(10, (input.height - h) / 2, NSWidth(input) - 20, h)
    well.contentView?.addSubview(secret)
    return (well, secret)
}

// A manually started client has no saved account. Only answer the requesting SSH process.
@MainActor func connectionAskPass(_ prompt: String) -> Int32 {
    let env = ProcessInfo.processInfo.environment
    guard let host = env["XST_SFTP_ASKPASS_HOST"], !host.isEmpty, isSessionSSH() else { return 1 }
    let kind = env["SSH_ASKPASS_PROMPT"] ?? ""
    if kind == "none" { return 0 }
    guard kind.isEmpty else { return 1 }
    let parent = getppid()
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let title = env["XST_MONITOR_ASKPASS"] == "1" ? XText("资源监控", "Resource Monitor") : "SFTP"
    let dialog = GlassDialog(title + " · " + host, detail: String(prompt.prefix(512)))
    let (well, field) = secureField(NSMakeRect(0, 0, 332, settingsFieldHeight), prompt)
    let form = NSView(frame: well.frame)
    form.addSubview(well)
    dialog.accessoryView = form
    dialog.addButton(withTitle: XText("继续", "Continue"))
    dialog.addButton(withTitle: XText("取消", "Cancel"))
    dialog.present(on: nil, focus: field)
    well.fillColor = .selectedContentBackgroundColor.withAlphaComponent(0.24)
    let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
        if getppid() != parent { MainActor.assumeIsolated { NSApp.abortModal() } }
    }
    RunLoop.main.add(timer, forMode: .modalPanel)
    defer { timer.invalidate(); field.stringValue = "" }
    app.activate(ignoringOtherApps: true)
    guard app.runModal(for: dialog) == .alertFirstButtonReturn, getppid() == parent else { return 1 }
    do {
        try FileHandle.standardOutput.write(contentsOf: Data(field.stringValue.utf8))
        return 0
    } catch { return 1 }
}
