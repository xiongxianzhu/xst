import AppKit
import CoreText
import UniformTypeIdentifiers

typealias UpdateAlertResponse = @MainActor (Updates, NSApplication.ModalResponse) -> Void
#if arch(x86_64)
let updateArchitecture = "x86_64"
let updateStatePrefix = "xst.update.x86_64."
#else
let updateArchitecture = "arm64"
let updateStatePrefix = "xst.update."
#endif
func updateFileName(_ version: String, legacy: Bool = false) -> String {
    let arch = updateArchitecture == "x86_64" ? "amd64" : updateArchitecture
    let suffix = legacy ? updateArchitecture : "macos-" + arch
    return "xst-" + version + "-" + suffix + ".dmg"
}
func validUpdateFile(_ file: String, version: String) -> Bool {
    guard !version.hasPrefix("v"), versionParts(version) != nil else { return false }
    return file == updateFileName(version) || file == updateFileName(version, legacy: true)
}
private func versionParts(_ text: String?) -> [Int]? {
    guard let text else { return nil }
    let parts = text.dropFirst(text.hasPrefix("v") ? 1 : 0).split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3,
        parts.allSatisfy({ (1...9).contains($0.count) && $0.utf8.allSatisfy { (48...57).contains($0) } })
    else { return nil }
    return parts.compactMap { Int($0) }
}
func xCompareRelease(_ tag: String?, _ current: String?, _ valid: inout Bool) -> ComparisonResult {
    guard let a = versionParts(tag), let b = versionParts(current) else {
        valid = false
        return .orderedSame
    }
    valid = true
    if a == b { return .orderedSame }
    return a.lexicographicallyPrecedes(b) ? .orderedAscending : .orderedDescending
}
protocol DownloadProgress: AnyObject {
    var countOfBytesReceived: Int64 { get }
    var countOfBytesExpectedToReceive: Int64 { get }
    func cancel()
}
extension URLSessionDownloadTask: DownloadProgress {}
@MainActor class Updates: NSObject {
    private(set) var restarting = false
    var availabilityChanged: (() -> Void)?
    private var _busy: Bool = false
    private var _manual: Bool = false
    private weak var checkingPanel: GlassDialog?
    private var shouldPresentResult: Bool {
        _manual && _transferTag == nil && (_shownAlert == nil || _shownAlert === checkingPanel)
            && (_pendingAlert == nil || _pendingAlert === checkingPanel)
    }
    private var _monitoring: Bool = false
    private var _timer: Timer!
    private(set) var _state: NSMutableDictionary!
    private var _stateKey: String!
    private var _repo: String!
    private var _version: String!
    private var _network: URLSession!
    var _download: DownloadProgress?
    private var _progressTimer: Timer!
    private var _received: Int64 = 0
    private var _expected: Int64 = 0
    private weak var _progressLabel: NSTextField?
    private(set) weak var _progressBar: NSProgressIndicator?
    var _transferTag: String!
    private var _consent: FileHandle!
    private var _pendingAlert: GlassDialog!
    private var _shownAlert: GlassDialog!
    private var _pendingResponse: UpdateAlertResponse!
    private var _checkReplies: [(String?, String?) -> Void] = []
    var availableTag: String? {
        guard let tag = knownTag() else { return nil }
        return _transferTag == nil && tag == _state["ignored"] as? String ? nil : tag
    }
    var availabilityText: String {
        if _download != nil {
            let amount =
                downloadPercent.map { $0.stringValue + "%" }
                ?? ByteCountFormatter.string(fromByteCount: _received, countStyle: .file)
            return String(format: XText("正在下载 %@ · %@", "Downloading %@ · %@"), _transferTag ?? "", amount)
        }
        let format =
            _consent != nil
            ? XText("重启更新到 %@", "Restart to update to %@")
            : _transferTag != nil ? XText("正在校验更新 %@", "Verifying update %@") : XText("发现新版本 %@", "New version %@")
        return String(format: format, availableTag ?? "")
    }
    var availabilitySymbol: String {
        if _transferTag != nil && _download == nil && _consent == nil { return "checkmark.shield" }
        return _consent != nil
            ? "arrow.clockwise.circle.fill" : (_transferTag != nil ? "arrow.down.circle.fill" : "arrow.down.circle")
    }
    var downloadPercent: NSNumber? {
        guard _download != nil, _expected > 0 else { return nil }
        return NSNumber(value: Int(min(100, 100 * Double(_received) / Double(_expected))))
    }
    override convenience init() {
        self.init(
            repository: Bundle.main.infoDictionary?["XSTReleaseRepository"] as? String, version: xAppVersion(),
            session: nil)
    }
    init(repository repo: String?, version: String?, session: URLSession?) {
        super.init()
        _repo = repo ?? ""
        _version = version ?? ""
        _state = NSMutableDictionary()

        _network = session ?? .shared
        let notifications: NotificationCenter! = NotificationCenter.default
        notifications.addObserver(
            self, selector: #selector(retryAlert(_:)), name: NSApplication.didBecomeActiveNotification, object: nil)
        notifications.addObserver(
            self, selector: #selector(retryAlert(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
        notifications.addObserver(
            self, selector: #selector(retryAlert(_:)), name: NSWindow.didEndSheetNotification, object: nil)
    }
    func presentPendingAlert() {
        guard let alert = _pendingAlert, _shownAlert == nil, NSApp.isActive, NSApp.modalWindow == nil,
            let window = NSApp.keyWindow ?? NSApp.mainWindow, window.canBecomeMain, window.isVisible,
            !window.isMiniaturized, window.sheetParent == nil, window.attachedSheet == nil
        else { return }
        let response = _pendingResponse
        _pendingAlert = nil
        _pendingResponse = nil
        _shownAlert = alert
        alert.present(on: window) { [weak self, weak alert] choice in
            guard let self, let alert, _shownAlert === alert else { return }
            _shownAlert = nil
            response?(self, choice)
            retryAlert(nil)
        }
    }
    @objc func retryAlert(_ note: Notification!) {
        if _pendingAlert == nil {
            return
        }
        // Activation and sheet notifications can precede AppKit's key-window update.
        DispatchQueue.main.async { () -> Void in
            self.presentPendingAlert()
        }
    }
    func presentAlert(_ alert: GlassDialog!, response: UpdateAlertResponse!) {
        _pendingAlert = alert
        _pendingResponse = response
        // A completed transfer supersedes its own progress sheet.
        _shownAlert?.dismiss(with: .abort)
        self.retryAlert(nil)
    }
    func scheduleAfter(_ delay: TimeInterval) {
        _timer?.invalidate()
        if !_monitoring {
            return
        }
        _timer = Timer.scheduledTimer(withTimeInterval: max(0.1, delay), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
    }
    func checkIfDue() {
        if !_monitoring || _busy {
            return
        }
        let delay: TimeInterval = (_state["next"] as? Date)?.timeIntervalSinceNow ?? 0
        if delay > 0 {
            self.scheduleAfter(min(delay, 86400))
        } else {
            _manual = false
            self.beginCheck()
        }
    }
    @objc func wake(_ note: Notification!) {
        self.checkIfDue()
    }
    func startMonitoring() {
        if _monitoring || _repo.isEmpty {
            return
        }
        _stateKey = updateStatePrefix.appending(_repo)
        _state = NSMutableDictionary(dictionary: UserDefaults.standard.dictionary(forKey: _stateKey) ?? [:])
        _monitoring = true
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(wake(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        availabilityChanged?()
        self.scheduleAfter(5)
    }
    func stopMonitoring() {
        _monitoring = false
        _manual = false
        _checkReplies.removeAll()
        self.stopDownloadProgress()
        _download?.cancel()
        _download = nil
        _transferTag = nil
        _consent?.closeFile()
        _consent = nil
        _pendingAlert = nil
        _pendingResponse = nil
        let sheet = _shownAlert
        _shownAlert = nil
        sheet?.dismiss(with: .abort)
        _timer?.invalidate()
        _timer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
    func recordResult(_ success: Bool) {
        if !_monitoring {
            return
        }
        let delay: TimeInterval = success ? 86400 : 3600
        _state["next"] = Date(timeIntervalSinceNow: delay)
        UserDefaults.standard.set(_state, forKey: _stateKey)
        self.scheduleAfter(delay)
        availabilityChanged?()
    }
    func knownTag() -> String? {
        if _transferTag != nil {
            return _transferTag
        }
        let tag = _state["tag"] as? String
        var valid = false
        return (xCompareRelease(tag, _version, &valid) == ComparisonResult.orderedDescending && valid) ? tag : nil
    }
    func refreshProgress() {
        if _progressLabel != nil {
            _progressLabel?.stringValue = self.availabilityText
            let percent = self.downloadPercent
            _progressBar?.isIndeterminate = (percent == nil)
            if percent != nil {
                _progressBar?.stopAnimation(nil)
                _progressBar?.doubleValue = percent?.doubleValue ?? 0
            } else {
                _progressBar?.startAnimation(nil)
            }
        }
        availabilityChanged?()
    }
    func sampleDownload() {
        let received: Int64 = max(0, _download?.countOfBytesReceived ?? 0)
        let expected: Int64 = _download?.countOfBytesExpectedToReceive ?? 0
        if _received == received && _expected == expected {
            return
        }
        let previous = self.downloadPercent
        _received = received
        _expected = expected
        if previous == nil || previous != downloadPercent {
            self.refreshProgress()
        }
    }
    func stopDownloadProgress() {
        _progressTimer?.invalidate()
        _progressTimer = nil
        _expected = 0
        _received = _expected
    }
    func showProgress() {
        let alert = GlassDialog(XText("后台更新", "Background Update"), branded: true)
        let view = NSView(frame: NSMakeRect(0, 0, 248, 42))
        let label = NSTextField(labelWithString: "")
        label.frame = NSMakeRect(0, 20, 248, 20)
        label.alignment = NSTextAlignment.center
        view.addSubview(label)
        let bar = NSProgressIndicator(frame: NSMakeRect(0, 0, 248, 16))
        view.addSubview(bar)
        alert.accessoryView = view
        _progressLabel = label
        _progressBar = bar
        self.refreshProgress()
        alert.addButton(withTitle: XText("关闭", "Close"))
        self.presentAlert(alert, response: nil)
    }
    @objc func showAvailableRelease() {
        if _pendingAlert != nil || _shownAlert != nil { return presentPendingAlert() }
        if _consent != nil { return confirmRestart() }
        if _transferTag != nil { return showProgress() }
        if let tag = availableTag { presentTag(tag, notes: _state["notes"] as? String ?? "") }
    }
    func showReleaseForTag(_ tag: String) -> Bool {
        guard tag == knownTag() else { return false }
        if _transferTag != nil {
            showAvailableRelease()
        } else {
            presentTag(tag, notes: _state["notes"] as? String ?? "")
        }
        return true
    }
    func replyToChecks(_ message: String, tag: String?) {
        let replies = _checkReplies
        _checkReplies.removeAll()
        for reply in replies { reply(message, tag) }
    }
    func failure(_ message: String, detail: String?) {
        recordResult(false)
        replyToChecks([message, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"), tag: nil)
        if shouldPresentResult {
            self.message(message, detail: detail, url: nil)
        }
    }
    private func ignore(_ tag: String) {
        guard _monitoring else { return }
        _state["ignored"] = tag
        UserDefaults.standard.set(_state, forKey: _stateKey)
        availabilityChanged?()
    }
    func message(_ message: String, detail: String?, url: URL?) {
        let alert = GlassDialog(message, detail: detail ?? "", branded: true)
        alert.addButton(withTitle: url == nil ? XText("好", "OK") : XText("前往下载", "Open Download Page"))
        if url != nil {
            alert.addButton(withTitle: XText("稍后", "Later"))
            alert.addButton(withTitle: XText("忽略此版本", "Ignore This Version"))
        }
        presentAlert(alert) { updates, choice in
            guard let url else { return }
            if choice == .alertThirdButtonReturn { updates.ignore(url.lastPathComponent) }
            if choice == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
        }
    }
    func showTag(_ raw: String, notes text: String) {
        var tag = raw
        let current = _version
        var valid = false
        let compare = xCompareRelease(tag, current, &valid)
        if !valid {
            self.failure(
                XText("版本格式无法识别", "Unrecognized version"),
                detail: XText("发布标签应采用 v1.2.3 格式。", "Use a release tag such as v1.2.3."))
            return
        }
        if compare != ComparisonResult.orderedDescending {
            _state.removeObject(forKey: "tag")
            _state.removeObject(forKey: "notes")
            self.recordResult(true)
            self.replyToChecks(XText("当前已是最新版本", "You\'re up to date"), tag: nil)
            if shouldPresentResult {
                self.message(XText("当前已是最新版本", "You\'re up to date"), detail: current, url: nil)
            }
            return
        }
        if !tag.hasPrefix("v") {
            tag = "v".appending(tag)
        }
        let notes = String(text.prefix(1200))
        _state["tag"] = tag
        _state["notes"] = notes
        self.recordResult(true)
        self.replyToChecks(String(format: XText("发现新版本 %@", "New version %@"), tag), tag: tag)
        if shouldPresentResult {
            self.presentTag(tag, notes: notes)
        }
    }
    func updateReadyWithConsent(_ consent: FileHandle!) {
        _consent = consent
        availabilityChanged?()
        self.confirmRestart()
    }
    func confirmRestart() {
        guard let consent = _consent else {
            return
        }
        let title = String(format: XText("%@ 已准备好安装", "%@ is ready to install"), _transferTag ?? "")
        let alert = GlassDialog(
            title,
            detail: XText(
                "重启将关闭所有终端窗口和正在运行的会话。请先保存工作。",
                "Restarting closes all terminal windows and running sessions. Save your work first."), branded: true)
        alert.addButton(withTitle: XText("稍后重启", "Restart Later"))
        alert.addButton(withTitle: XText("立即重启", "Restart Now"))
        self.presentAlert(alert) { (updates: Updates!, choice: NSApplication.ModalResponse) -> Void in
            if choice != NSApplication.ModalResponse.alertSecondButtonReturn || updates._consent != consent {
                return
            }
            var yes: CChar = 89
            var sent: ssize_t
            repeat {
                sent = write(consent.fileDescriptor, &yes, 1)
            } while sent < 0 && errno == EINTR
            consent.closeFile()
            updates._consent = nil
            if sent == 1 {
                updates.restarting = true
                NSApp.terminate(nil)
            } else {
                updates.transferFailed(updates.releasePageForTag(updates._transferTag ?? ""))
            }
        }
    }
    func transferFailed(_ page: URL!) {
        _transferTag = nil
        _download = nil
        availabilityChanged?()
        if _monitoring {
            self.message(
                XText("无法准备更新", "Could not prepare update"),
                detail: XText(
                    "请检查网络、安装包及应用目录的写入权限，也可以从发布页手动安装。",
                    "Check your connection and app folder permissions, or install manually from the release page."),
                url: page)
        }
    }
    private nonisolated static func prepare(_ image: URL, hash: String, version: String) -> FileHandle? {
        let bundle = Bundle.main.bundleURL
        let helper = Process()
        helper.executableURL = bundle.appendingPathComponent("Contents/Helpers/xst-install")
        helper.arguments = [bundle.path, image.path, hash, version]
        let input = Pipe()
        let output = Pipe()
        helper.standardInput = input
        helper.standardOutput = output
        let writer = input.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { return nil }
        do {
            try helper.run()
            if try output.fileHandleForReading.read(upToCount: 1) == Data("R".utf8) { return writer }
        } catch { NSLog("xst-install: %@", error.localizedDescription) }
        writer.closeFile()
        return nil
    }
    private func downloadTag(_ tag: String, file: String, hash: String, page: URL) {
        guard _transferTag == nil else { return }
        let version = String(tag.dropFirst())
        guard let url = URL(string: "https://github.com/" + _repo + "/releases/download/" + tag + "/" + file) else {
            return transferFailed(page)
        }
        _transferTag = tag
        let task = _network.downloadTask(with: url) { [weak self] location, response, error in
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let image = dir.appendingPathComponent(file)
            var saved = false
            if let location, error == nil, (response as? HTTPURLResponse)?.statusCode == 200 {
                do {
                    try fm.createDirectory(
                        at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    try fm.moveItem(at: location, to: image)
                    saved = true
                } catch { NSLog("xst update: %@", error.localizedDescription) }
            }
            Task { @MainActor [weak self, saved] in
                defer {
                    if fm.fileExists(atPath: dir.path) {
                        do { try fm.removeItem(at: dir) } catch { NSLog("xst cleanup: %@", error.localizedDescription) }
                    }
                }
                guard let self, _transferTag == tag else { return }
                stopDownloadProgress()
                _download = nil
                guard saved, _monitoring else { return transferFailed(page) }
                refreshProgress()
                let consent = await Task.detached(priority: .utility) {
                    Updates.prepare(image, hash: hash, version: version)
                }.value
                guard _monitoring, _transferTag == tag else {
                    consent?.closeFile()
                    return
                }
                if let consent { updateReadyWithConsent(consent) } else { transferFailed(page) }
            }
        }
        _download = task
        refreshProgress()
        _progressTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sampleDownload() }
        }
        task.resume()
    }
    func releasePageForTag(_ tag: String) -> URL? {
        URL(string: "https://github.com/" + _repo + "/releases/tag/" + tag)
    }
    func presentTag(_ tag: String, notes: String) {
        let page = releasePageForTag(tag)
        let title = String(format: XText("发现新版本 %@", "New version %@"), tag)
        let version = String(tag.dropFirst())
        // Earlier clients cached only the digest of the legacy image.
        let file = _state["file"] as? String ?? updateFileName(version, legacy: true)
        if let page, tag.hasPrefix("v"), validUpdateFile(file, version: version),
            let hash = _state["sha256"] as? String, !hash.isEmpty, _state["tag"] as? String == tag, _transferTag == nil
        {
            let detail =
                notes.isEmpty
                ? XText("可以在继续使用终端时下载更新。", "Download the update while continuing to use the terminal.") : notes
            let alert = GlassDialog(title, detail: detail, branded: true)
            alert.addButton(withTitle: XText("后台下载", "Download in Background"))
            alert.addButton(withTitle: XText("稍后", "Later"))
            alert.addButton(withTitle: XText("忽略此版本", "Ignore This Version"))
            presentAlert(alert) { updates, choice in
                if choice == .alertFirstButtonReturn { updates.downloadTag(tag, file: file, hash: hash, page: page) }
                if choice == .alertThirdButtonReturn { updates.ignore(tag) }
            }
        } else {
            message(
                title,
                detail: String(
                    format: XText("当前版本 %@\n\n%@", "Current version %@\n\n%@"), _version ?? "",
                    String(notes.prefix(1200))), url: page)
        }
    }
    func check(in host: NSWindow? = nil) {
        if _pendingAlert != nil || _shownAlert != nil {
            self.presentPendingAlert()
            return
        }
        if _transferTag != nil {
            self.showAvailableRelease()
            return
        }
        _manual = true
        if let host, host.attachedSheet == nil {
            let status = GlassDialog(
                XText("检查更新", "Check for Updates"), detail: XText("正在检查…", "Checking for updates…"), branded: true)
            let bar = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 240, height: 12))
            bar.isIndeterminate = true
            bar.startAnimation(nil)
            status.accessoryView = bar
            status.addButton(withTitle: XText("关闭", "Close"))
            checkingPanel = status
            presentAlert(status) { updates, choice in
                if choice != .abort { updates._manual = false }
            }
        }
        if !_busy {
            self.beginCheck()
        }
    }
    func checkWithReply(_ reply: @escaping (String?, String?) -> Void) {
        if let tag = knownTag() {
            reply(
                _transferTag == nil ? String(format: XText("发现新版本 %@", "New version %@"), tag) : availabilityText, tag)
            return
        }
        _checkReplies.append(reply)
        if !_busy {
            _manual = false
            beginCheck()
        }
    }
    func beginCheck() {
        guard !_busy else { return }
        guard !_repo.isEmpty,
            let url = URL(string: "https://github.com/" + _repo + "/releases/latest/download/latest.json")
        else {
            return failure(
                XText("尚未配置更新源", "Update source not configured"),
                detail: _version.isEmpty ? nil : XText("当前版本 ", "Current version ") + _version)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("xst-updater", forHTTPHeaderField: "User-Agent")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        _busy = true
        Task {
            defer { _busy = false }
            do {
                let (data, response) = try await _network.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if [404, 403, 429].contains(status) {
                    try await checkReleasePage()
                    return
                }
                guard status == 200, let result = (try? JSONSerialization.jsonObject(with: data)) as? Profile else {
                    return failure(
                        XText("无法检查更新", "Could not check for updates"),
                        detail: status == 200
                            ? XText("更新清单格式无效。", "The update manifest is invalid.")
                            : String(format: XText("服务器返回 %ld", "Server returned %ld"), status))
                }
                let version = result["version"] as? String ?? ""
                let bare = version.hasPrefix("v") ? String(version.dropFirst()) : version
                if let asset = result["macos_" + updateArchitecture] as? Profile,
                    let file = asset["file"] as? String, validUpdateFile(file, version: bare),
                    let sha = asset["sha256"] as? String,
                    sha.count == 64, sha.allSatisfy({ $0.isASCII && $0.isHexDigit })
                {
                    _state["file"] = file
                    _state["sha256"] = sha.lowercased()
                } else {
                    _state.removeObjects(forKeys: ["file", "sha256"])
                }
                showTag(version, notes: result["notes"] as? String ?? "")
            } catch {
                let offline = (error as? URLError)?.code == .notConnectedToInternet
                failure(
                    XText("无法检查更新", "Could not check for updates"),
                    detail: offline ? XText("当前设备未连接到互联网。", "The device is offline.") : error.localizedDescription)
            }
        }
    }
    private func checkReleasePage() async throws {
        let prefix = "/" + _repo + "/releases/tag/"
        guard let url = URL(string: "https://github.com/" + _repo + "/releases/latest") else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "HEAD"
        let (_, response) = try await _network.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 200, let page = response.url, page.scheme == "https", page.host?.lowercased() == "github.com",
            page.path.hasPrefix(prefix)
        {
            _state.removeObjects(forKeys: ["file", "sha256"])
            showTag(String(page.path.dropFirst(prefix.count)), notes: "")
        } else if status == 404 {
            failure(XText("未找到公开的稳定发布版", "No public stable release found"), detail: _repo)
        } else {
            failure(
                XText("无法检查更新", "Could not check for updates"),
                detail: XText(
                    "无法从 GitHub 发布页确认最新版本，请稍后重试。",
                    "Could not confirm the latest version from the GitHub release page. Try again later."))
        }
    }
}
