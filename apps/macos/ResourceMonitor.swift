import AppKit
import XstPlatform

struct ResourceSample: Decodable {
    struct Disk: Decodable {
        let path: String
        let total, free: Double
    }
    let name, system, arch, model: String
    let cores, uptime: Int
    let cpu, temperature: Double?
    let load, network, io: [Double]?
    let memory, available, swap, swap_free: Double
    var memoryUsage: Double? {
        guard memory > 0, (0...memory).contains(available) else { return nil }
        return (memory - available) / memory * 100
    }
    var cpuText: String {
        guard let cpu else { return "—" }
        if cpu == 0 { return "0%" }
        if cpu < 0.1 { return "<0.1%" }
        return String(format: cpu < 10 ? "%.1f%%" : "%.0f%%", cpu)
    }

    func systemLines(width: CGFloat) -> [String] {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let style: [NSAttributedString.Key: Any] = [.font: font]
        let text = NSAttributedString(string: system, attributes: style)
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        var start = 0
        var lines: [String] = []
        while start < text.length {
            var count = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
            if count == 0 { count = CTTypesetterSuggestClusterBreak(typesetter, start, Double(width)) }
            guard count > 0 else { break }
            if start == 0, count < text.length {
                let edition = (system as NSString).range(of: " (").location
                if edition < count { count = edition + 1 }
            }
            let line = (system as NSString).substring(with: NSRange(location: start, length: count))
            lines.append(line.trimmingCharacters(in: .whitespaces))
            start += count
        }
        // Keep the architecture with the last line if possible, without a dangling separator.
        if let last = lines.last, (last + "  ·  " + arch).size(withAttributes: style).width <= width {
            lines[lines.count - 1] = last + "  ·  " + arch
        } else {
            lines.append(arch)
        }
        return lines
    }
    let disks: [Disk]
    let addresses: [String]
}

private func bytes(_ value: Double) -> String {
    let units = ["B", "KB", "MB", "GB", "TB", "PB"]
    var n = max(0, value)
    var i = 0
    while n >= 1024 && i < units.count - 1 {
        n /= 1024
        i += 1
    }
    return String(format: n >= 100 || n == n.rounded() ? "%.0f " : "%.1f ", n) + units[i]
}

@MainActor private final class Metrics {
    private var baseHeight: CGFloat = 0
    private var lines = [String]()
    private var headerWidth: CGFloat = 0
    private var headerExtra: CGFloat { CGFloat(max(0, lines.count - 1)) * 18 }
    var height: CGFloat { baseHeight + headerExtra }

    func fitHeader(_ width: CGFloat) {
        guard let sample, width > 32, width != headerWidth else { return }
        headerWidth = width
        lines = sample.systemLines(width: width - 32)
    }
    var summary = ""
    var message = ""
    var sample: ResourceSample?
    private struct Point {
        let time: TimeInterval
        let cpu, down, up: Double?
    }
    private var history: [Point] = []

    func update(_ value: ResourceSample?, message: String = "") {
        self.message = message
        if sample?.system != value?.system || sample?.arch != value?.arch {
            headerWidth = 0
            lines.removeAll()
        }
        sample = value
        if let value {
            let now = ProcessInfo.processInfo.systemUptime
            history.removeAll { now - $0.time > 60 }
            history.append(Point(time: now, cpu: value.cpu, down: value.network?.first, up: value.network?.last))
            let extra =
                max(0, value.disks.count - 1) * 40 + max(0, value.addresses.count - 1) * 18
                + (value.load == nil ? 0 : 33)
            baseHeight = CGFloat(366 + extra)
            summary = [
                value.name, value.system, value.arch, "CPU " + value.cpuText,
                XText("内存", "Memory") + percent(value.memoryUsage) + " " + bytes(value.memory - value.available),
                XText("磁盘", "Disk") + (value.disks.first.map { bytes($0.total - $0.free) } ?? "—"),
                XText("下载", "Download") + rate(value.network, 0), XText("上传", "Upload") + rate(value.network, 1),
            ].joined(separator: ", ")
        } else {
            history.removeAll()
            baseHeight = 80
            summary = message
        }
    }

