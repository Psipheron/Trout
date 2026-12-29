import AppKit
import QuartzCore

enum PlasmaMode: Equatable {
    case idle
    case listening
    case speaking
}

extension Notification.Name {
    static let troutVoiceLevels = Notification.Name("trout.voice.levels")
}

// MARK: - Ambient background

/// Very soft, GPU-composited aurora field that lives behind the entire window.
/// It adds motion and color without touching contrast or legibility; reduce-motion
/// users get the same palette as a static wash.
final class AmbientBackgroundView: NSView {
    private struct OrbSpec {
        let color: NSColor
        let center: CGPoint
        let radius: CGFloat
        let alpha: CGFloat
        let dx: CGFloat
        let dy: CGFloat
        let duration: CFTimeInterval
    }

    private let base = CAGradientLayer()
    private let sheen = CAGradientLayer()
    private var orbs: [CAGradientLayer] = []
    private var installed = false
    private var specs: [OrbSpec] {
        let boost: CGFloat = Theme.isDark ? 1.45 : 1.0
        return [
            OrbSpec(color: Theme.accent, center: CGPoint(x: 0.12, y: 0.14), radius: 0.82, alpha: 0.16 * boost,
                    dx: 72, dy: 46, duration: 27),
            OrbSpec(color: Theme.accentMid, center: CGPoint(x: 0.90, y: 0.12), radius: 0.72, alpha: 0.14 * boost,
                    dx: -62, dy: 54, duration: 32),
            OrbSpec(color: Theme.cyan, center: CGPoint(x: 0.78, y: 0.88), radius: 0.62, alpha: 0.12 * boost,
                    dx: -54, dy: -44, duration: 29),
            OrbSpec(color: Theme.accentDeep, center: CGPoint(x: 0.18, y: 0.88), radius: 0.68, alpha: 0.11 * boost,
                    dx: 58, dy: -40, duration: 36),
        ]
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = Theme.windowBg.cgColor

        base.type = .axial
        base.colors = [Theme.ambientA.cgColor, Theme.ambientB.cgColor, Theme.ambientC.cgColor]
        base.locations = [0, 0.52, 1]
        base.startPoint = CGPoint(x: 0.08, y: 0)
        base.endPoint = CGPoint(x: 0.92, y: 1)
        layer?.addSublayer(base)

        for spec in specs {
            let orb = CAGradientLayer()
            orb.type = .radial
            orb.colors = [
                spec.color.withAlphaComponent(spec.alpha).cgColor,
                spec.color.withAlphaComponent(spec.alpha * 0.42).cgColor,
                spec.color.withAlphaComponent(0).cgColor,
            ]
            orb.locations = [0, 0.48, 1]
            orb.startPoint = CGPoint(x: 0.5, y: 0.5)
            orb.endPoint = CGPoint(x: 1, y: 1)
            layer?.addSublayer(orb)
            orbs.append(orb)
        }

        sheen.type = .axial
        let sheenPeak: CGFloat = Theme.isDark ? 0.07 : 0.22
        sheen.colors = [
            NSColor.white.withAlphaComponent(0).cgColor,
            NSColor.white.withAlphaComponent(sheenPeak).cgColor,
            Theme.cyan.withAlphaComponent(Theme.isDark ? 0.13 : 0.08).cgColor,
            NSColor.white.withAlphaComponent(0).cgColor,
        ]
        sheen.locations = [0, 0.34, 0.62, 1]
        sheen.startPoint = CGPoint(x: 0, y: 0)
        sheen.endPoint = CGPoint(x: 1, y: 0.42)
        sheen.opacity = 0.65
        layer?.addSublayer(sheen)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { false }

    override func layout() {
        super.layout()
        let b = bounds
        guard b.width > 1, b.height > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        base.frame = b
        sheen.frame = CGRect(x: -b.width * 0.34, y: -b.height * 0.26,
                             width: b.width * 1.7, height: b.height * 1.5)
        let span = max(b.width, b.height)
        for (i, orb) in orbs.enumerated() {
            let spec = specs[i]
            let side = span * spec.radius
            orb.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            orb.position = CGPoint(x: b.width * spec.center.x, y: b.height * spec.center.y)
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { installAnimations() }
    }

    private func installAnimations() {
        guard !installed else { return }
        installed = true
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        for (i, orb) in orbs.enumerated() {
            let spec = specs[i]
            let tx = CABasicAnimation(keyPath: "transform.translation.x")
            tx.fromValue = -spec.dx
            tx.toValue = spec.dx
            tx.duration = spec.duration
            tx.autoreverses = true
            tx.repeatCount = .infinity
            tx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            tx.timeOffset = Double(i) * 6.7
            orb.add(tx, forKey: "ambient.driftX")

            let ty = CABasicAnimation(keyPath: "transform.translation.y")
            ty.fromValue = -spec.dy
            ty.toValue = spec.dy
            ty.duration = spec.duration * 1.17
            ty.autoreverses = true
            ty.repeatCount = .infinity
            ty.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ty.timeOffset = Double(i) * 5.1
            orb.add(ty, forKey: "ambient.driftY")

            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.88
            scale.toValue = 1.12
            scale.duration = spec.duration * 1.31
            scale.autoreverses = true
            scale.repeatCount = .infinity
            scale.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            orb.add(scale, forKey: "ambient.pulse")

            let opacity = CABasicAnimation(keyPath: "opacity")
            opacity.fromValue = 0.72
            opacity.toValue = 1.0
            opacity.duration = spec.duration * 0.83
            opacity.autoreverses = true
            opacity.repeatCount = .infinity
            opacity.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            orb.add(opacity, forKey: "ambient.breathe")
        }
        let sweep = CABasicAnimation(keyPath: "transform.translation.x")
        sweep.fromValue = -bounds.width * 0.38
        sweep.toValue = bounds.width * 0.38
        sweep.duration = 34
        sweep.autoreverses = true
        sweep.repeatCount = .infinity
        sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        sheen.add(sweep, forKey: "ambient.sheen")
    }
}

/// Hairline rule with a quiet plasma-tinted gradient instead of a flat grey border.
final class AuroraRuleView: NSView {
    private let gradient = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.isOpaque = false
        gradient.colors = [
            Theme.border.withAlphaComponent(0.0).cgColor,
            Theme.border.withAlphaComponent(0.9).cgColor,
            Theme.accent.withAlphaComponent(0.34).cgColor,
            Theme.cyan.withAlphaComponent(0.26).cgColor,
            Theme.accentDeep.withAlphaComponent(0.26).cgColor,
            Theme.border.withAlphaComponent(0.0).cgColor,
        ]
        gradient.locations = [0, 0.16, 0.42, 0.62, 0.84, 1]
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(gradient)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        gradient.frame = bounds
    }
}

// MARK: - Noise

private func fade(_ t: Double) -> Double { t * t * t * (t * (t * 6 - 15) + 10) }

private func hashGradient(_ i: Int, seed: UInt64) -> Double {
    var x = UInt64(bitPattern: Int64(i)) &* 0x9E3779B97F4A7C15
    x &+= seed &* 0xD6E8FEB86659FD93
    x ^= x >> 30
    x &*= 0xBF58476D1CE4E5B9
    x ^= x >> 27
    x &*= 0x94D049BB133111EB
    x ^= x >> 31
    let unit = Double(x & 0xFFFF) / Double(0xFFFF)
    return unit * 2 - 1
}

func plasmaNoise(_ x: Double, seed: UInt64) -> Double {
    let i = floor(x)
    let f = x - i
    let u = fade(f)
    let g0 = hashGradient(Int(i), seed: seed) * f
    let g1 = hashGradient(Int(i) + 1, seed: seed) * (f - 1)
    return g0 + u * (g1 - g0)
}

private func hash2D(_ xi: Int, _ yi: Int, seed: UInt64) -> (Double, Double) {
    var x = UInt64(bitPattern: Int64(xi)) &* 0x9E3779B97F4A7C15
    x ^= UInt64(bitPattern: Int64(yi)) &* 0xC2B2AE3D27D4EB4F
    x &+= seed &* 0x165667B19E3779F9
    x ^= x >> 30
    x &*= 0xBF58476D1CE4E5B9
    x ^= x >> 27
    x &*= 0x94D049BB133111EB
    x ^= x >> 31
    let angle = Double(x & 0xFFFF) / 65535.0 * Double.pi * 2
    return (cos(angle), sin(angle))
}

func plasmaNoise2D(_ x: Double, _ y: Double, seed: UInt64) -> Double {
    let xi = floor(x), yi = floor(y)
    let xf = x - xi, yf = y - yi
    let u = fade(xf), v = fade(yf)
    let ix = Int(xi), iy = Int(yi)
    let g00 = hash2D(ix, iy, seed: seed)
    let g10 = hash2D(ix + 1, iy, seed: seed)
    let g01 = hash2D(ix, iy + 1, seed: seed)
    let g11 = hash2D(ix + 1, iy + 1, seed: seed)
    let n00 = g00.0 * xf + g00.1 * yf
    let n10 = g10.0 * (xf - 1) + g10.1 * yf
    let n01 = g01.0 * xf + g01.1 * (yf - 1)
    let n11 = g11.0 * (xf - 1) + g11.1 * (yf - 1)
    let nx0 = n00 + u * (n10 - n00)
    let nx1 = n01 + u * (n11 - n01)
    return nx0 + v * (nx1 - nx0)
}

// MARK: - Particle palette

enum PlasmaParticleStyle {
    static let colors: [CGColor] = [
        CGColor(srgbRed: 0.16, green: 0.42, blue: 1.00, alpha: 1),  // electric blue
        CGColor(srgbRed: 0.34, green: 0.30, blue: 1.00, alpha: 1),  // indigo
        CGColor(srgbRed: 0.62, green: 0.28, blue: 1.00, alpha: 1),  // violet
        CGColor(srgbRed: 0.16, green: 0.80, blue: 1.00, alpha: 1),  // cyan
        CGColor(srgbRed: 0.50, green: 0.22, blue: 0.98, alpha: 1),  // purple
        CGColor(srgbRed: 0.46, green: 0.92, blue: 1.00, alpha: 1),  // pale cyan
        CGColor(srgbRed: 0.74, green: 0.56, blue: 1.00, alpha: 1),  // lilac
    ]

