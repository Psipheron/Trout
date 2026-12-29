import AppKit

// MARK: - Button

final class ButtonView: NSView {
    enum Style {
        case primary
        case secondary
        case soft
        case danger
        case ghost
        case success
        case softDanger
    }

    var onClick: (() -> Void)?
    var isEnabled: Bool = true {
        didSet { updateAppearance() }
    }

    private let title: String
    private let style: Style
    private let label: NSTextField
    private let iconView: NSImageView?
    private let hPad: CGFloat
    private let vPad: CGFloat
    private let iconSize: CGFloat
    private var hovering = false
    private var tracking: NSTrackingArea?
    private let gradient = CAGradientLayer()

    init(title: String, icon: String? = nil, style: Style = .secondary, onClick: (() -> Void)? = nil) {
        self.title = title
        self.style = style
        self.onClick = onClick
        let (font, _, _, _, h, v) = Self.spec(style)
        self.hPad = h
        self.vPad = v
        self.iconSize = 12
        self.label = makeLabel(title, font: font, color: Theme.text)
        self.label.alignment = .center
        self.label.lineBreakMode = .byClipping
        if let icon {
            self.iconView = makeSymbolView(icon, size: 11.5, weight: .semibold, color: Theme.text)
        } else {
            self.iconView = nil
        }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerCurve = .continuous
        addSubview(label)
        if let iconView { addSubview(iconView) }
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func spec(_ style: Style) -> (NSFont, NSColor, NSColor, NSColor?, CGFloat, CGFloat) {
        switch style {
        case .primary:
            return (Theme.font(12.5, .semibold), .white, Theme.accent, nil, 14, 8)
        case .secondary:
            return (Theme.font(12, .medium), Theme.textSecondary, Theme.surface, Theme.border, 11, 6.5)
        case .soft:
            return (Theme.font(12, .semibold), Theme.accent, Theme.accentSoft, Theme.accent.withAlphaComponent(0.12), 11, 6.5)
        case .danger:
            return (Theme.font(12, .medium), Theme.danger, Theme.surface, Theme.border, 11, 6.5)
        case .softDanger:
            return (Theme.font(12, .semibold), Theme.danger, Theme.dangerSoft, Theme.danger.withAlphaComponent(0.14), 11, 6.5)
        case .success:
            return (Theme.font(12, .semibold), Theme.success, Theme.successSoft, Theme.success.withAlphaComponent(0.16), 11, 6.5)
        case .ghost:
            return (Theme.font(11.5, .medium), Theme.textMuted, .clear, nil, 9, 6)
        }
    }

    override var intrinsicContentSize: NSSize {
        let labelSize = labelTextSize(label)
        let iconW: CGFloat = iconView == nil ? 0 : iconSize + 5
        let width = hPad * 2 + iconW + labelSize.width
        let height = vPad * 2 + max(labelSize.height, iconView == nil ? 0 : 14)
        return NSSize(width: ceil(width), height: ceil(height))
    }

    override func layout() {
        super.layout()
        gradient.frame = bounds
        let labelSize = labelTextSize(label)
        let iconW: CGFloat = iconView == nil ? 0 : iconSize + 5
        let totalW = iconW + labelSize.width
        var x = (bounds.width - totalW) / 2
        let h = max(labelSize.height, iconView == nil ? 0 : 14)
        let y = (bounds.height - h) / 2
        if let iconView {
            let iy = (bounds.height - iconSize) / 2
            iconView.frame = NSRect(x: x, y: iy, width: iconSize, height: iconSize)
            x += iconW
        }
        label.frame = NSRect(x: x, y: y, width: ceil(labelSize.width), height: ceil(labelSize.height))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        alphaValue = 0.72
    }

    override func mouseUp(with event: NSEvent) {
        alphaValue = 1
        guard isEnabled else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: isEnabled ? .pointingHand : .arrow)
    }

