import AppKit

@MainActor
final class SettingsProcess {
    typealias Reply = @Sendable (String?, String?) -> Void

    private let directory: String
    private let executable: URL
    private var task: Process?
    private var input: FileHandle?
    private var reader: DispatchSourceRead?
    private var page = 0
    private var hostID: Data?
    private var updateTag: String?
    private var request = 0

    var action: ((Selector) -> Void)?
    var connectRemoteHost: ((String) -> Void)?
    var checkUpdates: ((@escaping Reply) -> Void)?
    var viewUpdate: ((String, @escaping Reply) -> Void)?
    var launchFailed: ((NSError) -> Void)?
    var pid: pid_t {
        guard let task, task.isRunning else { return 0 }
        return task.processIdentifier
    }

    init(config: Config, executable: URL) {
        directory = config.fileURL.deletingLastPathComponent().path
        self.executable = executable
    }

    func showPage(_ selected: SettingsPage) {
        let current = selected == .current
        let command = current ? "S" : String(selected.rawValue)
        if pid != 0, let input, SettingsPipe.send(Data(command.utf8), to: input.fileDescriptor) { return }
        stop()
        let child = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        child.executableURL = executable
        child.arguments = ["--settings-panel", directory, String(current ? page : selected.rawValue)]
        child.standardInput = stdin
        child.standardOutput = stdout
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try child.run()
        } catch {
            launchFailed?(error as NSError)
            return
        }
        task = child
        input = stdin.fileHandleForWriting
        reader = SettingsPipe.listen(stdout.fileHandleForReading) { [weak self] data in
            guard let self, task === child else { return }
            if data.isEmpty {
                stop()
                return
            }
            for byte in data {
                guard task === child else { break }
                receive(byte)
            }
        }
    }

    private func receive(_ byte: UInt8) {
        // The UUID can span reads or share a read with the next command.
        if hostID != nil {
            hostID?.append(byte)
            if let data = hostID, data.count == 36 {
                hostID = nil
                if let id = String(data: data, encoding: .ascii), UUID(uuidString: id) != nil {
                    connectRemoteHost?(id)
                }
            }
            return
        }
        switch byte {
        case UInt8(ascii: "H"): hostID = Data()
        case UInt8(ascii: "N"): action?(#selector(App.newWindow(_:)))
        case UInt8(ascii: "T"): action?(#selector(App.dockTab(_:)))
        case UInt8(ascii: "Q"): action?(#selector(NSApplication.terminate(_:)))
        case UInt8(ascii: "A"): action?(#selector(App.about(_:)))
        case UInt8(ascii: "U"):
            updateTag = nil
            if let checkUpdates { checkUpdates(reply()) } else { action?(#selector(App.updates(_:))) }
        case UInt8(ascii: "V"):
            if let updateTag { viewUpdate?(updateTag, reply()) }
        default:
            if Int(byte) < SettingsPage.count.rawValue { page = Int(byte) }
        }
    }

    private func reply() -> Reply {
        request += 1
        return { [weak self, id = request] message, tag in
            DispatchQueue.main.async { [weak self] in
                guard let self, request == id, pid != 0, let input else { return }
                let text = (message ?? "") as NSString
                var end = min(text.length, 2000)
                if end > 0, CFStringIsSurrogateHighCharacter(text.character(at: end - 1)) { end -= 1 }
                do {
                    var frame = Data([UInt8(ascii: "R")])
                    frame.append(try JSONEncoder().encode([text.substring(to: end), tag ?? ""]))
                    frame.append(10)
                    if SettingsPipe.send(frame, to: input.fileDescriptor) {
                        updateTag = tag?.isEmpty == false ? tag : nil
                    }
                } catch {
                    launchFailed?(error as NSError)
                }
            }
        }
    }

    func stop() {
        request += 1
        updateTag = nil
        hostID = nil
        reader?.cancel()
        reader = nil
        input?.closeFile()
        input = nil
        task = nil
    }

    isolated deinit { stop() }
}