    static let bloomGradients: [CGGradient] = {
        let space = CGColorSpaceCreateDeviceRGB()
        return colors.compactMap { color in
            let start = color.copy(alpha: 0.42) ?? color
            let mid = color.copy(alpha: 0.16) ?? color
            let end = color.copy(alpha: 0.0) ?? color
            return CGGradient(colorsSpace: space, colors: [start, mid, end] as CFArray, locations: [0, 0.45, 1])
        }
    }()

    static func unit(_ index: Int, _ seed: UInt64) -> CGFloat {
        CGFloat(hashGradient(index, seed: seed) * 0.5 + 0.5)
    }

    static func fract(_ x: CGFloat) -> CGFloat {
        x - floor(x)
    }
}

// MARK: - Linear bottom band

/// Full-width plasma ribbon that fills the bottom of the window while the user
/// dictates, the conductor thinks, or TTS is speaking. Adapted from
/// trout-voice's floating pill: same three-layer noise field, same gradients.
final class PlasmaBandView: NSView {
    private struct WaveLayer {
        let speed: Double
        let scale: Double
        let seed: UInt64
        let heightFactor: CGFloat
        let thickness: CGFloat
        let edgeWeighted: Bool
    }

    private static let layers: [WaveLayer] = [
        WaveLayer(speed: 0.82, scale: 1.55, seed: 0x9E37, heightFactor: 0.68, thickness: 9.0, edgeWeighted: false),
        WaveLayer(speed: 1.72, scale: 3.05, seed: 0x5C1D, heightFactor: 1.00, thickness: 4.8, edgeWeighted: false),
        WaveLayer(speed: 2.85, scale: 5.60, seed: 0xC0FF, heightFactor: 0.55, thickness: 2.2, edgeWeighted: true),
    ]

