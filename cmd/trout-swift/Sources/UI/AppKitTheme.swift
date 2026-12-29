import AppKit
import QuartzCore

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    var cg: CGColor { cgColor }
}

/// Quiet, light palette: warm-white surfaces, soft grey rules, and one
/// vibrant violet-blue accent that echoes trout-voice's plasma ribbon.
enum Theme {
    static let windowBg = NSColor(hex: 0xF6F7F9)
    static let surface = NSColor.white
    static let surfaceMuted = NSColor(hex: 0xFAFBFC)
    static let glass = NSColor.white.withAlphaComponent(0.86)
    static let glassStrong = NSColor.white.withAlphaComponent(0.94)
    static let glassMuted = NSColor(hex: 0xFAFBFC, alpha: 0.76)
    static let headerGlass = NSColor.white.withAlphaComponent(0.80)
    static let footerGlass = NSColor.white.withAlphaComponent(0.82)
    static let tabGlass = NSColor(hex: 0xFAFBFC, alpha: 0.64)
    static let hover = NSColor(hex: 0xF1F3F7)
    static let border = NSColor(hex: 0xE4E7ED)
    static let borderStrong = NSColor(hex: 0xD4D9E2)
    static let text = NSColor(hex: 0x1B2130)
    static let textSecondary = NSColor(hex: 0x5C6678)
    static let textMuted = NSColor(hex: 0x8F98A8)
    static let textFaint = NSColor(hex: 0xB4BBC7)
    // Enhanced accent palette: purple, blue, and magenta to match plasma animation colors
    // Primary accent: purple (0x8038FA)
    // Deep accent: magenta (0xA824DB)
    // Mid accent: electric blue (0x296BFF)
    // Soft accent: light purple tint
    // Cyan: plasma cyan (0x29CCFF)
    static let accent = NSColor(hex: 0x8038FA)
    static let accentDeep = NSColor(hex: 0xA824DB)
    static let accentSoft = NSColor(hex: 0xF5F0FF)
    static let accentMid = NSColor(hex: 0x296BFF)
    static let cyan = NSColor(hex: 0x29CCFF)
    static let surfaceSelected = NSColor(hex: 0xF0E6FF)
    static let success = NSColor(hex: 0x2C9F6B)
    static let successSoft = NSColor(hex: 0xE7F5EE)
    static let warning = NSColor(hex: 0xC2861B)
    static let warningSoft = NSColor(hex: 0xFBF2E1)
    static let danger = NSColor(hex: 0xCE4F68)
    static let dangerSoft = NSColor(hex: 0xFBEDF0)

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular, rounded: Bool = false, mono: Bool = false) -> NSFont {
        if mono {
            return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        }
        if rounded, let f = NSFont.systemFont(ofSize: size, weight: weight) as NSFont? {
            return f
        }
        return NSFont.systemFont(ofSize: size, weight: weight)
    }
}

// MARK: - View helpers

extension NSView {
    func pin(to other: NSView, insets: NSEdgeInsets = .init()) {
        translatesAutoresizingMaskIntoConstraints = false
        other.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: other.leadingAnchor, constant: insets.left),
            trailingAnchor.constraint(equalTo: other.trailingAnchor, constant: -insets.right),
            topAnchor.constraint(equalTo: other.topAnchor, constant: insets.top),
            bottomAnchor.constraint(equalTo: other.bottomAnchor, constant: -insets.bottom),
        ])
    }

    func setBackground(_ color: NSColor, radius: CGFloat = 0, border: NSColor? = nil, borderWidth: CGFloat = 1) {
        wantsLayer = true
        layer?.backgroundColor = color.cgColor
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = radius > 0
        if let border {
            layer?.borderColor = border.cgColor
            layer?.borderWidth = borderWidth
        }
    }

    func addShadow(color: NSColor = .black, opacity: Float = 0.05, radius: CGFloat = 8, y: CGFloat = 2) {
        wantsLayer = true
        layer?.shadowColor = color.cgColor
        layer?.shadowOpacity = opacity
        layer?.shadowRadius = radius
        layer?.shadowOffset = CGSize(width: 0, height: -y)
        layer?.masksToBounds = false
    }
}

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// NSTextField that keeps its preferred wrap width in sync so multi-line
/// labels size correctly inside Auto Layout stacks.
/// Single-line label whose intrinsic width matches the cell's real text width.
final class PreciseLabel: NSTextField {
    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        if let cellSize = cell?.cellSize {
            return NSSize(width: ceil(cellSize.width) + 1, height: ceil(max(base.height, cellSize.height)))
        }
        return base
    }
}

func labelTextSize(_ label: NSTextField) -> NSSize {
    let cellSize = label.cell?.cellSize ?? label.intrinsicContentSize
    return NSSize(width: ceil(cellSize.width) + 2, height: ceil(cellSize.height) + 1)
}

