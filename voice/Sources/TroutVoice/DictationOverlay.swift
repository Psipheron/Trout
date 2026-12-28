import AppKit
import QuartzCore

enum WaveformMode {
    case idle
    case listening
    case speaking
}

// A small floating window that shows dictation is being captured. It is an
// NSPanel so it can float above every app without stealing focus: showing it
// must never interrupt what the user is typing into. It deliberately renders
// no text at all — just a white pill with a live purple/blue waveform — so
// nothing is left on screen once the turn ends.
final class DictationOverlayController {
    private let panel: NSPanel
    private let waveform: WaveformView
    private let stateLock = NSLock()
    private var shown = false
    private var hideWorkItem: DispatchWorkItem?

    init() {
        let size = NSSize(width: 240, height: 60)
        waveform = WaveformView(frame: NSRect(origin: .zero, size: size))

        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = waveform
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isMovable = false
        panel.worksWhenModal = true
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        // Float above ordinary windows and follow the user across Spaces and
        // full-screen apps, where dictation is most likely to be used.
        panel.level = .statusBar
        panel.collectionBehavior = [
            .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
        ]
    }

    /// Shows the overlay while the user is holding the dictation key.
    func show() {
        present(mode: .listening, autoHide: nil)
    }

    /// Switches to the quiet idle wave while the conductor is thinking and
    /// nothing is being played. Hides itself if no answer ever speaks.
    func thinking() {
        present(mode: .idle, autoHide: 20)
    }

    /// The model has started speaking; show the pill (it may already be up
    /// from a dictation) and react to the TTS output meter.
    func beginSpeech() {
        present(mode: .speaking, autoHide: nil)
    }

    /// Speech has drained. Let the wave settle back to rest, then disappear.
    func endSpeech() {
        onMain { [self] in
            stateLock.lock()
            let visible = shown
            stateLock.unlock()
            guard visible else { return }
            waveform.setMode(.idle)
            scheduleHide(after: 0.8)
        }
    }

    /// Hides the overlay at once and stops its animation timer.
    func hide() {
        onMain { [self] in
            stateLock.lock()
            let wasShown = shown
            shown = false
            stateLock.unlock()
            guard wasShown else { return }
            cancelHide()
            waveform.stop()
            panel.orderOut(nil)
        }
    }

    /// Feeds one metering frame from the microphone or the TTS output. Called
    /// on an audio thread; the view coalesces frames itself, so nothing is
    /// dispatched per buffer.
    func push(levels: WaveformLevels) {
        stateLock.lock()
        let visible = shown
        stateLock.unlock()
        guard visible else { return }
        waveform.push(levels)
    }

    /// Lets the TTS tap skip the FFT work when no pill is on screen (for
    /// example a typed Conductor reply).
    var isVisible: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return shown
    }

    private func present(mode: WaveformMode, autoHide: TimeInterval?) {
        onMain { [self] in
            stateLock.lock()
            shown = true
            stateLock.unlock()
            cancelHide()
            positionOnActiveScreen()
            waveform.start(mode: mode)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            if let autoHide {
                scheduleHide(after: autoHide)
            }
        }
    }

    private func scheduleHide(after delay: TimeInterval) {
        cancelHide()
        let item = DispatchWorkItem { [weak self] in self?.hide() }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func cancelHide() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    private func positionOnActiveScreen() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        // Top-center, just below the menu bar: out of the way of the window the
        // user is working in, but always in peripheral vision.
        let origin = NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.maxY - size.height - 18
        )
        panel.setFrameOrigin(origin)
    }
}

// Draws a white pill with a purple/blue audio-reactive plasma ribbon anchored
// to its bottom edge. The view owns a 60 fps timer; audio frames only update
// locked target levels, which the timer smooths. Geometry, gradients and point
// arrays are reused across frames so drawing does not allocate per point.
final class WaveformView: NSView {
    private enum Layout {
        static let pointCount = 180
        static let frameInterval = 1.0 / 60.0
        static let edgeInset: CGFloat = 4
        // The ribbons rest on (or just below) the pill floor, so only the
        // crest half of each wave surfaces inside the pill.
        static let restInset: CGFloat = 1.0
    }