    private static let gradientStops: [[(CGColor, CGFloat)]] = [
        [
            (cg(0.04, 0.16, 0.96, 0.00), 0.00),
            (cg(0.08, 0.30, 1.00, 0.46), 0.26),
            (cg(0.46, 0.14, 0.98, 0.48), 0.74),
            (cg(0.66, 0.14, 0.86, 0.00), 1.00),
        ],
        [
            (cg(0.00, 0.56, 1.00, 0.00), 0.00),
            (cg(0.00, 0.68, 1.00, 0.80), 0.28),
            (cg(0.12, 0.26, 1.00, 0.82), 0.72),
            (cg(0.44, 0.20, 1.00, 0.00), 1.00),
        ],
        [
            (cg(0.20, 0.86, 1.00, 0.00), 0.00),
            (cg(0.30, 0.88, 1.00, 0.78), 0.28),
            (cg(0.30, 0.50, 1.00, 0.80), 0.72),
            (cg(0.58, 0.30, 1.00, 0.00), 1.00),
        ],
    ]

    private static func cg(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    private struct BandParticle {
        let x: CGFloat
        let depth: CGFloat
        let size: CGFloat
        let drift: CGFloat
        let phase: CGFloat
        let twinkle: CGFloat
        let colorIndex: Int
        let bloom: Bool
        let bloomRadius: CGFloat
        let sway: CGFloat
    }

    private let pointCount = 180
    private var particles: [[BandParticle]] = []
    private let levelLock = NSLock()
    private var pendingPeakRms: CGFloat = 0
    private var latestLevels = VoiceLevels()
    private var lastAudioAt: CFTimeInterval = 0

    private(set) var mode: PlasmaMode = .idle
    private var rms: CGFloat = 0
    private var low: CGFloat = 0
    private var mid: CGFloat = 0
    private var high: CGFloat = 0
    private var phase: CGFloat = 0
    private var lastTick: CFTimeInterval = 0
    private var timer: Timer?
    private var xs: [CGFloat] = []
    private var topPoints: [CGPoint] = []
    private var gradients: [CGGradient?] = []
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private var observer: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.isOpaque = false
        xs = (0..<pointCount).map { CGFloat($0) / CGFloat(pointCount - 1) }
        topPoints = [CGPoint](repeating: .zero, count: pointCount)
        for stops in Self.gradientStops {
            let colors = stops.map { stop in
                stop.0.copy(alpha: stop.0.alpha * 0.30) ?? stop.0
            } as CFArray
            let locations = stops.map { $0.1 }
            gradients.append(CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations))
        }
        var generated: [[BandParticle]] = []
        let counts = [380, 460, 340]
        for (layerIndex, layer) in Self.layers.enumerated() {
            let count = counts[layerIndex]
            var list: [BandParticle] = []
            list.reserveCapacity(count)
            let layerSeed = layer.seed &* 0x9E3779B97F4A7C15 &+ UInt64(layerIndex + 1) &* 0x517CC1B727220A95
            for i in 0..<count {
                let base = layerSeed &+ UInt64(i) &* 0xBF58476D1CE4E5B9
                let x = PlasmaParticleStyle.unit(1, base)
                let depth = PlasmaParticleStyle.unit(2, base)
                let size = 0.7 + pow(PlasmaParticleStyle.unit(3, base), 1.35) * 2.7
                let drift = 0.05 + PlasmaParticleStyle.unit(4, base) * 0.14
                let phase = PlasmaParticleStyle.unit(5, base)
                let twinkle = 2.5 + PlasmaParticleStyle.unit(6, base) * 6.5
                let colorIndex = Int(PlasmaParticleStyle.unit(7, base) * CGFloat(PlasmaParticleStyle.colors.count)) % PlasmaParticleStyle.colors.count
                let isBloom = (i % 8 == 0)
                let bloomRadius = 11.0 + PlasmaParticleStyle.unit(8, base) * 23.0
                let sway = 2.0 + PlasmaParticleStyle.unit(9, base) * 5.0
                list.append(BandParticle(x: x, depth: depth, size: size, drift: drift, phase: phase,
                                         twinkle: twinkle, colorIndex: colorIndex, bloom: isBloom,
                                         bloomRadius: bloomRadius, sway: sway))
            }
            generated.append(list)
        }
        particles = generated
        observer = NotificationCenter.default.addObserver(forName: .troutVoiceLevels, object: nil, queue: .main) { [weak self] note in
            if let levels = note.object as? VoiceLevels { self?.push(levels) }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        timer?.invalidate()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    override var isOpaque: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { startTimer() } else { stopTimer() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { stopTimer() }
    }

    func setMode(_ newMode: PlasmaMode) {
        guard mode != newMode else { return }
        mode = newMode
        rms = 0; low = 0; mid = 0; high = 0
        levelLock.lock()
        pendingPeakRms = 0
        latestLevels = VoiceLevels()
        lastAudioAt = 0
        levelLock.unlock()
        needsDisplay = true
    }

    func push(_ levels: VoiceLevels) {
        levelLock.lock()
        pendingPeakRms = max(pendingPeakRms, CGFloat(levels.rms))
        latestLevels = levels
        lastAudioAt = CACurrentMediaTime()
        levelLock.unlock()
    }

    private func startTimer() {
        guard timer == nil else { return }
        lastTick = CACurrentMediaTime()
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(0.05, max(0.001, now - lastTick))
        lastTick = now
        let frames = CGFloat(dt * 60.0)

        levelLock.lock()
        let peak = pendingPeakRms
        let levels = latestLevels
        let last = lastAudioAt
        pendingPeakRms = 0
        levelLock.unlock()

        // Hold the latest real audio frame between ~20 Hz meter events; the
        // 60 fps loop interpolates it. Only the actual output/microphone levels
        // drive the wave — there is no synthetic speech envelope.
        let fresh = mode != .idle && last > 0 && (now - last) < 0.24
        var targetRms: CGFloat = 0
        var targetLow: CGFloat = 0, targetMid: CGFloat = 0, targetHigh: CGFloat = 0
        if fresh {
            targetRms = max(peak, CGFloat(levels.rms))
            let total = levels.low + levels.mid + levels.high
            if total > 0.01 {
                targetLow = CGFloat(levels.low)
                targetMid = CGFloat(levels.mid)
                targetHigh = CGFloat(levels.high)
            } else {
                targetLow = 0.34; targetMid = 0.36; targetHigh = 0.30
            }
        }

        func follow(_ current: CGFloat, _ target: CGFloat, attack: CGFloat, release: CGFloat) -> CGFloat {
            let rate = target > current ? attack : release
            let factor = 1 - pow(1 - rate, frames)
            return current + (target - current) * factor
        }
        rms = follow(rms, targetRms, attack: 0.55, release: 0.12)
        low = follow(low, targetLow, attack: 0.38, release: 0.10)
        mid = follow(mid, targetMid, attack: 0.46, release: 0.12)
        high = follow(high, targetHigh, attack: 0.62, release: 0.16)

        let rate: CGFloat = mode == .idle ? 0.020 : (0.028 + 0.055 * high + 0.020 * low)
        phase += rate * frames
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(bounds)
        let w = bounds.width, h = bounds.height
        guard w > 12, h > 8, gradients.count == Self.layers.count else { return }
        let left = 4.0, right = w - 4.0
        let usable = right - left
        guard usable > 6 else { return }
        let restY = 1.0
        let maxHeight = h * 0.97
        let drift = plasmaNoise(Double(phase) * 0.30, seed: 0x51F1) * 0.24
        let center = CGFloat(min(0.82, max(0.18, 0.5 + drift)))
        let idleBreath = 0.19 + 0.05 * CGFloat(0.5 + 0.5 * plasmaNoise(Double(phase) * 0.22, seed: 0x77E1))

        for (index, layer) in Self.layers.enumerated() {
            guard let gradient = gradients[index] else { continue }
            let band: CGFloat
            switch index {
            case 0: band = low
            case 1: band = mid
            default: band = high
            }
            let energy = min(1, rms * (0.25 + 0.75 * band))
            let drive = max(idleBreath, min(1.35, energy * 1.90 + idleBreath * 0.22))
            let t = Double(phase) * layer.speed
            let scale = layer.scale

            for i in 0..<pointCount {
                let nx = xs[i]
                let x = left + nx * usable
                let nxD = Double(nx)
                let envelope: CGFloat
                if layer.edgeWeighted {
                    let edge = min(1.0, abs(nx - 0.5) * 2)
                    envelope = 0.15 + 0.85 * pow(edge, 1.5)
                } else {
                    let r = min(1.0, abs(nx - center) / 0.56)
                    let bell = 0.5 + 0.5 * cos(r * .pi)
                    envelope = bell * bell
                }
                let n1 = plasmaNoise(nxD * scale + t, seed: layer.seed)
                let n2 = plasmaNoise(nxD * scale * 2.03 - t * 1.31, seed: layer.seed &+ 19)
                let n3 = plasmaNoise(nxD * scale * 4.07 + t * 1.77, seed: layer.seed &+ 43)
                let fbm = n1 + 0.55 * n2 + 0.30 * n3
                let crest = pow(max(0, tanh(fbm * 3.0)), 1.10)
                let thickness = layer.thickness * (0.30 + 0.70 * envelope) * min(1.25, h / 96.0)
                let lift = CGFloat(crest) * drive * layer.heightFactor * maxHeight * envelope
                topPoints[i] = CGPoint(x: x, y: restY + thickness + lift)
            }

            let crestPath = CGMutablePath()
            crestPath.move(to: topPoints[0])
            for i in 1..<pointCount { crestPath.addLine(to: topPoints[i]) }
            let ribbon = CGMutablePath()
            ribbon.addPath(crestPath)
            ribbon.addLine(to: CGPoint(x: right, y: restY - 6))
            ribbon.addLine(to: CGPoint(x: left, y: restY - 6))
            ribbon.closeSubpath()

            context.saveGState()
            context.addPath(ribbon)
            context.clip()
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: left, y: restY),
                end: CGPoint(x: right, y: restY),
                options: []
            )
            context.restoreGState()

            context.saveGState()
            context.addPath(ribbon)
            context.clip()
            drawParticlePass(context, layerIndex: index, layer: layer, band: band, drive: drive,
                             energy: energy, left: left, usable: usable, restY: restY, h: h,
                             bloomsOnly: true)
            context.restoreGState()
            drawParticlePass(context, layerIndex: index, layer: layer, band: band, drive: drive,
                             energy: energy, left: left, usable: usable, restY: restY, h: h,
                             bloomsOnly: false)
        }
    }

