import AppKit
import ImageIO
import XstPlatform

@MainActor private var english = false
@MainActor @discardableResult func xSetLanguage(_ code: String?) -> Bool {
    let old = english
    english = code == "en"
    return old != english
}
@MainActor func XText(_ zh: String, _ en: String) -> String { english ? en : zh }
func xAppVersion() -> String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev" }

@MainActor func xAppIcon(_ style: String?, _ side: CGFloat) -> NSImage? {
    let name = style == "classic" ? "DockPrompt" : "DockCursorCat"
    guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
    let image = NSImage(byReferencing: url)
    image.size = NSSize(width: side, height: side)
    image.cacheMode = .never
    return image
}
@MainActor func xMenuIcon(_ style: String?) -> NSImage? {
    let image = Bundle.main.image(forResource: style == "classic" ? "MenuPromptTemplate" : "MenuCursorCatTemplate")
    image?.size = NSSize(width: 18, height: 18)
    image?.isTemplate = true
    return image
}
@MainActor func xOpenProjectRepository() {
    if let url = URL(string: "https://github.com/xiongxianzhu/xst") { NSWorkspace.shared.open(url) }
}
@MainActor func xInterfaceFont(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
    let face =
        weight >= .semibold ? "PingFangSC-Semibold" : weight >= .medium ? "PingFangSC-Medium" : "PingFangSC-Regular"
    return NSFont(name: face, size: size) ?? .systemFont(ofSize: size, weight: weight)
}
@MainActor func xStyleMenu(_ menu: NSMenu) {
    menu.font = xInterfaceFont(NSFont.menuFont(ofSize: 0).pointSize, .regular)
}
@MainActor func xMotionEnabled() -> Bool {
    let workspace = NSWorkspace.shared
    return !workspace.accessibilityDisplayShouldReduceMotion && !workspace.accessibilityDisplayShouldIncreaseContrast
}
@MainActor func xRevealContent(_ view: NSView, _ duration: TimeInterval) {
    view.layer?.removeAnimation(forKey: "xst.reveal")
    guard xMotionEnabled() else { return }
    view.wantsLayer = true
    guard let layer = view.layer else { return }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = layer.opacity * 0.74
    fade.toValue = layer.opacity
    fade.duration = duration
    fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0.2, 1)
    layer.add(fade, forKey: "xst.reveal")
}

// Rasterize only the closing view, never the screen. The worker produces one
// bounded frame at a time. A newer close cancels the old one immediately.
@MainActor enum CloseDust {
    private static var playback: Task<Void, Never>?
    private static weak var active: CALayer?
    // The original glass stays in the window. Only particles that have
    // separated from it are rasterized. All masks follow the same frame clock.
    private static var wipes: [CAGradientLayer] = []
    private static func advance(_ progress: Float) {
        let center = (Double(progress) * 1.052 - 0.092) / 0.58
        let edges = [max(0, min(1, center - 0.12)), max(0, min(1, center + 0.12))]
        for wipe in wipes { wipe.locations = edges.map { NSNumber(value: $0) } }
    }
    private static var onFinish: (() -> Void)?

    private struct Source: Sendable {
        let pixels: Data
        let width, height, pad: Int
        let fragmentsOnly: Bool

        static let format = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        func frame(_ progress: Float) -> CGImage? {
            let w = width + 2 * pad, h = height + pad
            // Give Core Graphics ownership of the frame. No Data-to-CFData copy,
            // and the buffer is released as soon as the compositor drops it.
            let bytes = w * h * 4
            guard let output = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
                output != MAP_FAILED else { return nil }
            guard let provider = CGDataProvider(dataInfo: nil, data: output, size: bytes,
                releaseData: { _, data, size in munmap(UnsafeMutableRawPointer(mutating: data), size) })
            else { munmap(output, bytes); return nil }
            pixels.withUnsafeBytes { src in
                xst_dissolve(src.bindMemory(to: UInt32.self).baseAddress,
                             output.assumingMemoryBound(to: UInt32.self),
                             Int32(width), Int32(height), Int32(pad), progress, fragmentsOnly)
            }
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: Self.format,
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }

    static func stop() {
        playback?.cancel()
        playback = nil
        active?.removeFromSuperlayer()
        active?.contents = nil
        active = nil
        wipes.removeAll()
        let finish = onFinish
        onFinish = nil
        finish?()
    }