    // Each ribbon is a separate noise field so the layers never move in
    // lockstep. Low/mid/high FFT bands weight the three layers independently.
    private struct WaveLayer {
        let speed: Double
        let scale: Double
        let seed: UInt64
        let heightFactor: CGFloat
        let thickness: CGFloat
        let edgeWeighted: Bool
    }

    private static let layers: [WaveLayer] = [
        WaveLayer(speed: 0.82, scale: 1.55, seed: 0x9E37, heightFactor: 0.68, thickness: 8.5, edgeWeighted: false),
        WaveLayer(speed: 1.72, scale: 3.05, seed: 0x5C1D, heightFactor: 1.00, thickness: 4.5, edgeWeighted: false),
        WaveLayer(speed: 2.85, scale: 5.60, seed: 0xC0FF, heightFactor: 0.55, thickness: 2.0, edgeWeighted: true),
    ]

    private let levelLock = NSLock()
    private var pendingLevels = WaveformLevels()
    private var hasPending = false
    private var lastAudioAt: CFTimeInterval = 0

    private var mode: WaveformMode = .idle
    private var rms: CGFloat = 0
    private var low: CGFloat = 0
    private var mid: CGFloat = 0
    private var high: CGFloat = 0
    private var phase: CGFloat = 0
    private var timer: Timer?

    private var xs: [CGFloat] = []
    private var topPoints: [CGPoint] = []
    private var crestPath = CGMutablePath()
    private var pillPath: CGPath?
    private var gradients: [CGGradient?] = []
    private let gradientSpace = CGColorSpaceCreateDeviceRGB()
    private let pillColor = CGColor(gray: 1, alpha: 0.97)
    private let borderColor = CGColor(gray: 0.82, alpha: 0.55)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.isOpaque = false
        setupGeometry()
        setupGradients()
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override var isOpaque: Bool { false }