    private func drawParticlePass(_ context: CGContext, layerIndex: Int, layer: WaveLayer,
                                  band: CGFloat, drive: CGFloat, energy: CGFloat,
                                  left: CGFloat, usable: CGFloat, restY: CGFloat, h: CGFloat,
                                  bloomsOnly: Bool) {
        let sizeScale = min(1.25, max(0.75, h / 112.0))
        let activity = min(1, max(0.24, drive * 1.05))
        let visibility = (0.55 + 0.45 * activity) * (0.58 + 0.42 * band)

        for p in particles[layerIndex] where p.bloom == bloomsOnly {
            let x = left + p.x * usable
            let fi = p.x * CGFloat(pointCount - 1)
            let i0 = max(0, min(pointCount - 2, Int(floor(fi))))
            let frac = fi - CGFloat(i0)
            let topY = topPoints[i0].y + (topPoints[i0 + 1].y - topPoints[i0].y) * frac
            let span = max(3, topY - restY)
            let cycle = PlasmaParticleStyle.fract(p.depth + phase * p.drift * 0.55)
            let rise = restY + span * cycle
            let sway = CGFloat(sin(phase * 1.7 + p.phase * .pi * 2)) * p.sway
            let twinkle = 0.55 + 0.45 * sin(phase * p.twinkle + p.phase * .pi * 2)
            let fade = 0.42 + 0.58 * sin(cycle * .pi)
            let alpha = max(0, min(1, twinkle * fade * visibility * 1.35))
            let colorIndex = p.colorIndex % PlasmaParticleStyle.bloomGradients.count

            if p.bloom {
                let gradient = PlasmaParticleStyle.bloomGradients[colorIndex]
                let radius = p.bloomRadius * sizeScale * (0.86 + 0.28 * activity)
                context.saveGState()
                context.setAlpha(min(0.92, alpha * 1.2))
                context.drawRadialGradient(gradient,
                                           startCenter: CGPoint(x: x + sway, y: rise), startRadius: 0,
                                           endCenter: CGPoint(x: x + sway, y: rise), endRadius: radius,
                                           options: [])
                context.restoreGState()
            } else {
                let radius = p.size * sizeScale * (0.85 + 0.38 * activity)
                context.saveGState()
                context.setAlpha(min(0.98, alpha * 1.15))
                context.setFillColor(PlasmaParticleStyle.colors[p.colorIndex])
                context.fillEllipse(in: CGRect(x: x + sway - radius, y: rise - radius,
                                               width: radius * 2, height: radius * 2))
                context.restoreGState()
            }
        }
        _ = energy
    }

}

