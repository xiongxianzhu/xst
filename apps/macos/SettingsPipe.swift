import Foundation

// The parent owns stdin. Closing its writer also shuts down the helper.
enum SettingsPipe {
    static func send(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return false }
            var sent = 0
            while sent < bytes.count {
                let n = write(fd, base + sent, bytes.count - sent)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                sent += n
            }
            return true
        }
    }

    @MainActor
    static func listen(_ handle: FileHandle, receive: @escaping @MainActor (Data) -> Void) -> DispatchSourceRead {
        let fd = handle.fileDescriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 4096)
            let n = read(fd, &buffer, buffer.count)
            if n < 0 && errno == EINTR { return }
            receive(Data(buffer.prefix(max(0, n))))
        }
        source.setCancelHandler { handle.closeFile() }
        source.resume()
        return source
    }
}

enum SettingsPage: Int {
    case current = -1
    case appearance
    case colors
    case terminal
    case shortcuts
    case remoteHosts
    case about
    case proxy
    case count
}