    override func layout() {
        super.layout()
        rebuildPillPath()
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    /// Starts (or resumes) the animation. Repeated shows while the timer is
    /// alive only change the mode, so the plasma keeps its current motion.
    func start(mode: WaveformMode) {
        setMode(mode)
        guard timer == nil else { return }
        resetLevels()
        needsDisplay = true
        let timer = Timer(timeInterval: Layout.frameInterval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func setMode(_ mode: WaveformMode) {
        self.mode = mode
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        resetLevels()
    }

    /// Thread-safe: called from the microphone tap and the TTS output tap.
    func push(_ levels: WaveformLevels) {
        levelLock.lock()
        // Coalesce buffers between frames: keep the loudest RMS and the newest
        // spectral shape.
        pendingLevels.rms = max(pendingLevels.rms, levels.rms)
        pendingLevels.low = levels.low
        pendingLevels.mid = levels.mid
        pendingLevels.high = levels.high
        hasPending = true
        lastAudioAt = CACurrentMediaTime()
        levelLock.unlock()
    }

    private func resetLevels() {
        levelLock.lock()
        pendingLevels = WaveformLevels()
        hasPending = false
        lastAudioAt = 0
        levelLock.unlock()
        rms = 0
        low = 0
        mid = 0
        high = 0
        phase = 0
    }

    private func tick() {
        let now = CACurrentMediaTime()
        levelLock.lock()
        let levels = pendingLevels
        let hadAudio = hasPending
        pendingLevels = WaveformLevels()
        hasPending = false
        let last = lastAudioAt
        levelLock.unlock()

        let stale = now - last > 0.22
        let audible = mode != .idle && hadAudio && !stale
        let targetRMS = audible ? CGFloat(levels.rms) : 0
        let targetLow = audible ? CGFloat(levels.low) : 0
        let targetMid = audible ? CGFloat(levels.mid) : 0
        let targetHigh = audible ? CGFloat(levels.high) : 0

        rms = follow(rms, targetRMS, attack: 0.45, release: 0.10)
        low = follow(low, targetLow, attack: 0.30, release: 0.08)
        mid = follow(mid, targetMid, attack: 0.40, release: 0.10)
        high = follow(high, targetHigh, attack: 0.55, release: 0.14)

        // Noise time moves continuously; audio makes the crests travel faster.
        phase += mode == .idle ? 0.020 : (0.028 + 0.055 * high + 0.020 * low)
        needsDisplay = true
    }

    private func follow(_ current: CGFloat, _ target: CGFloat, attack: CGFloat, release: CGFloat) -> CGFloat {
        let rate = target > current ? attack : release
        return current + (target - current) * rate
    }

    private func setupGeometry() {
        xs = (0..<Layout.pointCount).map { CGFloat($0) / CGFloat(Layout.pointCount - 1) }
        topPoints = [CGPoint](repeating: .zero, count: Layout.pointCount)
    }

    private func setupGradients() {
        func make(_ stops: [(CGColor, CGFloat)]) -> CGGradient? {
            let colors = stops.map { $0.0 } as CFArray
            let locations = stops.map { $0.1 }
            return CGGradient(colorsSpace: gradientSpace, colors: colors, locations: locations)
        }
        gradients = [
            // Wide, low-frequency ambient plasma: deep blue into violet.
            make([
                (CGColor(red: 0.04, green: 0.16, blue: 0.96, alpha: 0.00), 0.00),
                (CGColor(red: 0.08, green: 0.30, blue: 1.00, alpha: 0.42), 0.26),
                (CGColor(red: 0.46, green: 0.14, blue: 0.98, alpha: 0.44), 0.74),
                (CGColor(red: 0.66, green: 0.14, blue: 0.86, alpha: 0.00), 1.00),
            ]),
            // Mid-frequency fluid core: cyan into electric blue.
            make([
                (CGColor(red: 0.00, green: 0.58, blue: 1.00, alpha: 0.00), 0.00),
                (CGColor(red: 0.00, green: 0.70, blue: 1.00, alpha: 0.74), 0.28),
                (CGColor(red: 0.10, green: 0.26, blue: 1.00, alpha: 0.76), 0.72),
                (CGColor(red: 0.42, green: 0.20, blue: 1.00, alpha: 0.00), 1.00),
            ]),
            // Tight, high-frequency inner ripples. White would disappear on
            // the white pill, so the inner core uses bright cyan instead.
            make([
                (CGColor(red: 0.25, green: 0.92, blue: 1.00, alpha: 0.00), 0.00),
                (CGColor(red: 0.42, green: 0.94, blue: 1.00, alpha: 0.70), 0.28),
                (CGColor(red: 0.32, green: 0.56, blue: 1.00, alpha: 0.72), 0.72),
                (CGColor(red: 0.60, green: 0.34, blue: 1.00, alpha: 0.00), 1.00),
            ]),
        ]
    }

    private func rebuildPillPath() {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        guard rect.width > 4, rect.height > 4 else {
            pillPath = nil
            return
        }
        pillPath = CGPath(
            roundedRect: rect,
            cornerWidth: rect.height / 2,
            cornerHeight: rect.height / 2,
            transform: nil
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(bounds)
        context.setAllowsAntialiasing(true)
        if pillPath == nil {
            rebuildPillPath()
        }
        guard let pillPath else { return }

        // White pill body.
        context.addPath(pillPath)
        context.setFillColor(pillColor)
        context.fillPath()

        // Only the upper half of each ribbon is drawn: the fill runs from the
        // noise crest down to the bottom edge of the pill, and the pill's
        // rounded bottom clips it cleanly.
        context.saveGState()
        context.addPath(pillPath)
        context.clip()
        drawPlasma(context)
        context.restoreGState()

        // Keep the border above the plasma so the pill edge stays crisp.
        context.addPath(pillPath)
        context.setStrokeColor(borderColor)
        context.setLineWidth(1)
        context.strokePath()
    }

    private func drawPlasma(_ context: CGContext) {
        guard bounds.width > 12, bounds.height > 8, gradients.count == WaveformView.layers.count else { return }
        let left = Layout.edgeInset
        let right = bounds.width - Layout.edgeInset
        let usable = right - left
        guard usable > 6 else { return }

        // The wave field's zero line is pinned to the pill floor. Crests rise
        // from it while troughs drop out of view, so the pill shows only the
        // top half of each ribbon instead of a solid band of colour.
        let restY = Layout.restInset
        let maxHeight = bounds.height * 0.72
        let drift = noise(phase * 0.30, seed: 0x51F1) * 0.24
        let center = min(0.82, max(0.18, 0.5 + drift))
        let idleBreath = 0.19 + 0.05 * (0.5 + 0.5 * noise(phase * 0.22, seed: 0x77E1))

        // Build the ribbons additively in a transparency layer, then lay that
        // layer over the white pill. Blending additively straight onto white
        // would wash the colour out to white.
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setBlendMode(.plusLighter)

        for (index, layer) in WaveformView.layers.enumerated() {
            guard let gradient = gradients[index] else { continue }
            let band: CGFloat
            switch index {
            case 0:
                band = low
            case 1:
                band = mid
            default:
                band = high
            }
            // The band changes each ribbon's weight rather than switching it
            // off, so all three remain visible on quiet speech.
            let energy = min(1, rms * (0.30 + 0.70 * band))
            let drive = max(idleBreath, min(1.15, energy * 1.35 + idleBreath * 0.25))
            let t = Double(phase) * layer.speed
            let scale = Double(layer.scale)

            for i in 0..<Layout.pointCount {
                let x = left + xs[i] * usable
                let nx = Double(xs[i])

                // Low/mid layers use a slow, drifting bell; the high layer
                // weights its ripples toward the pill's edges.
                let envelope: CGFloat
                if layer.edgeWeighted {
                    let edge = min(1, abs(nx - 0.5) * 2)
                    envelope = 0.15 + 0.85 * pow(edge, 1.5)
                } else {
                    let r = min(1, abs(nx - Double(center)) / 0.56)
                    let bell = 0.5 + 0.5 * cos(r * .pi)
                    envelope = bell * bell
                }

                // Three octaves of smooth gradient noise, no repeating sine.
                // Signed noise lets troughs sink below the pill floor, which
                // keeps the crests separate instead of fused into one shape.
                let n1 = noise(nx * scale + t, seed: layer.seed)
                let n2 = noise(nx * scale * 2.03 - t * 1.31, seed: layer.seed &+ 19)
                let n3 = noise(nx * scale * 4.07 + t * 1.77, seed: layer.seed &+ 43)
                let fbm = n1 + 0.55 * n2 + 0.30 * n3
                let crest = pow(max(0, tanh(fbm * 3.0)), 1.10)

                let thickness = layer.thickness * (0.30 + 0.70 * envelope)
                let lift = crest * drive * layer.heightFactor * maxHeight * envelope
                topPoints[i] = CGPoint(x: x, y: restY + thickness + lift)
            }

            crestPath = CGMutablePath()
            crestPath.move(to: topPoints[0])
            for i in 1..<Layout.pointCount {
                crestPath.addLine(to: topPoints[i])
            }

            let ribbon = CGMutablePath()
            ribbon.addPath(crestPath)
            ribbon.addLine(to: CGPoint(x: right, y: restY - 6))
            ribbon.addLine(to: CGPoint(x: left, y: restY - 6))
            ribbon.closeSubpath()

            context.saveGState()
            context.addPath(ribbon)
            // Feather the crest into the white pill: the translucent fill and
            // its blurred shadow soften the hard edge of the silhouette.
            context.setFillColor(CGColor(red: 0.34, green: 0.62, blue: 1.00, alpha: 0.10))
            context.setShadow(
                offset: .zero,
                blur: 6,
                color: CGColor(red: 0.30, green: 0.58, blue: 1.00, alpha: 0.45)
            )
            context.fillPath()
            context.restoreGState()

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
        }

        context.endTransparencyLayer()
        context.restoreGState()
    }

    // Fast 1D gradient noise. The hash is integer-only; the quintic fade gives
    // smooth tangents and the curve never repeats on the pill's width.
    private func noise(_ x: CGFloat, seed: UInt64) -> CGFloat {
        let i = floor(x)
        let f = x - i
        let u = f * f * f * (f * (f * 6 - 15) + 10)
        let g0 = hashGradient(Int(i), seed: seed) * f
        let g1 = hashGradient(Int(i) + 1, seed: seed) * (f - 1)
        return g0 + u * (g1 - g0)
    }

    private func hashGradient(_ i: Int, seed: UInt64) -> CGFloat {
        var x = UInt64(bitPattern: Int64(i)) &* 0x9E3779B97F4A7C15
        x &+= seed &* 0xD6E8FEB86659FD93
        x ^= x >> 30
        x &*= 0xBF58476D1CE4E5B9
        x ^= x >> 27
        x &*= 0x94D049BB133111EB
        x ^= x >> 31
        let unit = CGFloat(x & 0xFFFF) / CGFloat(0xFFFF)
        return unit * 2 - 1
    }
}