/// Container that replaces the footer when voice is active: white with a top
/// fade so the full-width plasma ribbon appears to grow out of the window edge.
final class BandDockView: NSView {
    let bandView: PlasmaBandView
    var mode: PlasmaMode {
        get { bandView.mode }
        set { bandView.setMode(newValue) }
    }

    override init(frame frameRect: NSRect) {
        bandView = PlasmaBandView(frame: .zero)
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.06
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: 4)
        bandView.pin(to: self)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let colors = [Theme.windowBg.cgColor, Theme.surface.cgColor, Theme.surface.cgColor] as CFArray
        let locs: [CGFloat] = [0, 0.35, 1]
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) {
            context.drawLinearGradient(gradient,
                                       start: CGPoint(x: 0, y: bounds.height),
                                       end: CGPoint(x: 0, y: 0),
                                       options: [])
        }
        // Hairline at the top edge with a faint accent tint on the left.
        context.setFillColor(Theme.border.cgColor)
        context.fill(CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1))
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                 colors: [Theme.accent.withAlphaComponent(0.35).cgColor, Theme.border.withAlphaComponent(0.0).cgColor] as CFArray,
                                 locations: [0, 1]) {
            context.saveGState()
            context.clip(to: CGRect(x: 0, y: bounds.height - 1, width: min(bounds.width, 420), height: 1))
            context.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 420, y: 0), options: [])
            context.restoreGState()
        }
    }
}