    private func updateAppearance() {
        let (_, textColor, bg, border, _, _) = Self.spec(style)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        if style == .primary {
            layer?.backgroundColor = NSColor.clear.cgColor
            gradient.colors = [Theme.accent.cgColor, Theme.accentMid.cgColor, Theme.accentDeep.cgColor]
            gradient.locations = [0, 0.55, 1]
            gradient.startPoint = CGPoint(x: 0, y: 1)
            gradient.endPoint = CGPoint(x: 1, y: 0)
            gradient.cornerRadius = 8
            gradient.cornerCurve = .continuous
            if gradient.superlayer == nil {
                layer?.insertSublayer(gradient, at: 0)
            }
        } else {
            gradient.removeFromSuperlayer()
            layer?.backgroundColor = bg.cgColor
        }
        layer?.borderColor = border?.cgColor
        layer?.borderWidth = border == nil ? 0 : 1
        if style == .primary {
            layer?.shadowColor = Theme.accent.cgColor
            layer?.shadowOpacity = hovering ? 0.34 : 0.24
            layer?.shadowRadius = hovering ? 10 : 7
            layer?.shadowOffset = CGSize(width: 0, height: -3)
        }
        if hovering && isEnabled {
            alphaValue = 0.9
        } else {
            alphaValue = isEnabled ? 1 : 0.45
        }
        label.textColor = textColor
        label.font = Self.spec(style).0
        iconView?.contentTintColor = textColor
        needsLayout = true
    }

    func setTitle(_ newTitle: String) {
        label.stringValue = newTitle
        invalidateIntrinsicContentSize()
        needsLayout = true
    }
}

// MARK: - Icon button

final class IconButtonView: NSView {
    var onClick: (() -> Void)?
    private let symbolName: String
    private let tint: NSColor
    private let active: Bool
    private let iconView: NSImageView
    private var hovering = false
    private var tracking: NSTrackingArea?
    private let side: CGFloat

