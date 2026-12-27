import Foundation
import CFNetwork
import Synchronization
import XstPlatform

func xShells() -> [String] {
    setusershell()
    defer { endusershell() }
    var paths: [String] = []
    while let shell = getusershell() {
        if access(shell, X_OK) == 0 { paths.append(String(cString: shell)) }
    }
    return paths
}
func xDefaultShell() -> String {
    guard let shell = getpwuid(getuid())?.pointee.pw_shell, shell.pointee != 0, access(shell, X_OK) == 0 else {
        return "/bin/zsh"
    }
    return String(cString: shell)
}
func xTerminalTypeInDatabase(_ directory: String) -> String {
    let path = directory + "/78/xterm-xst"
    var info = stat()
    return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_size > 0 && access(path, R_OK) == 0
        ? "xterm-xst" : "xterm-256color"
}
func sshArguments(_ profile: [String: Any], _ control: String, _ environment: inout [String: String]) -> [String] {
    var args = ["ssh", "-t", "-M", "-S", control, "-oControlPersist=no"]
    if let proxy = profile["proxy"] as? String {
        environment["XST_PROXY_HELPER"] = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/xst-proxy").path
        let auth = (profile["proxyPasswordRef"] as? String).map { " " + $0 } ?? ""
        args.append("-oProxyCommand=\"$XST_PROXY_HELPER\" '\(proxy)' '%h' %p\(auth)")
    }
    if let port = profile["port"] as? Int, port != 0 { args += ["-p", String(port)] }
    if profile["passwordRef"] != nil {
        args += ["-oPreferredAuthentications=password", "-oPasswordAuthentication=yes"]
        for key in ["SSH_ASKPASS", "SSH_ASKPASS_REQUIRE", "SSH_ASKPASS_PROMPT", "XST_SSH_ACCOUNT"] {
            environment[key] = nil
        }
        if let account = sshPasswordAccount(profile) {
            environment["SSH_ASKPASS"] =
                Bundle.main.bundleURL.appendingPathComponent(
                    "Contents/Helpers/xst-settings.app/Contents/MacOS/xst-settings"
                ).path
            environment["SSH_ASKPASS_REQUIRE"] = "force"
            environment["XST_SSH_ACCOUNT"] = account
            args.append("-oNumberOfPasswordPrompts=1")
        }
    } else if let key = profile["identityFile"] as? String, !key.isEmpty {
        args += ["-i", (key as NSString).expandingTildeInPath]
    }
    return args + ["--", sshDestination(profile)]
}

extension TerminalProxy {
    // Edit only the local child's environment. Login files remain free to override it.
    func apply(to env: inout [String: String], systemSettings: Profile? = nil) -> Bool {
        func set(_ name: String, _ value: String?) {
            env[name] = value
            env[name.uppercased()] = value
        }
        if endpoint == "off" {
            for key in ["http_proxy", "https_proxy", "all_proxy", "no_proxy"] { set(key, nil) }
        } else if !endpoint.isEmpty {
            var url = endpoint
            if !user.isEmpty {
                let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
                guard let name = user.addingPercentEncoding(withAllowedCharacters: safe),
                    let secret = password()?.addingPercentEncoding(withAllowedCharacters: safe),
                    let delimiter = url.range(of: "://")
                else { return false }
                url.insert(contentsOf: name + ":" + secret + "@", at: delimiter.upperBound)
            }
            for key in ["http_proxy", "https_proxy", "all_proxy"] { set(key, url) }
        } else {
            let settings = systemSettings ?? (CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? Profile) ?? [:]
            func address(_ enabled: CFString, _ server: CFString, _ port: CFString, _ scheme: String) -> String? {
                guard (settings[enabled as String] as? NSNumber)?.boolValue == true,
                    var host = settings[server as String] as? String, let number = settings[port as String] as? Int
                else { return nil }
                if host.contains(":") && !host.hasPrefix("[") { host = "[\(host)]" }
                let url = "\(scheme)://\(host):\(number)"
                return validSSHProxy(url) ? url : nil
            }
            let http = address(kCFNetworkProxiesHTTPEnable, kCFNetworkProxiesHTTPProxy, kCFNetworkProxiesHTTPPort, "http")
            // Secure Web Proxy selects HTTPS destinations through an HTTP CONNECT proxy.
            let https = address(kCFNetworkProxiesHTTPSEnable, kCFNetworkProxiesHTTPSProxy, kCFNetworkProxiesHTTPSPort, "http")
            let socks = address(kCFNetworkProxiesSOCKSEnable, kCFNetworkProxiesSOCKSProxy, kCFNetworkProxiesSOCKSPort, "socks5")
            guard http != nil || https != nil || socks != nil else { return true }
            set("http_proxy", http ?? socks)
            set("https_proxy", https ?? socks)
            set("all_proxy", socks)
            let exceptions = settings[kCFNetworkProxiesExceptionsList as String] as? [String] ?? []
            let bypass = exceptions.compactMap { pattern -> String? in
                let name = pattern.hasPrefix("*.") ? String(pattern.dropFirst()) : pattern
                guard !name.isEmpty, name.rangeOfCharacter(from: hostCharacters.inverted) == nil else { return nil }
                return name
            }
            set("no_proxy", bypass.isEmpty ? nil : bypass.joined(separator: ","))
        }
        return true
    }
}

