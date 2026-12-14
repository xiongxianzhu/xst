import Foundation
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