    private func percent(_ n: Double?) -> String { n.map { String(format: "%.0f%%", $0) } ?? "—" }
    private func rate(_ pair: [Double]?, _ i: Int) -> String {
        guard let pair, pair.indices.contains(i) else { return "—" }
        return bytes(pair[i]) + "/s"
    }

    // Keep static labels and tracks intact across samples. Clip before allocating layers for long mount lists.
    let viewport = CALayer()
    // Vector glyphs avoid a separate Retina backing bitmap for each label. Keep
    // a text layer only for color fonts (e.g. emoji in a volume or host name).
    private final class Label: CAShapeLayer {
        var fallback: CATextLayer?
        var text: String?
        var font: NSFont?
        var width: CGFloat = 0
    }
    private var labels = [Label]()
    private var shapes = [CAShapeLayer]()
    func render(theme: WindowTheme, scale: CGFloat) {
        let bounds = viewport.bounds
        var labelIndex = 0
        var shapeIndex = 0
        defer {
            for layer in labels.dropFirst(labelIndex) { layer.isHidden = true }
            for layer in shapes.dropFirst(shapeIndex) { layer.isHidden = true }
        }
        @MainActor func shape(_ path: CGPath, fill: NSColor? = nil, stroke: NSColor? = nil) {
            if shapeIndex == shapes.count {
                let layer = CAShapeLayer()
                layer.lineWidth = 1.6
                layer.lineJoin = .round
                viewport.addSublayer(layer)
                shapes.append(layer)
            }
            let layer = shapes[shapeIndex]
            shapeIndex += 1
            layer.isHidden = false
            layer.frame = CGRect(origin: .zero, size: bounds.size)
            layer.contentsScale = scale
            layer.path = path
            layer.fillColor = fill?.cgColor
            layer.strokeColor = stroke?.cgColor
        }
        let ink = theme.foreground
        let muted = ink.withAlphaComponent(0.76)
        let accent = theme.dark ? theme.accent : theme.accent.blended(withFraction: 0.35, of: ink) ?? ink
        let teal =
            theme.dark
            ? NSColor(red: 0.38, green: 0.84, blue: 0.76, alpha: 1)
            : NSColor(red: 0.02, green: 0.46, blue: 0.42, alpha: 1)
        let width = bounds.width - 32
        @MainActor func text(
            _ string: String, _ y: CGFloat, _ size: CGFloat = 12, _ color: NSColor? = nil,
            right: Bool = false, bold: Bool = false, offset: CGFloat = 0, span: CGFloat? = nil
        ) {
            guard y + size + 6 > bounds.minY && y < bounds.maxY else { return }
            if labelIndex == labels.count {
                let layer = Label()
                viewport.addSublayer(layer)
                labels.append(layer)
            }
            let layer = labels[labelIndex]
            labelIndex += 1
            layer.isHidden = false
            let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: bold ? .semibold : .regular)
            let maximum = span ?? width
            let fontChanged = layer.font != font
            if layer.text != string || fontChanged || layer.width != maximum {
                let style: [NSAttributedString.Key: Any] = [.font: font]
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: style))
                let length = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                var fitted = line
                if length > maximum {
                    let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: style))
                    if let truncated = CTLineCreateTruncatedLine(line, Double(maximum), .end, ellipsis) {
                        fitted = truncated
                    }
                }
                let path = CGMutablePath()
                var colorFont = false
                for run in CTLineGetGlyphRuns(fitted) as! [CTRun] {
                    let typeface = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
                    if CTFontGetSymbolicTraits(typeface).contains(.traitColorGlyphs) {
                        colorFont = true
                        break
                    }
                    let count = CTRunGetGlyphCount(run)
                    var glyphs = [CGGlyph](repeating: 0, count: count)
                    var positions = [CGPoint](repeating: .zero, count: count)
                    CTRunGetGlyphs(run, CFRange(), &glyphs)
                    CTRunGetPositions(run, CFRange(), &positions)
                    for i in glyphs.indices {
                        if let glyph = CTFontCreatePathForGlyph(typeface, glyphs[i], nil) {
                            path.addPath(
                                glyph,
                                transform: CGAffineTransform(
                                    a: 1, b: 0, c: 0, d: -1, tx: positions[i].x,
                                    ty: ceil(font.ascender) + 1 - positions[i].y))
                        }
                    }
                }
                layer.width = maximum
                layer.fallback?.removeFromSuperlayer()
                layer.fallback = nil
                layer.path = colorFont ? nil : path
                if colorFont {
                    let label = CATextLayer()
                    label.font = font
                    label.fontSize = size
                    label.string = string
                    label.truncationMode = .end
                    layer.addSublayer(label)
                    layer.fallback = label
                }
                layer.bounds.size = CGSize(width: ceil(min(maximum, length)), height: size + 8)
                layer.text = string
                layer.font = font
            }
            layer.contentsScale = scale
            let fill = (color ?? ink).cgColor
            if layer.fillColor != fill { layer.fillColor = fill }
            if let fallback = layer.fallback {
                fallback.frame = layer.bounds
                fallback.contentsScale = scale
                fallback.foregroundColor = fill
            }
            layer.frame.origin = CGPoint(x: 16 + offset + (right ? maximum - layer.bounds.width : 0), y: y)
        }
        @MainActor func graph(
            _ y: CGFloat, _ height: CGFloat, _ color: NSColor, _ maxValue: Double,
            _ value: @Sendable (Point) -> Double?
        ) {
            guard let now = history.last?.time, y + height >= bounds.minY, y <= bounds.maxY else { return }
            let span = max(4, now - (history.first(where: { value($0) != nil })?.time ?? now))
            let points = history.compactMap { item -> NSPoint? in
                guard let n = value(item) else { return nil }
                return NSPoint(
                    x: 16 + width * (1 - (now - item.time) / span),
                    y: y + height * (1 - min(1, max(0, n / maxValue))))
            }
            guard let first = points.first, let last = points.last else { return }
            let line = CGMutablePath()
            line.move(to: first)
            for point in points.dropFirst() { line.addLine(to: point) }
            if let stroke = line.copy() { shape(stroke, stroke: color) }
            line.addLine(to: CGPoint(x: last.x, y: y + height))
            line.addLine(to: CGPoint(x: first.x, y: y + height))
            line.closeSubpath()
            shape(line, fill: color.withAlphaComponent(0.12))
            shape(CGPath(ellipseIn: NSMakeRect(last.x - 2, last.y - 2, 4, 4), transform: nil), fill: color)
        }
        @MainActor func meter(_ title: String, _ y: CGFloat, _ total: Double, _ free: Double, _ color: NSColor) {
            guard y + 30 >= bounds.minY, y <= bounds.maxY else { return }
            let used = max(0, total - free)
            let ratio = total > 0 ? used / total : 0
            text(title, y, 13, bold: true, span: width * 0.46)
            text(bytes(used) + " / " + bytes(total), y + 1, 12, muted, right: true)
            for (part, fill) in [(1.0, ink.withAlphaComponent(0.10)), (ratio, ratio >= 0.9 ? .systemOrange : color)] {
                shape(
                    CGPath(
                        roundedRect: NSMakeRect(16, y + 23, width * part, 5), cornerWidth: 2.5, cornerHeight: 2.5,
                        transform: nil), fill: fill)
            }
        }
        guard let s = sample else {
            text(message, 12, 12, muted)
            return
        }
        let minutes = s.uptime / 60
        let uptime = String(format: "%dd %02dh %02dm", minutes / 1440, minutes / 60 % 24, minutes % 60)
        for (index, line) in lines.enumerated() { text(line, CGFloat(index) * 18, 12, muted) }
        let extra = headerExtra
        let uptimeWidth = ceil(uptime.size(withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        ]).width)
        text(s.name, extra + 19, 11, muted, span: width - uptimeWidth - 8)
        text(uptime, extra + 19, 11, muted, right: true)
        text("CPU", extra + 50, 13, bold: true)
        text(s.model, extra + 51, 11, muted, offset: 37, span: width - 104)
        text(s.cpuText, extra + 47, 16, accent, right: true, bold: true)
        let peakCPU = history.compactMap(\.cpu).max() ?? 0
        let ceiling = [1, 5, 10, 25, 50, 100].first { Double($0) >= peakCPU } ?? 100
        graph(extra + 76, 34, accent, Double(ceiling)) { $0.cpu }
        let temp = s.temperature.map { String(format: "%.0f °C", $0) } ?? "— °C"
        let now = history.last?.time ?? 0
        let elapsed = Int((now - (history.first(where: { $0.cpu != nil })?.time ?? now)).rounded())
        let range = elapsed == 0 ? XText("正在采样", "Sampling") : "0–\(ceiling)%  ·  " + XText("\(elapsed) 秒", "\(elapsed)s")
        text(String(s.cores) + XText(" 核", " cores") + XText("  ·  最高 ", "  ·  Max ") + temp,
             extra + 115, 11, muted, span: width - 92)
        text(range, extra + 115, 11, muted, right: true)
        let usage = percent(s.memoryUsage)
        meter(XText("内存", "Memory") + "  " + usage, extra + 146, s.memory, s.available, teal)
        text("Swap   " + bytes(s.swap - s.swap_free) + " / " + bytes(s.swap), extra + 181, 11, muted)
        var y: CGFloat = extra + 203
        if let disk = s.disks.first {
            meter(XText("磁盘", "Disk") + "  " + disk.path, y, disk.total, disk.free, accent)
            text(XText("读 ", "R ") + rate(s.io, 0) + XText("    写 ", "    W ") + rate(s.io, 1), y + 35, 11, muted)
            text(percent(100 * (disk.total - disk.free) / disk.total), y + 35, 11, muted, right: true)
        } else {
            text(XText("磁盘不可用", "Disk unavailable"), y, 12, muted)
        }
        y += 61
        text(XText("网络", "Network"), y, 13, bold: true)
        text(s.addresses.first ?? "", y + 1, 11, muted, right: true, offset: 62, span: width - 62)
        text("↓  " + rate(s.network, 0), y + 23, 12, teal, bold: true)
        text("↑  " + rate(s.network, 1), y + 23, 12, accent, right: true, bold: true)
        let peak = max(1024, history.map { max($0.up ?? 0, $0.down ?? 0) }.max() ?? 0)
        graph(y + 47, 34, teal, peak) { $0.down }
        graph(y + 47, 34, accent, peak) { $0.up }
        y += 88
        for address in s.addresses.dropFirst() {
            text(address, y, 11, muted)
            y += 18
        }
        if let load = s.load {
            text(XText("负载", "Load") + "  1 / 5 / 15m", y + 5, 11, muted)
            text(load.map { String(format: "%.2f", $0) }.joined(separator: "   "), y + 5, 11, right: true)
            y += 33
        }
        for disk in s.disks.dropFirst() {
            meter((disk.path as NSString).lastPathComponent, y, disk.total, disk.free, accent)
            y += 40
        }

    }
}