// MARK: - Radial plasma (running agents)

final class RadialPlasmaView: NSView {
    private struct Ring {
        let base: CGFloat
        let height: CGFloat
        let thickness: CGFloat
        let speed: Double
        let scale: Double
        let layerSeed: UInt64
        let colors: [CGColor]
    }

    private struct OrbParticle {
        let angle: CGFloat
        let radial: CGFloat
        let sizeFrac: CGFloat
        let orbitSpeed: CGFloat
        let drift: CGFloat
        let phase: CGFloat
        let twinkle: CGFloat
        let colorIndex: Int
        let bloom: Bool
        let bloomFrac: CGFloat
    }

    private let seed: UInt64
    private var timer: Timer?
    private var phase: CFTimeInterval = 0
    private let sizeHint: CGFloat
    private let rings: [Ring]
    private let orbParticles: [[OrbParticle]]
    private let segments: Int

    private static func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    init(seedString: String, size: CGFloat) {
        var hash: UInt64 = 0xCBF29CE484222325
        for byte in seedString.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001B3
        }
        self.seed = hash == 0 ? 0x7A0D : hash
        self.sizeHint = size
        self.segments = size < 40 ? 44 : 120
        let base = self.seed
        rings = [
            Ring(base: 0.34, height: 0.52, thickness: 0.085, speed: 0.82, scale: 0.62,
                 layerSeed: base &+ 0x9E37,
                 colors: [RadialPlasmaView.color(0.06, 0.28, 1.0, 0.64),
                          RadialPlasmaView.color(0.30, 0.32, 0.98, 0.68),
                          RadialPlasmaView.color(0.50, 0.24, 0.98, 0.64)]),
            Ring(base: 0.46, height: 0.42, thickness: 0.045, speed: 1.42, scale: 1.05,
                 layerSeed: base &+ 0x5C1D,
                 colors: [RadialPlasmaView.color(0.06, 0.66, 1.0, 0.68),
                          RadialPlasmaView.color(0.14, 0.42, 1.0, 0.76),
                          RadialPlasmaView.color(0.46, 0.26, 1.0, 0.68)]),
            Ring(base: 0.56, height: 0.30, thickness: 0.022, speed: 2.15, scale: 1.75,
                 layerSeed: base &+ 0xC0FF,
                 colors: [RadialPlasmaView.color(0.26, 0.88, 1.0, 0.74),
                          RadialPlasmaView.color(0.32, 0.62, 1.0, 0.80),
                          RadialPlasmaView.color(0.62, 0.38, 1.0, 0.70)]),
        ]
        var generated: [[OrbParticle]] = []
        let perRing = size < 40 ? 40 : 150
        for (ringIndex, ring) in rings.enumerated() {
            var list: [OrbParticle] = []
            list.reserveCapacity(perRing)
            let layerSeed = ring.layerSeed &* 0xD6E8FEB86659FD93 &+ UInt64(ringIndex + 1) &* 0x9E3779B97F4A7C15
            for i in 0..<perRing {
                let base = layerSeed &+ UInt64(i) &* 0x94D049BB133111EB
                let angle = PlasmaParticleStyle.unit(1, base) * .pi * 2
                let radial = PlasmaParticleStyle.unit(2, base)
                let sizeFrac = 0.0055 + pow(PlasmaParticleStyle.unit(3, base), 1.8) * 0.019
                let orbitSpeed = 0.06 + PlasmaParticleStyle.unit(4, base) * 0.16
                let drift = 0.04 + PlasmaParticleStyle.unit(5, base) * 0.11
                let phase = PlasmaParticleStyle.unit(6, base)
                let twinkle = 2.2 + PlasmaParticleStyle.unit(7, base) * 6.0
                let colorIndex = Int(PlasmaParticleStyle.unit(8, base) * CGFloat(PlasmaParticleStyle.colors.count)) % PlasmaParticleStyle.colors.count
                let isBloom = size >= 40 && (i % 6 == 0)
                let bloomFrac = 0.075 + PlasmaParticleStyle.unit(9, base) * 0.115
                list.append(OrbParticle(angle: angle, radial: radial, sizeFrac: sizeFrac,
                                        orbitSpeed: orbitSpeed, drift: drift, phase: phase,
                                        twinkle: twinkle, colorIndex: colorIndex, bloom: isBloom,
                                        bloomFrac: bloomFrac))
            }
            generated.append(list)
        }
        orbParticles = generated
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true
        layer?.cornerRadius = size / 2
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { timer?.invalidate() }

