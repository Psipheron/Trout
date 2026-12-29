import AppKit
import QuartzCore

extension Notification.Name {
    static let troutAppearanceChanged = Notification.Name("trout.appearance.changed")
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    var cg: CGColor { cgColor }
}

/// Adaptive palette: light surfaces in light mode, deep blue-black glass in
/// dark mode, with the same violet/blue/magenta plasma accents tuned for each.
enum Theme {
    static var isDark: Bool = false

    static func apply(_ raw: String) {
        let app = NSApplication.shared
        switch raw.lowercased() {
        case "dark":
            app.appearance = NSAppearance(named: .darkAqua)
            isDark = true
        case "light":
            app.appearance = NSAppearance(named: .aqua)
            isDark = false
        default:
            app.appearance = nil
            isDark = app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }

    private static func pick(_ light: NSColor, _ dark: NSColor) -> NSColor { isDark ? dark : light }

    static var windowBg: NSColor { pick(NSColor(hex: 0xF6F7F9), NSColor(hex: 0x0F1117)) }
    static var surface: NSColor { pick(.white, NSColor(hex: 0x171A23)) }
    static var surfaceMuted: NSColor { pick(NSColor(hex: 0xFAFBFC), NSColor(hex: 0x1E222E)) }
    static var glass: NSColor { pick(NSColor.white.withAlphaComponent(0.86), NSColor(hex: 0x181C27, alpha: 0.88)) }
    static var glassStrong: NSColor { pick(NSColor.white.withAlphaComponent(0.94), NSColor(hex: 0x1A1E2A, alpha: 0.94)) }
    static var glassMuted: NSColor { pick(NSColor(hex: 0xFAFBFC, alpha: 0.76), NSColor(hex: 0x1C202C, alpha: 0.80)) }
    static var headerGlass: NSColor { pick(NSColor.white.withAlphaComponent(0.80), NSColor(hex: 0x141821, alpha: 0.84)) }
    static var footerGlass: NSColor { pick(NSColor.white.withAlphaComponent(0.82), NSColor(hex: 0x141821, alpha: 0.88)) }
    static var tabGlass: NSColor { pick(NSColor(hex: 0xFAFBFC, alpha: 0.64), NSColor(hex: 0x171B26, alpha: 0.72)) }
    static var hover: NSColor { pick(NSColor(hex: 0xF1F3F7), NSColor(hex: 0x252B3A)) }
    static var border: NSColor { pick(NSColor(hex: 0xE4E7ED), NSColor(hex: 0x2B3243)) }
    static var borderStrong: NSColor { pick(NSColor(hex: 0xD4D9E2), NSColor(hex: 0x3B455A)) }
    static var text: NSColor { pick(NSColor(hex: 0x1B2130), NSColor(hex: 0xF2F5FB)) }
    static var textSecondary: NSColor { pick(NSColor(hex: 0x5C6678), NSColor(hex: 0xB9C2D4)) }
    static var textMuted: NSColor { pick(NSColor(hex: 0x8F98A8), NSColor(hex: 0x8C96AA)) }
    static var textFaint: NSColor { pick(NSColor(hex: 0xB4BBC7), NSColor(hex: 0x626C80)) }
    static var accent: NSColor { pick(NSColor(hex: 0x8038FA), NSColor(hex: 0x9A66FF)) }
    static var accentDeep: NSColor { pick(NSColor(hex: 0xA824DB), NSColor(hex: 0xC06CFF)) }
    static var accentSoft: NSColor { pick(NSColor(hex: 0xF5F0FF), NSColor(hex: 0x2A1F45)) }
    static var accentMid: NSColor { pick(NSColor(hex: 0x296BFF), NSColor(hex: 0x5C8DFF)) }
    static var cyan: NSColor { pick(NSColor(hex: 0x29CCFF), NSColor(hex: 0x4CD7FF)) }
    static var surfaceSelected: NSColor { pick(NSColor(hex: 0xF0E6FF), NSColor(hex: 0x30214F)) }
    static var success: NSColor { pick(NSColor(hex: 0x2C9F6B), NSColor(hex: 0x4BC48D)) }
    static var successSoft: NSColor { pick(NSColor(hex: 0xE7F5EE), NSColor(hex: 0x163326)) }
    static var warning: NSColor { pick(NSColor(hex: 0xC2861B), NSColor(hex: 0xE0AC55)) }
    static var warningSoft: NSColor { pick(NSColor(hex: 0xFBF2E1), NSColor(hex: 0x382C16)) }
    static var danger: NSColor { pick(NSColor(hex: 0xCE4F68), NSColor(hex: 0xF07891)) }
    static var dangerSoft: NSColor { pick(NSColor(hex: 0xFBEDF0), NSColor(hex: 0x3A1D28)) }

    // Ambient aurora base wash.
    static var ambientA: NSColor { pick(NSColor(hex: 0xF8F7FE), NSColor(hex: 0x111524)) }
    static var ambientB: NSColor { pick(NSColor(hex: 0xF3F8FF), NSColor(hex: 0x0D1A2B)) }
    static var ambientC: NSColor { pick(NSColor(hex: 0xFBF5FF), NSColor(hex: 0x1A1228)) }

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