    @discardableResult static func play(_ view: NSView, config: Config?, host: NSWindow? = nil,
                                        glass: [CALayer] = [], restore: CALayer? = nil,
                                        completion: (() -> Void)? = nil) -> Bool {
        guard config?.values["closeParticles"] as? Bool != false, xMotionEnabled(),
            !ProcessInfo.processInfo.isLowPowerModeEnabled, let window = view.window, window.isVisible,
            let source = view.layer, let canvas = (host ?? window).contentView, let layer = canvas.layer
        else { return false }
        let visible = view.visibleRect
        let area = window.convertToScreen(view.convert(visible, to: nil))
        guard area.width > 8, area.height > 8, let target = canvas.window else { return false }
        let rect = canvas.convertToLayer(canvas.convert(target.convertFromScreen(area), from: nil))
        // Include the drift margins in the budget, even for a very wide tab.
        let spread = min(58, max(24, rect.height * 0.38))
        let areaWithDrift = (rect.width + 2 * spread) * (rect.height + spread)
        let budget = glass.isEmpty ? 128_000.0 : 96_000.0
        let scale = min(window.backingScaleFactor, sqrt(budget / areaWithDrift))
        let w = Int(rect.width * scale), h = Int(rect.height * scale)
        let pad = Int(spread * scale)
        guard w > 0, h > 0, pad > 0 else { return false }
        var pixels = Data(count: w * h * 4)
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: Source.format.rawValue) else { return false }
            context.scaleBy(x: scale, y: scale)
            let bounds = CGRect(origin: .zero, size: visible.size)
            let radius = min(source.cornerRadius > 0 ? source.cornerRadius : 16, bounds.height * 0.5)
            context.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
            let crop = view.convertToLayer(visible)
            if view.isFlipped {
                context.translateBy(x: 0, y: visible.height)
                context.scaleBy(x: 1, y: -1)
            }
            context.translateBy(x: -crop.minX, y: -crop.minY)
            source.render(in: context)
            return true
        }
        guard ok else { return false }
        stop()
        let cloud = CALayer()
        cloud.name = "xst.closeDust"
        cloud.zPosition = 1000
        let margin = CGFloat(pad) / scale
        cloud.frame = NSMakeRect(rect.minX - margin, rect.minY - (canvas.isFlipped ? margin : 0),
                                 rect.width + 2 * margin, rect.height + margin)
        cloud.magnificationFilter = .nearest
        active = cloud
        let bitmap = Source(pixels: pixels, width: w, height: h, pad: pad, fragmentsOnly: !glass.isEmpty)
        if glass.isEmpty { cloud.contents = bitmap.frame(0) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.addSublayer(cloud)
        let masks = (glass + [restore].compactMap { $0 }).map { surface in
            let mask = CAGradientLayer()
            // The wipe varies only horizontally. Stretch a single scanline.
            mask.anchorPoint = .zero
            mask.position = surface.bounds.origin
            mask.bounds = CGRect(x: 0, y: 0, width: 256, height: 1)
            mask.setAffineTransform(CGAffineTransform(scaleX: surface.bounds.width / 256, y: surface.bounds.height))
            mask.startPoint = CGPoint(x: 0, y: 0.5)
            mask.endPoint = CGPoint(x: 1, y: 0.5)
            let clear = NSColor.clear.cgColor, opaque = NSColor.white.cgColor
            mask.colors = surface === restore ? [opaque, clear] : [clear, opaque]
            let old = surface.mask
            surface.mask = mask
            wipes.append(mask)
            return (surface, old)
        }
        advance(0)
        CATransaction.commit()
        onFinish = {
            completion?()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (surface, previous) in masks { surface.mask = previous }
            restore?.removeFromSuperlayer()
            CATransaction.commit()
        }
        playback = Task.detached(priority: .userInitiated) {
            let start = CACurrentMediaTime()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(bitmap.fragmentsOnly ? 16 : 25))
                guard !Task.isCancelled else { return }
                let progress = Float((CACurrentMediaTime() - start) / 0.54)
                guard progress < 1, let frame = bitmap.frame(progress) else { break }
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    advance(progress)
                    active?.contents = frame
                    CATransaction.commit()
                }
            }
            await MainActor.run {
                if !Task.isCancelled { stop() }
            }
        }
        return true
    }
}

@MainActor final class Wallpaper {
    private var path = ""
    private var modified: Date?
    private var generation = 0
    private let loader = DispatchQueue(label: "xst.wallpaper", qos: .utility)
    private(set) var image: NSImage?
    private(set) var unavailable = false

    func loadPath(_ value: String?, pixelLimit: Int, changed: @escaping @MainActor () -> Void) {
        let path = ((value ?? "") as NSString).expandingTildeInPath
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        guard self.path != path || self.modified != modified else { return }
        self.path = path
        self.modified = modified
        generation += 1
        image = nil
        unavailable = false
        changed()
        guard !path.isEmpty else { return }
        loader.async { [weak self, generation] in
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: pixelLimit,
            ]
            let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)
            let thumb = source.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.generation else { return }
                unavailable = thumb == nil
                image = thumb.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
                changed()
            }
        }
    }

    func draw(in rect: NSRect, fraction: CGFloat, operation: NSCompositingOperation) {
        guard let image, fraction > 0, !rect.isEmpty else { return }
        let size = image.size
        let scale = max(rect.width / size.width, rect.height / size.height)
        let source = NSRect(origin: .zero, size: size).insetBy(
            dx: (size.width - rect.width / scale) / 2, dy: (size.height - rect.height / scale) / 2)
        image.draw(in: rect, from: source, operation: operation, fraction: fraction, respectFlipped: true, hints: nil)
    }
}
