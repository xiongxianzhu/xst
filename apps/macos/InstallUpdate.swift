import CryptoKit
import Foundation
import Security

// Only replace a validated application after the GUI grants consent and exits.
@main
enum InstallUpdate {
    private static func run(_ path: String, _ arguments: [String]) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        do { try task.run() } catch { return false }
        task.waitUntilExit()
        return task.terminationReason == .exit && task.terminationStatus == 0
    }

    private static func digest(_ path: String) throws -> String {
        let input = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { input.closeFile() }
        var sha = SHA256()
        while let block = try input.read(upToCount: 65536), !block.isEmpty { sha.update(data: block) }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func validCode(original: URL, candidate: URL) -> Bool {
        var old: SecStaticCode?
        var new: SecStaticCode?
        var info: CFDictionary?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(original as CFURL, [], &old) == errSecSuccess, let old,
            SecStaticCodeCreateWithPath(candidate as CFURL, [], &new) == errSecSuccess, let new,
            SecCodeCopySigningInformation(old, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
            let signingInfo = info as? [String: Any]
        else { return false }
        if signingInfo[kSecCodeInfoCertificates as String] != nil {
            guard SecCodeCopyDesignatedRequirement(old, [], &requirement) == errSecSuccess,
                requirement != nil
            else { return false }
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(new, flags, requirement) == errSecSuccess
    }

    private static func directory(_ url: URL) -> stat? {
        var value = stat()
        guard lstat(url.path, &value) == 0, value.st_mode & S_IFMT == S_IFDIR else { return nil }
        return value
    }

    static func main() { exit(install(CommandLine.arguments)) }

    private static func install(_ args: [String]) -> Int32 {
        guard args.count == 5 else { return 1 }
        let target = URL(fileURLWithPath: args[1])
        let parent = getppid()
        guard parent > 1, let initial = directory(target),
            access(target.deletingLastPathComponent().path, W_OK) == 0,
            (try? digest(args[2])) == args[3]
        else { return 2 }
        let files = FileManager.default
        guard
            let stage = try? files.url(
                for: .itemReplacementDirectory, in: .userDomainMask,
                appropriateFor: target, create: true)
        else { return 3 }
        let mount = stage.appendingPathComponent("volume")
        let next = stage.appendingPathComponent("xst.app")
        var mounted = false
        var preserveBackup = false
        func detach() -> Bool { run("/usr/bin/hdiutil", ["detach", "-quiet", mount.path]) }
        func swap() -> Bool { renamex_np(next.path, target.path, UInt32(RENAME_SWAP)) == 0 }
        func launch() -> Bool { run("/usr/bin/open", ["-n", target.path]) }
        defer {
            if (!mounted || detach()) && !preserveBackup {
                do { try files.removeItem(at: stage) } catch { NSLog("xst-install: %@", error.localizedDescription) }
            }
        }
        do { try files.createDirectory(at: mount, withIntermediateDirectories: false) } catch { return 4 }
        guard
            run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-quiet", "-mountpoint", mount.path, args[2]])
        else { return 4 }
        mounted = true
        let source = mount.appendingPathComponent("xst.app")
        guard directory(source) != nil, run("/usr/bin/ditto", [source.path, next.path]), detach() else { return 4 }
        mounted = false
        guard let app = Bundle(url: next), app.bundleIdentifier == "com.quwei.xst",
            app.infoDictionary?["CFBundleShortVersionString"] as? String == args[4],
            validCode(original: target, candidate: next)
        else { return 4 }
        var consent: UInt8 = 0
        guard write(STDOUT_FILENO, "R", 1) == 1, read(STDIN_FILENO, &consent, 1) == 1, consent == UInt8(ascii: "Y")
        else { return 4 }
        for _ in 0..<300 {
            if getppid() != parent { break }
            usleep(100000)
        }
        guard getppid() != parent, let current = directory(target),
            initial.st_ino == current.st_ino, initial.st_dev == current.st_dev
        else { return 4 }
        guard swap() else {
            _ = launch()
            return 4
        }
        if launch() { return 0 }
        preserveBackup = !swap()
        if !preserveBackup { _ = launch() }
        return 4
    }
}