class WrappingLabel: NSTextField {
    override func layout() {
        super.layout()
        if bounds.width > 1, abs(preferredMaxLayoutWidth - bounds.width) > 0.5 {
            preferredMaxLayoutWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
    }
}

func makeLabel(_ text: String, font: NSFont, color: NSColor = Theme.text,
               lines: Int = 1, alignment: NSTextAlignment = .left,
               selectable: Bool = false) -> NSTextField {
    let field: NSTextField
    if lines == 1 {
        let f = PreciseLabel(frame: .zero)
        f.stringValue = text
        f.isEditable = false
        f.isSelectable = selectable
        f.isBezeled = false
        f.isBordered = false
        f.drawsBackground = false
        f.maximumNumberOfLines = 1
        f.lineBreakMode = .byTruncatingTail
        f.cell?.wraps = false
        f.cell?.isScrollable = false
        f.setContentCompressionResistancePriority(.required, for: .horizontal)
        f.setContentHuggingPriority(.required, for: .horizontal)
        field = f
    } else {
        let f = WrappingLabel(wrappingLabelWithString: text)
        f.isSelectable = selectable
        f.cell?.wraps = true
        f.cell?.isScrollable = false
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field = f
    }
    field.font = font
    field.textColor = color
    field.alignment = alignment
    field.preferredMaxLayoutWidth = 0
    field.translatesAutoresizingMaskIntoConstraints = false
    return field
}

func makeSymbolView(_ name: String, size: CGFloat, weight: NSFont.Weight = .medium, color: NSColor) -> NSImageView {
    let view = NSImageView()
    let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
    view.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    view.contentTintColor = color
    view.imageScaling = .scaleProportionallyUpOrDown
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
}

func makeTextField(placeholder: String, font: NSFont = Theme.font(13)) -> NSTextField {
    let field = NSTextField()
    field.placeholderString = placeholder
    field.font = font
    field.textColor = Theme.text
    field.drawsBackground = false
    field.isBordered = false
    field.focusRingType = .none
    field.translatesAutoresizingMaskIntoConstraints = false
    field.cell?.usesSingleLineMode = true
    return field
}

/// Rounded, white input well that hosts a borderless NSTextField.
final class FieldWell: NSView {
    let field: NSTextField
    var onFocusChange: ((Bool) -> Void)?

    init(field: NSTextField, horizontalPadding: CGFloat = 11, verticalPadding: CGFloat = 8) {
        self.field = field
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = Theme.surface.cgColor
        layer?.borderColor = Theme.border.cgColor
        layer?.borderWidth = 1
        addSubview(field)
        NSLayoutConstraint.activate([
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 18),
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalPadding),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalPadding),
            field.topAnchor.constraint(equalTo: topAnchor, constant: verticalPadding),
            field.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -verticalPadding),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let fieldHeight = max(18, field.cell?.cellSize.height ?? 18)
        return NSSize(width: ceil(field.cell?.cellSize.width ?? 140) + 22, height: ceil(fieldHeight) + 17)
    }

    override func becomeFirstResponder() -> Bool {
        window?.makeFirstResponder(field)
        return true
    }

    func setFocused(_ focused: Bool) {
        layer?.borderColor = (focused ? Theme.accent.withAlphaComponent(0.55) : Theme.border).cgColor
        layer?.borderWidth = focused ? 1.4 : 1
    }
}

/// Stack helper that keeps all children full width where requested.
func makeVStack(spacing: CGFloat = 0, alignment: NSLayoutConstraint.Attribute = .leading, views: [NSView]) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = alignment
    stack.spacing = spacing
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.distribution = .fill
    stack.setHuggingPriority(.defaultLow, for: .vertical)
    for view in views {
        if !(view is NSStackView) {
            view.setContentHuggingPriority(.required, for: .vertical)
        }
    }
    return stack
}

func makeHStack(spacing: CGFloat = 8, alignment: NSLayoutConstraint.Attribute = .centerY, views: [NSView]) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = .horizontal
    stack.alignment = alignment
    stack.spacing = spacing
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.distribution = .fill
    stack.setHuggingPriority(.defaultLow, for: .horizontal)
    return stack
}

func spacer() -> NSView {
    let v = NSView()
    v.translatesAutoresizingMaskIntoConstraints = false
    v.setContentHuggingPriority(.init(1), for: .horizontal)
    v.setContentHuggingPriority(.init(1), for: .vertical)
    return v
}

func separatorLine() -> NSView {
    let v = NSView()
    v.wantsLayer = true
    v.layer?.backgroundColor = Theme.border.cgColor
    v.translatesAutoresizingMaskIntoConstraints = false
    return v
}