// Pin a particular login, not its pane. A new SSH process in the same shell is a new target.
@MainActor protocol MonitorHost: AnyObject {
    var monitorName: String { get }
    var monitorLabel: String { get }
    var monitorReady: Bool { get }
    func openMonitor(interactive: Bool) -> OpaquePointer?
}

extension Session: MonitorHost {
    var monitorName: String { remoteHost?["name"] as? String ?? "SSH" }
    var monitorLabel: String { monitorName + " · " + sshDestination(remoteHost ?? [:]) }
    var monitorReady: Bool { controlPath.map { FileManager.default.fileExists(atPath: $0) } ?? false }
    func openMonitor(interactive: Bool) -> OpaquePointer? {
        guard let profile = remoteHost, let controlPath else { return nil }
        return xst_monitor_open(
            sshDestination(profile), UInt16(clamping: profile["port"] as? Int ?? 0), nil, controlPath, nil, nil)
    }
}

extension CommandLogin: MonitorHost {
    var monitorName: String { port == 0 ? destination : destination + " · " + String(port) }
    var monitorLabel: String { "SSH · " + monitorName }
    var monitorReady: Bool { true }
    func openMonitor(interactive: Bool) -> OpaquePointer? {
        xst_monitor_open_login(pointer, directory, interactive)
    }
}

