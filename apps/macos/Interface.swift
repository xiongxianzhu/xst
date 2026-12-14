import AppKit
import ImageIO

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