#if TERMINAL
// Immutable Rust login metadata is shared with the file worker for the lifetime of the browser.
final class CommandLogin: @unchecked Sendable {
    let pointer: OpaquePointer
    let destination: String
    let port: UInt16
    let directory: String?
    init?(arguments: ArraySlice<UInt8>, directory: String?) {
        guard let login = arguments.withUnsafeBufferPointer({ xst_ssh_login_parse($0.baseAddress, $0.count) }) else {
            return nil
        }
        pointer = login
        self.directory = directory
        destination = String(cString: xst_ssh_login_destination(login))
        port = xst_ssh_login_port(login)
    }
    deinit { xst_ssh_login_free(pointer) }
}
#endif

@MainActor class Session {
    var output: ((Data) -> Void)?
    var ended: (() -> Void)?
    var initialDirectory: String?
    var remoteHost: [String: Any]?
    var detachedHost = false
    private(set) var controlPath: String?
    private(set) var shell = ""
    private var master: Int32 = -1
    private var pid: pid_t = 0
    private var reader: DispatchSourceRead?
    private static let reads = DispatchQueue(label: "xst.pty.read")
    private let writes = DispatchQueue(label: "xst.pty.write")
    private let closed = Atomic(false)
    private var pendingWrites = 0

    func start(_ shell: String, cols: Int, rows: Int, terminalProxy: TerminalProxy = TerminalProxy()) -> String? {
        self.shell = shell
        var env = ProcessInfo.processInfo.environment
        let name = (shell as NSString).lastPathComponent
        env["TERM"] = remoteHost == nil ? xTerminalTypeInDatabase("/usr/share/terminfo") : "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["SHELL"] = shell
        env["TERM_PROGRAM"] = "xst"
        env["TERM_PROGRAM_VERSION"] = xAppVersion()
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        var arguments = ["-" + name, "-i"]
        if remoteHost == nil && !terminalProxy.apply(to: &env) { return proxyPasswordError() }
        if let remoteHost {
            if let issue = xRemoteHostError(remoteHost) { return issue }
            var template = Array("/tmp/xst-ssh.XXXXXXXX".utf8CString)
            guard let folder = mkdtemp(&template) else { return String(cString: strerror(errno)) }
            let control = String(cString: folder) + "/socket"
            controlPath = control
            arguments = sshArguments(remoteHost, control, &env)
        } else if let hooks = Bundle.main.path(forResource: "shell-integration", ofType: nil) {
            if name == "fish" {
                env["XST_FISH_INTEGRATION"] = hooks + "/xst.fish"
                arguments += ["-C", "source \"$XST_FISH_INTEGRATION\"; set -e XST_FISH_INTEGRATION"]
            } else if name == "zsh" {
                env["XST_ORIGINAL_ZDOTDIR"] = env["ZDOTDIR"]
                env["ZDOTDIR"] = hooks
            }
        }
        var argv = arguments.map { strdup($0) } + [nil]
        var envp = env.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer { for value in argv + envp { free(value) } }
        guard !argv.dropLast().contains(nil), !envp.dropLast().contains(nil) else {
            return String(cString: strerror(ENOMEM))
        }
        var size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: cols), ws_xpixel: 0, ws_ypixel: 0)
        pid = xst_spawn_pty(
            &master, &size, remoteHost == nil ? shell : "/usr/bin/ssh", &argv, &envp, initialDirectory,
            NSHomeDirectory())
        guard pid > 0 else { return String(cString: strerror(errno)) }
        guard fcntl(master, F_SETFD, FD_CLOEXEC) == 0,
            fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK) == 0
        else {
            let error = String(cString: strerror(errno))
            stop()
            return error
        }
        let fd = fcntl(master, F_DUPFD_CLOEXEC, 0)
        guard fd >= 0 else {
            let error = String(cString: strerror(errno))
            stop()
            return error
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: Self.reads)
        reader = source
        source.setCancelHandler { @Sendable in close(fd) }
        source.setEventHandler { @Sendable [weak self] in
            let (chunk, eof) = Self.readBatch(fd)
            guard !chunk.isEmpty || eof else { return }
            // At most one batch per PTY can wait for AppKit.
            source.suspend()
            DispatchQueue.main.async { [weak self] in
                defer { source.resume() }
                guard let self, !closed.load(ordering: .acquiring) else { return }
                if !chunk.isEmpty { output?(chunk) }
                if eof {
                    stop()
                    ended?()
                }
            }
        }
        source.resume()
        return nil
    }

    nonisolated private static func readBatch(_ fd: Int32) -> (Data, Bool) {
        var data = Data(count: 32768)
        let start = DispatchTime.now().uptimeNanoseconds
        var length = 0
        let eof = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let base = buffer.baseAddress else { return true }
            while length < buffer.count {
                let n = read(fd, base + length, buffer.count - length)
                if n > 0 {
                    length += n
                    continue
                }
                if n < 0 && errno == EINTR { continue }
                guard n < 0 && errno == EAGAIN else { return true }
                if length >= 1024 && DispatchTime.now().uptimeNanoseconds - start < 1_000_000 {
                    var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    if poll(&p, 1, 1) > 0 { continue }
                }
                break
            }
            return false
        }
        data.count = length
        return (data, eof)
    }

    // Inspect only this PTY at close time. Never put command arguments in a dialog.
    var runningPrograms: [String] {
        guard pid > 0, master >= 0 else { return [] }
        if let remoteHost { return ["ssh · " + (remoteHost["name"] as? String ?? sshDestination(remoteHost))] }
        let group = tcgetpgrp(master)
        var children = [pid_t](repeating: 0, count: 64)
        let bytes = Int32(children.count * MemoryLayout<pid_t>.stride)
        _ = proc_listchildpids(pid, &children, bytes)
        var groups = Set<pid_t>()
        var names = [String]()
        for child in [group] + children where child > 0 {
            let job = getpgid(child)
            guard job > 0, job != pid, getsid(child) == pid, !groups.contains(job) else { continue }
            guard let name = programName(child) else { continue }
            groups.insert(job)
            names.append(name)
        }
        return names
    }

    private func programName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard pid > 0, proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    private var foregroundGroup: pid_t { master >= 0 ? tcgetpgrp(master) : -1 }

    var foregroundSSH: pid_t {
        let group = foregroundGroup
        return programName(group) == "ssh" ? group : 0
    }

    #if TERMINAL
    var foregroundProgram: (name: String, directory: String?)? {
        let group = foregroundGroup
        guard var name = programName(group) else { return nil }
        // Node launchers such as claude run through a shebang. Show only the
        // absolute entry point's basename, never options, inline code or other arguments.
        if name == "node", let command = commandLine(of: group) {
            if command.arguments.first == UInt8(ascii: "/") {
                let script = String(decoding: command.arguments.prefix { $0 != 0 }, as: UTF8.self)
                let entry = (script as NSString).lastPathComponent
                if entry != "/", !entry.isEmpty { name = entry }
            } else if command.arguments.first == 0, command.executable.count <= 32 {
                // Node's process.title can overwrite argv. Accept only a short command token.
                let token = String(decoding: command.executable, as: UTF8.self)
                if token.wholeMatch(of: /[A-Za-z][A-Za-z0-9_-]*/) != nil { name = token }
            }
        }
        return (name, directory(of: group))
    }

    func login(forPID pid: pid_t) -> CommandLogin? {
        guard let arguments = commandLine(of: pid)?.arguments else { return nil }
        return CommandLogin(arguments: arguments, directory: directory(of: pid))
    }

    private func commandLine(of pid: pid_t) -> (executable: ArraySlice<UInt8>, arguments: ArraySlice<UInt8>)? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var count = 0
        guard sysctl(&mib, 3, nil, &count, nil, 0) == 0, count > 4, count <= 4 * 1024 * 1024 else { return nil }
        var buffer = [UInt8](repeating: 0, count: count)
        guard sysctl(&mib, 3, &buffer, &count, nil, 0) == 0, count > 4 else { return nil }
        let argc = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        guard argc > 1, let end = buffer[4..<count].firstIndex(of: 0) else { return nil }
        let tail = buffer[end..<count].drop(while: { $0 == 0 })
        // KERN_PROCARGS2 also contains the environment. Pass only argv[1...] to the parser.
        guard let executableEnd = tail.firstIndex(of: 0) else { return nil }
        let start = executableEnd + 1
        var limit = start
        for _ in 1..<argc {
            guard let end = tail[limit...].firstIndex(of: 0) else { return nil }
            limit = end + 1
        }
        return (tail[..<executableEnd], tail[start..<limit])
    }
    #endif

    var workingDirectory: String? { directory(of: pid) }

    private func directory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard pid > 0, proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
            guard let path = bytes.bindMemory(to: CChar.self).baseAddress, path.pointee != 0 else { return nil }
            return FileManager.default.string(withFileSystemRepresentation: path, length: strnlen(path, bytes.count))
        }
    }

    func send(_ bytes: Data) {
        guard !bytes.isEmpty, master >= 0 else { return }
        let sent =
            bytes.count <= 256 && pendingWrites == 0
            ? bytes.withUnsafeBytes { max(0, write(master, $0.baseAddress, $0.count)) } : 0
        guard sent < bytes.count else { return }
        let fd = fcntl(master, F_DUPFD_CLOEXEC, 0)
        guard fd >= 0 else { return }
        pendingWrites += 1
        writes.async { [self] in
            defer {
                close(fd)
                DispatchQueue.main.async { self.pendingWrites -= 1 }
            }
            bytes.withUnsafeBytes { buffer in
                guard let base = buffer.baseAddress else { return }
                var offset = sent
                while offset < buffer.count && !self.closed.load(ordering: .acquiring) {
                    let n = write(fd, base + offset, buffer.count - offset)
                    if n > 0 {
                        offset += n
                    } else if n < 0 && errno == EINTR {
                        continue
                    } else if n < 0 && errno == EAGAIN {
                        var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        poll(&p, 1, 50)
                    } else {
                        break
                    }
                }
            }
        }
    }

    func resizeCols(_ cols: Int, rows: Int) {
        var size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: cols), ws_xpixel: 0, ws_ypixel: 0)
        if master >= 0 { xst_resize_pty(master, &size) }
    }

    func stop() {
        if let controlPath {
            unlink(controlPath)
            rmdir((controlPath as NSString).deletingLastPathComponent)
            self.controlPath = nil
        }
        guard !closed.exchange(true, ordering: .acquiringAndReleasing) else { return }
        reader?.cancel()
        reader = nil
        if master >= 0 {
            let group = tcgetpgrp(master)
            if group > 0, pid > 0, getsid(group) == pid { kill(-group, SIGHUP) }
            close(master)
            master = -1
        }
        guard pid > 0 else { return }
        let child = pid
        pid = 0
        kill(child, SIGHUP)
        DispatchQueue.global(qos: .utility).async {
            for _ in 0..<25 {
                let result = waitpid(child, nil, WNOHANG)
                if result == child || (result < 0 && errno == ECHILD) { return }
                usleep(10000)
            }
            kill(child, SIGKILL)
            while waitpid(child, nil, 0) < 0 && errno == EINTR {}
        }
    }
    isolated deinit { stop() }
}