extension Terminal {
    var monitorHost: MonitorHost? {
        if session.remoteHost != nil { return session }
        return commandLogin
    }
}

final class ResourceMonitor: DockPanel {
    private let metrics = Metrics()
    private var offset: CGFloat = 0
    private var overflow: CGFloat { max(0, metrics.height + 84 - bounds.height) }
    private func display(_ sample: ResourceSample?, message: String = "") {
        metrics.update(sample, message: message)
        metrics.fitHeader(bounds.width)
        selectorButton.setAccessibilityHelp(metrics.summary)
        toolTip = sample?.disks.map { $0.path + "  " + bytes($0.total - $0.free) + " / " + bytes($0.total) }.joined(
            separator: "\n")
        offset = min(offset, overflow)
        needsDisplay = true
    }
    override func scrollWheel(with event: NSEvent) {
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 18
        offset = min(overflow, max(0, offset - event.scrollingDeltaY * scale))
        needsDisplay = true
    }
    private let selectorButton = NSButton()
    private let hostIcon = NSImageView()
    private let chevron = NSImageView()
    private let selectorFill = CALayer()
    private let thumb = CALayer()
    private(set) var handle: OpaquePointer?
    private var deadline = Date()
    private var samplingReady: Bool?
    private var pinned = false
    private var selected: MonitorHost?
    var sample: ResourceSample? { metrics.sample }
    override init(owner: Workspace, config: Config) {
        super.init(owner: owner, config: config)
        metrics.viewport.masksToBounds = true
        selectorFill.cornerRadius = 16
        thumb.cornerRadius = 1.5
        for item in [metrics.viewport, selectorFill, thumb] { layer?.insertSublayer(item, at: 0) }
        addSubview(hostIcon)
        addSubview(chevron)
        selectorButton.target = self
        selectorButton.action = #selector(choose)
        selectorButton.isBordered = false
        selectorButton.focusRingType = .none
        selectorButton.font = xInterfaceFont(13, .semibold)
        selectorButton.alignment = .left
        selectorButton.cell?.lineBreakMode = .byTruncatingTail
        addSubview(selectorButton)
        apply(config)
    }
    required init?(coder: NSCoder) { nil }
    override func syncControls() {
        super.syncControls()
        icon(
            action, pinned ? "pin.fill" : "pin",
            pinned ? XText("跟随当前分屏", "Follow active pane") : XText("固定主机", "Pin host"), pinned)
        let name = selected?.monitorName ?? XText("本机", "Local")
        selectorButton.attributedTitle = NSAttributedString(
            string: name, attributes: [.font: xInterfaceFont(13, .semibold), .foregroundColor: theme.foreground])
        hostIcon.image = NSImage(
            systemSymbolName: selected == nil ? "desktopcomputer" : "server.rack", accessibilityDescription: nil)
        chevron.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        hostIcon.contentTintColor = theme.foreground
        chevron.contentTintColor = theme.foreground
        selectorButton.toolTip = XText("选择监控主机", "Select host") + " · " + name
        selectorButton.setAccessibilityLabel(selectorButton.toolTip)
        needsDisplay = true
    }
    override func layout() {
        super.layout()
        let w = bounds.width
        metrics.fitHeader(w)
        hostIcon.frame = NSMakeRect(20, 49, 16, 16)
        chevron.frame = NSMakeRect(w - 36, 49, 16, 16)
        selectorButton.frame = NSMakeRect(42, 42, w - 78, 30)
        offset = min(offset, overflow)
        needsDisplay = true
    }
    override func updateLayer() {
        super.updateLayer()
        let ink = theme.foreground
        let focused = window?.firstResponder == selectorButton || selectorButton.isHighlighted
        selectorFill.backgroundColor = (focused ? theme.accent : ink).withAlphaComponent(focused ? 0.2 : 0.08).cgColor
        selectorFill.frame = convertToLayer(NSMakeRect(10, 41, bounds.width - 20, 32))
        let rect = NSMakeRect(0, 82, bounds.width, max(0, bounds.height - 84))
        thumb.isHidden = overflow <= 0
        if overflow > 0 {
            let h = max(16, rect.height * rect.height / metrics.height)
            let y = rect.minY + offset / overflow * (rect.height - h)
            thumb.backgroundColor = ink.withAlphaComponent(0.23).cgColor
            thumb.frame = convertToLayer(NSMakeRect(bounds.width - 6, y, 3, h))
        }
        metrics.viewport.frame = convertToLayer(rect)
        metrics.viewport.bounds.origin = CGPoint(x: 0, y: offset)
        metrics.render(theme: theme, scale: window?.backingScaleFactor ?? 2)
    }
    override func primary() {
        pinned.toggle()
        refresh()
        syncControls()
    }
    @objc private func choose() {
        let menu = NSMenu()
        xStyleMenu(menu)
        let sessions = owner?.monitorSessions ?? []
        let labels =
            [XText("跟随当前分屏", "Follow active pane"), XText("本机", "Local")]
            + sessions.map(\.monitorLabel)
        for (i, label) in labels.enumerated() {
            let item = menu.command(label, #selector(selectHost(_:)), target: self)
            item.tag = i
            if i > 1 { item.representedObject = sessions[i - 2] }
            if !pinned ? i == 0 : (i == 1 && selected == nil || i > 1 && selected === sessions[i - 2]) {
                item.state = .on
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 12, y: 74), in: self)
    }
    @objc func selectHost(_ item: NSMenuItem) {
        let host = item.representedObject as? MonitorHost
        if handle == nil || (item.tag != 0 && selected !== host) { stopSampling() }
        pinned = item.tag != 0
        if pinned { selected = host }
        syncControls()
        refresh(interactive: host is CommandLogin)
    }
    private func stopSampling() {
        xst_monitor_close(handle)
        handle = nil
        samplingReady = nil
    }
    override func pause() {
        super.pause()
        stopSampling()
    }
    override func refresh() { refresh(interactive: false) }
    private func refresh(interactive: Bool) {
        guard !isHidden, let owner, let win = window, win.isVisible, !win.isMiniaturized,
            win.occlusionState.contains(.visible)
        else {
            if samplingReady != nil { stopSampling() }
            return
        }
        if pinned, let selected, !owner.monitorSessions.contains(where: { $0 === selected }) { pinned = false }
        let target = pinned ? selected : owner.monitorSession
        let ready = target?.monitorReady ?? true
        if selected !== target || samplingReady != ready {
            stopSampling()
            samplingReady = ready
            selected = target
            syncControls()
            offset = 0
            display(nil, message: ready ? XText("正在采集…", "Sampling…") : XText("等待 SSH 登录…", "Waiting for SSH login…"))
            guard ready else { return }
            if let target {
                handle = target.openMonitor(interactive: interactive)
            } else {
                handle = xst_monitor_open(nil, 0, nil, nil, nil, nil)
            }
            // Allow time for an explicit password prompt before the first sample.
            deadline = Date().addingTimeInterval(interactive ? 90 : 15)
        }
        if let handle, let raw = xst_monitor_read(handle) {
            if let value = try? JSONDecoder().decode(ResourceSample.self, from: Data(bytes: raw, count: strlen(raw))) {
                let first = sample == nil
                display(value)
                if first { xRevealContent(self, 0.12) }
                deadline = Date().addingTimeInterval(15)
                return
            }
            xst_monitor_close(handle)
            self.handle = nil
        }
        if ready && (handle == nil || deadline.timeIntervalSinceNow < 0) {
            xst_monitor_close(handle)
            handle = nil
            let message = XText("采集失败，请重新选择主机", "Unavailable. Reselect host.")
            if metrics.sample != nil || metrics.message != message { display(nil, message: message) }
        }
    }
}
