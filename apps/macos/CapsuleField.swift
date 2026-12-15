import AppKit

let settingsFieldHeight: CGFloat = 32

private final class CapsuleFieldCell: NSTextFieldCell {
    private var positioningEditor = false
    private func textFrame(_ rect: NSRect) -> NSRect {
        let height = min(rect.height, super.cellSize.height)
        return NSRect(
            x: rect.minX + 8, y: rect.midY - height / 2, width: max(0, rect.width - 16),
            height: height)
    }
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        super.drawingRect(forBounds: positioningEditor ? rect : textFrame(rect))
    }
    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        guard !stringValue.isEmpty, let font, let field = view as? NSTextField, field.currentEditor() == nil else {
            super.drawInterior(withFrame: frame, in: view)
            return
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingTail
        // AppKit's tall cell renderer uses a different baseline from its field editor.
        // Draw a single line in the same text container, including the editor's horizontal padding.
        (stringValue as NSString).draw(in: textFrame(frame).insetBy(dx: 2, dy: 0), withAttributes: [
            .font: font, .foregroundColor: textColor ?? .labelColor, .paragraphStyle: paragraph,
        ])
    }
    override func select(
        withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int
    ) {
        positioningEditor = true
        defer { positioningEditor = false }
        super.select(
            withFrame: textFrame(frame), in: view, editor: editor, delegate: delegate, start: start, length: length)
    }
    override func edit(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        positioningEditor = true
        defer { positioningEditor = false }
        super.edit(withFrame: textFrame(frame), in: view, editor: editor, delegate: delegate, event: event)
    }
}
@MainActor private func inputFill(_ focused: Bool) -> NSColor {
    focused ? .textBackgroundColor : NSColor.labelColor.withAlphaComponent(0.08)
}

final class XSTCapsuleField: NSTextField {
    var theme: WindowTheme? {
        didSet {
            textColor = theme?.foreground
            if let editor = currentEditor() as? NSTextView, let theme {
                editor.textColor = theme.foreground
                editor.insertionPointColor = theme.accent
            }
            needsDisplay = true
        }
    }
    override class var cellClass: AnyClass? {
        get { CapsuleFieldCell.self }
        set { super.cellClass = newValue }
    }
    static func field(withText text: String) -> XSTCapsuleField {
        let field = XSTCapsuleField(frame: .zero)
        field.isEditable = true
        field.isSelectable = true
        field.usesSingleLineMode = true
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.font = xInterfaceFont(13, .regular)
        field.focusRingType = .none
        field.stringValue = text
        return field
    }
    override func becomeFirstResponder() -> Bool {
        defer { needsDisplay = true }
        return super.becomeFirstResponder()
    }
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        if let theme {
            let focused = currentEditor() != nil
            let tint = focused ? theme.accent : theme.foreground
            tint.withAlphaComponent(focused ? 0.22 : 0.09).setFill()
        } else {
            inputFill(currentEditor() != nil).setFill()
        }
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        super.draw(dirtyRect)
    }
}
@MainActor func secureField(_ input: NSRect, _ caption: String, delegate: NSTextFieldDelegate? = nil) -> (NSBox, NSSecureTextField) {
    let well = NSBox(frame: input)
    well.boxType = .custom
    well.borderWidth = 0
    well.titlePosition = .noTitle
    well.cornerRadius = input.height / 2
    well.contentViewMargins = NSZeroSize
    well.fillColor = NSColor.labelColor.withAlphaComponent(0.09)
    let secret = NSSecureTextField()
    secret.isBordered = false
    secret.isBezeled = false
    secret.drawsBackground = false
    secret.focusRingType = .none
    secret.font = xInterfaceFont(13, NSFont.Weight.regular)
    secret.delegate = delegate
    secret.setAccessibilityLabel(caption)
    let h: CGFloat = secret.intrinsicContentSize.height
    secret.frame = NSMakeRect(10, (input.height - h) / 2, NSWidth(input) - 20, h)
    well.contentView?.addSubview(secret)
    return (well, secret)
}

final class CapsuleSearchField: NSSearchField {
    weak var well: NSBox?
    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result { well?.fillColor = inputFill(true) }
        return result
    }
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        well?.fillColor = inputFill(false)
    }
}
final class XSTSearchWell: NSBox {
    let field = CapsuleSearchField(frame: .zero)
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit != nil && convert(point, from: superview).x < field.frame.minX ? self : hit
    }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }
    required init?(coder: NSCoder) { nil }
    override init(frame: NSRect) {
        super.init(frame: frame)
        boxType = .custom
        titlePosition = .noTitle
        borderWidth = 0
        cornerRadius = frame.height / 2
        contentViewMargins = .zero
        fillColor = inputFill(false)
        field.well = self
        (field.cell as? NSSearchFieldCell)?.searchButtonCell = nil
        guard let contentView else { return }
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.setAccessibilityElement(false)
        contentView.addSubview(icon)
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.font = xInterfaceFont(13, .regular)
        field.focusRingType = .none
        field.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(field)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 9),
            icon.widthAnchor.constraint(equalToConstant: 14), icon.heightAnchor.constraint(equalToConstant: 14),
            icon.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            field.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            field.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }
}

final class XSTSelectionGlass: NSView {
    let material: NSView
    required init?(coder: NSCoder) { nil }
    override init(frame: NSRect) {
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.style = .clear
            glass.contentView = NSView()
            material = glass
        } else {
            let frost = NSVisualEffectView()
            frost.material = .headerView
            frost.blendingMode = .withinWindow
            material = frost
        }
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        setAccessibilityElement(false)
        addSubview(material)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        layer?.cornerRadius = size.height / 2
        material.frame = bounds.insetBy(dx: -1, dy: -1)
        if #available(macOS 26, *), let glass = material as? NSGlassEffectView {
            glass.cornerRadius = glass.frame.height / 2
        }
    }
    func applyInk(_ ink: NSColor, accent: NSColor, dark: Bool) {
        let settings = NSWorkspace.shared
        isHidden =
            settings.accessibilityDisplayShouldReduceTransparency || settings.accessibilityDisplayShouldIncreaseContrast
        if #available(macOS 26, *), let glass = material as? NSGlassEffectView {
            let tint = ink.blended(withFraction: 0.1, of: accent)?.withAlphaComponent(dark ? 0.022 : 0.055)
            if glass.tintColor != tint { glass.tintColor = tint }
            #if compiler(>=6.4)
            if #available(macOS 27, *) { glass.effectIsInteractive = !isHidden && xMotionEnabled() }
            #endif
        }
    }
}