    override var isOpaque: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { startTimer() } else { stopTimer() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { stopTimer() }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let interval = sizeHint < 40 ? 1.0 / 45.0 : 1.0 / 60.0
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.needsDisplay = true
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(bounds)
        let side = min(bounds.width, bounds.height)
        guard side > 4 else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let maxR = side / 2 - 1
        let t = CACurrentMediaTime()
        phase = t
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        // Soft glass disc behind the rings.
        let discRect = CGRect(x: center.x - maxR, y: center.y - maxR, width: maxR * 2, height: maxR * 2)
        let disc = CGPath(ellipseIn: discRect, transform: nil)
        context.saveGState()
        context.addPath(disc)
        context.clip()
        let discTop = Theme.isDark ? NSColor(hex: 0x232B40).cgColor : NSColor.white.cgColor
        let discBottom = Theme.isDark ? NSColor(hex: 0x101827, alpha: 0.9).cgColor : NSColor(hex: 0xDCE6FF, alpha: 0.78).cgColor
        if let grad = CGGradient(colorsSpace: colorSpace,
                                 colors: [discTop, discBottom] as CFArray,
                                 locations: [0, 1]) {
            context.drawRadialGradient(grad, startCenter: center, startRadius: 0,
                                       endCenter: center, endRadius: maxR, options: [])
        }
        if let tint = CGGradient(colorsSpace: colorSpace,
                                 colors: [RadialPlasmaView.color(0.28, 0.42, 1.0, 0.16),
                                          RadialPlasmaView.color(0.46, 0.26, 0.96, 0.04),
                                          RadialPlasmaView.color(0.46, 0.26, 0.96, 0.0)] as CFArray,
                                 locations: [0, 0.55, 1]) {
            context.drawRadialGradient(tint,
                                       startCenter: CGPoint(x: center.x - maxR * 0.25, y: center.y + maxR * 0.3),
                                       startRadius: 0,
                                       endCenter: center, endRadius: maxR * 0.95, options: [])
        }
        context.restoreGState()

        let bands: [CGFloat] = [
            CGFloat(0.42 + 0.28 * (0.5 + 0.5 * plasmaNoise(t * 0.55, seed: seed &+ 1))),
            CGFloat(0.42 + 0.28 * (0.5 + 0.5 * plasmaNoise(t * 0.75 + 4.1, seed: seed &+ 2))),
            CGFloat(0.42 + 0.28 * (0.5 + 0.5 * plasmaNoise(t * 0.95 - 2.7, seed: seed &+ 3))),
        ]
        let idleBreath = 0.24 + 0.06 * CGFloat(0.5 + 0.5 * plasmaNoise(t * 0.22, seed: 0x77E1))
        let energy = CGFloat(0.60 + 0.22 * (0.5 + 0.5 * plasmaNoise(t * 0.7, seed: seed &+ 9)))

        for (index, ring) in rings.enumerated() {
            let band = bands[index]
            let ringEnergy = min(1, energy * (0.34 + 0.66 * band))
            let drive = max(idleBreath, min(1.12, ringEnergy * 1.30 + idleBreath * 0.25))
            let innerR = ring.base * maxR
            let thickness = ring.thickness * maxR
            let liftMax = ring.height * maxR
            let tLayer = t * ring.speed
            let scale = ring.scale

            var outer: [CGPoint] = []
            outer.reserveCapacity(segments)
            for i in 0..<segments {
                let theta = Double(i) / Double(segments) * Double.pi * 2
                let cx = cos(theta), sy = sin(theta)
                let n1 = plasmaNoise2D(cx * scale + tLayer, sy * scale - tLayer, seed: ring.layerSeed)
                let n2 = plasmaNoise2D(cx * scale * 2.05 - tLayer * 1.31 + 3.7, sy * scale * 2.05 + tLayer * 1.1,
                                       seed: ring.layerSeed &+ 19)
                let n3 = plasmaNoise2D(cx * scale * 4.1 + tLayer * 1.77, sy * scale * 4.1 - tLayer * 1.4,
                                       seed: ring.layerSeed &+ 43)
                let fbm = n1 + 0.40 * n2 + 0.16 * n3
                let crest = pow(max(0, tanh(fbm * 2.1)), 1.25)
                let r = innerR + thickness + CGFloat(crest) * drive * liftMax
                outer.append(CGPoint(x: center.x + CGFloat(cx) * r, y: center.y + CGFloat(sy) * r))
            }

            let ringPath = CGMutablePath()
            ringPath.move(to: outer[0])
            for i in 1..<segments { ringPath.addLine(to: outer[i]) }
            ringPath.closeSubpath()
            for i in stride(from: segments - 1, through: 0, by: -1) {
                let theta = Double(i) / Double(segments) * Double.pi * 2
                let p = CGPoint(x: center.x + CGFloat(cos(theta)) * innerR,
                                y: center.y + CGFloat(sin(theta)) * innerR)
                if i == segments - 1 { ringPath.move(to: p) } else { ringPath.addLine(to: p) }
            }
            ringPath.closeSubpath()

            let colors = ring.colors.map { $0.copy(alpha: $0.alpha * 0.58) ?? $0 } as CFArray
            let locs = (0..<ring.colors.count).map { CGFloat($0) / CGFloat(max(1, ring.colors.count - 1)) }
            guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locs) else { continue }
            context.saveGState()
            context.addPath(ringPath)
            context.clip(using: .evenOdd)
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: center.x - maxR, y: center.y - maxR),
                end: CGPoint(x: center.x + maxR, y: center.y + maxR),
                options: []
            )
            context.restoreGState()

            // Particulate grain: colour blooms clipped to the ring plus
            // drifting specks, so the fill feels granular instead of linear.
            let innerRadius = innerR
            let sizeScale = side < 40 ? 0.80 : 1.0
            func drawOrbPass(bloomsOnly: Bool) {
                for p in orbParticles[index] where p.bloom == bloomsOnly {
                    let theta = p.angle + CGFloat(t) * p.orbitSpeed
                    let wrapped = theta - 2 * .pi * floor(theta / (2 * .pi))
                    let fpos = wrapped / (2 * .pi) * CGFloat(segments)
                    let i0 = Int(floor(fpos)) % segments
                    let i1 = (i0 + 1) % segments
                    let frac = fpos - floor(fpos)
                    let p0 = outer[i0], p1 = outer[i1]
                    let r0 = hypot(p0.x - center.x, p0.y - center.y)
                    let r1 = hypot(p1.x - center.x, p1.y - center.y)
                    let outerR = r0 + (r1 - r0) * frac
                    let cycle = PlasmaParticleStyle.fract(p.radial + CGFloat(t) * p.drift * 0.16)
                    let r = innerRadius + (outerR - innerRadius) * (0.10 + 0.90 * cycle)
                    let x = center.x + cos(wrapped) * r
                    let y = center.y + sin(wrapped) * r
                    let twinkle = 0.55 + 0.45 * sin(CGFloat(t) * p.twinkle + p.phase * .pi * 2)
                    let fade = 0.40 + 0.60 * sin(cycle * .pi)
                    let alpha = max(0, min(1, twinkle * fade * (0.58 + 0.42 * drive) * 1.35))
                    let color = PlasmaParticleStyle.colors[p.colorIndex]
                    if p.bloom {
                        let gradient = PlasmaParticleStyle.bloomGradients[p.colorIndex % PlasmaParticleStyle.bloomGradients.count]
                        let radius = p.bloomFrac * maxR * sizeScale * (0.86 + 0.28 * drive)
                        context.saveGState()
                        context.setAlpha(min(0.90, alpha * 1.2))
                        context.drawRadialGradient(gradient,
                                                   startCenter: CGPoint(x: x, y: y), startRadius: 0,
                                                   endCenter: CGPoint(x: x, y: y), endRadius: radius,
                                                   options: [])
                        context.restoreGState()
                    } else {
                        let radius = p.sizeFrac * maxR * sizeScale * (0.84 + 0.38 * drive)
                        context.saveGState()
                        context.setAlpha(min(0.98, alpha * 1.15))
                        context.setFillColor(color)
                        context.fillEllipse(in: CGRect(x: x - radius, y: y - radius,
                                                       width: radius * 2, height: radius * 2))
                        context.restoreGState()
                    }
                }
            }
            context.saveGState()
            context.addPath(ringPath)
            context.clip(using: .evenOdd)
            drawOrbPass(bloomsOnly: true)
            context.restoreGState()
            drawOrbPass(bloomsOnly: false)
        }

        if side >= 32 {
            context.addPath(disc)
            context.setStrokeColor(Theme.border.cgColor)
            context.setLineWidth(1)
            context.strokePath()
        }
    }
}
