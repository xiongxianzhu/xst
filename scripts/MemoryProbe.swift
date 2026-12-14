import AppKit

// A valid DSR reply proves that the parser reached the last output byte.
private func syncTerminal() -> Int32 {
    var saved = termios()
    guard tcgetattr(STDIN_FILENO, &saved) == 0 else { return 1 }
    var raw = saved
    cfmakeraw(&raw)
    withUnsafeMutableBytes(of: &raw.c_cc) { cc in
        cc[Int(VMIN)] = 0
        cc[Int(VTIME)] = 50
    }
    guard tcsetattr(STDIN_FILENO, TCSANOW, &raw) == 0 else { return 1 }
    defer { tcsetattr(STDIN_FILENO, TCSANOW, &saved) }
    guard write(STDOUT_FILENO, "\u{1b}[6n", 4) == 4 else { return 1 }
    var reply = [UInt8](repeating: 0, count: 63)
    var used = 0
    while used < reply.count {
        let n = reply.withUnsafeMutableBytes { bytes in
            read(STDIN_FILENO, bytes.baseAddress?.advanced(by: used), bytes.count - used)
        }
        if n < 0 && errno == EINTR { continue }
        if n <= 0 { break }
        used += n
        if reply.prefix(used).contains(82) { break }
    }
    let response = reply.prefix(used)
    if response.starts(with: [27, 91]), response.last == 82 {
        let fields = response.dropFirst(2).dropLast().split(separator: 59, omittingEmptySubsequences: false)
        if fields.count == 2
            && fields.allSatisfy({ field in
                field.allSatisfy { (48...57).contains($0) } && (UInt32(String(decoding: field, as: UTF8.self)) ?? 0) > 0
            })
        {
            return 0
        }
    }
    FileHandle.standardError.write(Data("No valid cursor-position reply (\(used) bytes received).\n".utf8))
    return 1
}

@MainActor private func measure() -> Int32 {
    let args = CommandLine.arguments
    if args.count == 2, args[1] == "--sync-terminal" { return syncTerminal() }
    guard args.count == 3, let pid = Int32(args[1]), let app = NSRunningApplication(processIdentifier: pid) else {
        return 1
    }
    let hidden = args[2] == "hidden"
    if hidden && !app.isHidden { app.hide() }
    if !hidden && !app.isActive { app.activate(options: []) }
    for _ in 0..<12 {
        if hidden ? app.isHidden : app.isActive { break }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
        return 1
    }
    func bounds(_ window: [String: Any]) -> CGRect? {
        guard let rect = window[kCGWindowBounds as String] as? [String: Any] else { return nil }
        return CGRect(dictionaryRepresentation: rect as CFDictionary)
    }
    let matches = windows.indices.filter { index in
        let w = windows[index]
        guard w[kCGWindowOwnerPID as String] as? Int32 == pid, w[kCGWindowLayer as String] as? Int == 0,
            let rect = bounds(w)
        else { return false }
        return rect.width > 100 && rect.height > 100
    }
    if hidden {
        guard app.isHidden, matches.isEmpty else { return 2 }
    } else {
        guard app.isActive, matches.count == 1, let index = matches.first, let rect = bounds(windows[index]) else {
            return 2
        }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        for w in windows[..<index]
        where w[kCGWindowLayer as String] as? Int == 0 && w[kCGWindowAlpha as String] as? Double != 0 {
            if bounds(w)?.contains(center) == true { return 2 }
        }
    }
    var usage = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &usage) {
        proc_pid_rusage(pid, RUSAGE_INFO_V4, UnsafeMutableRawPointer($0).assumingMemoryBound(to: rusage_info_t?.self))
    }
    guard result == 0 else { return 1 }
    print(usage.ri_phys_footprint, usage.ri_resident_size, usage.ri_lifetime_max_phys_footprint)
    return 0
}

exit(measure())