    init(symbol: String, side: CGFloat = 30, tint: NSColor = Theme.textSecondary,
         active: Bool = false, help: String = "", onClick: (() -> Void)? = nil) {
        self.symbolName = symbol
        self.tint = tint
        self.active = active
        self.side = side
        self.onClick = onClick
        self.iconView = makeSymbolView(symbol, size: side * 0.42, weight: .medium,
                                       color: active ? Theme.accent : tint)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = help
        wantsLayer = true
        addSubview(iconView)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: side),
            heightAnchor.constraint(equalToConstant: side),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: side * 0.5),
            iconView.heightAnchor.constraint(equalToConstant: side * 0.5),
        ])
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        updateBackground()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateBackground() {
        layer?.backgroundColor = (active ? Theme.accentSoft : (hovering ? Theme.hover : .clear)).cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateBackground()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateBackground()
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

// MARK: - Pills & cards

final class PillView: NSView {
    private let label: NSTextField
    private let iconView: NSImageView?
    private let hPad: CGFloat = 8
    private let vPad: CGFloat = 4
    private let iconSize: CGFloat = 10
    private let tint: NSColor

    init(text: String, icon: String? = nil, tint: NSColor = Theme.textSecondary,
         background: NSColor = Theme.hover, bold: Bool = false, size: CGFloat = 11.5) {
        self.tint = tint
        self.label = makeLabel(text, font: Theme.font(size, bold ? .semibold : .medium), color: tint)
        self.label.lineBreakMode = .byClipping
        if let icon {
            self.iconView = makeSymbolView(icon, size: 8.5, weight: .semibold, color: tint)
        } else {
            self.iconView = nil
        }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = background.cgColor
        addSubview(label)
        if let iconView { addSubview(iconView) }
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let labelSize = labelTextSize(label)
        let iconW: CGFloat = iconView == nil ? 0 : iconSize + 4
        let h = max(labelSize.height, iconView == nil ? 0 : iconSize) + vPad * 2
        return NSSize(width: ceil(labelSize.width + iconW + hPad * 2), height: ceil(h))
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        let labelSize = labelTextSize(label)
        let iconW: CGFloat = iconView == nil ? 0 : iconSize + 4
        let totalW = iconW + labelSize.width
        var x = (bounds.width - totalW) / 2
        let h = max(labelSize.height, iconView == nil ? 0 : iconSize)
        let y = (bounds.height - h) / 2
        if let iconView {
            iconView.frame = NSRect(x: x, y: (bounds.height - iconSize) / 2, width: iconSize, height: iconSize)
            x += iconW
        }
        label.frame = NSRect(x: x, y: y, width: ceil(labelSize.width), height: ceil(labelSize.height))
    }

    func setText(_ text: String) {
        label.stringValue = text
        setAccessibilityLabel(text)
        invalidateIntrinsicContentSize()
        needsLayout = true
    }
}

final class GradientStripView: NSView {
    private let gradient = CAGradientLayer()

    init(colors: [NSColor], horizontal: Bool = false, glow: NSColor? = nil) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        gradient.colors = colors.map { $0.cgColor }
        gradient.locations = colors.enumerated().map {
            NSNumber(value: Double($0.offset) / Double(max(1, colors.count - 1)))
        }
        if horizontal {
            gradient.startPoint = CGPoint(x: 0, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
        } else {
            gradient.startPoint = CGPoint(x: 0.5, y: 0)
            gradient.endPoint = CGPoint(x: 0.5, y: 1)
        }
        layer?.addSublayer(gradient)
        if let glow {
            layer?.shadowColor = glow.cgColor
            layer?.shadowOpacity = 0.55
            layer?.shadowRadius = 6
            layer?.shadowOffset = .zero
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        gradient.frame = bounds
        gradient.cornerRadius = min(bounds.width, bounds.height) * 0.5
    }
}

class CardView: NSView {
    init(radius: CGFloat = 13, fill: NSColor = Theme.glass, border: NSColor? = Theme.border,
         shadow: Bool = true) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = fill.cgColor
        if let border {
            layer?.borderColor = border.cgColor
            layer?.borderWidth = 1
        }
        if shadow {
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.05
            layer?.shadowRadius = 11
            layer?.shadowOffset = CGSize(width: 0, height: -3)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func setBorder(_ color: NSColor, width: CGFloat = 1) {
        layer?.borderColor = color.cgColor
        layer?.borderWidth = width
    }

    func setFill(_ color: NSColor) {
        layer?.backgroundColor = color.cgColor
    }
}

final class KeyHintView: NSView {
    init(key: String, label: String, hot: Bool = false) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let keyField = makeLabel(key, font: Theme.font(10.5, .semibold, mono: true),
                                 color: hot ? Theme.accent : Theme.textSecondary)
        keyField.lineBreakMode = .byClipping
        let cap = NSView()
        cap.wantsLayer = true
        cap.translatesAutoresizingMaskIntoConstraints = false
        cap.layer?.cornerRadius = 4
        cap.layer?.cornerCurve = .continuous
        cap.layer?.backgroundColor = (hot ? Theme.accentSoft : Theme.hover).cgColor
        cap.layer?.borderColor = (hot ? Theme.accent.withAlphaComponent(0.25) : Theme.border).cgColor
        cap.layer?.borderWidth = 0.7
        cap.addSubview(keyField)
        NSLayoutConstraint.activate([
            keyField.leadingAnchor.constraint(equalTo: cap.leadingAnchor, constant: 5),
            keyField.trailingAnchor.constraint(equalTo: cap.trailingAnchor, constant: -5),
            keyField.centerYAnchor.constraint(equalTo: cap.centerYAnchor),
            cap.heightAnchor.constraint(equalToConstant: 17),
        ])
        let desc = makeLabel(label, font: Theme.font(11.5), color: Theme.textMuted)
        let stack = makeHStack(spacing: 5, views: [cap, desc])
        stack.pin(to: self)
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Status badge helper

func makeStatusBadge(_ status: TaskStatus, title: String? = nil) -> NSView {
    switch status {
    case .todo:
        return PillView(text: title ?? "Todo", icon: "circle", tint: Theme.textSecondary, background: Theme.hover)
    case .inProgress:
        return PillView(text: title ?? "In progress", icon: "circle.lefthalf.filled", tint: Theme.accent,
                        background: Theme.accentSoft, bold: true)
    case .done:
        return PillView(text: title ?? "Done", icon: "checkmark.circle.fill", tint: Theme.success,
                        background: Theme.successSoft)
    }
}

func clearSubviews(_ view: NSView) {
    for sub in view.subviews { sub.removeFromSuperview() }
}

extension NSStackView {
    func removeAllArranged() {
        for v in arrangedSubviews {
            removeArrangedSubview(v)
            v.removeFromSuperview()
        }
    }
}
