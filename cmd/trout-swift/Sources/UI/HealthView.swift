import AppKit
import Foundation

struct ServiceHealth {
    var title: String
    var baseURL: String
    var reachable: Bool = false
    var model: String = ""
    var active: Int = 0
    var concurrency: Int = 0
    var totalRequests: Int = 0
    var memoryGiB: Double = 0
    var draftEnabled: Bool = false
    var draftFormat: String = ""
    var draftAccepted: Int = 0
    var draftVerified: Int = 0
    var cacheHits: Int = 0
    var cacheEntries: Int = 0
    var cacheCapacity: Int = 0
    var error: String = ""

    var draftRate: Double {
        draftVerified > 0 ? Double(draftAccepted) / Double(draftVerified) : 0
    }

    /// Compact model-derived label for the header pill, e.g.
    /// "alibaba/Qwen3.5-9B-4bit" -> "Qwen3.5", "Laguna-XS-2.1" -> "Laguna".
    var displayName: String {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !m.isEmpty else { return title }
        let base = m.split(separator: "/").last.map(String.init) ?? m
        let term = base.split(whereSeparator: { "-_: ".contains($0) }).first.map(String.init) ?? base
        let clean = term.isEmpty ? title : term
        return clean.count > 18 ? String(clean.prefix(17)) + "…" : clean
    }
}

final class HealthPillView: NSView {
    private var qwen = ServiceHealth(title: "Qwen", baseURL: "http://127.0.0.1:8082")
    private var laguna = ServiceHealth(title: "Laguna", baseURL: "http://127.0.0.1:8083")
    private let qwenDot = NSView()
    private let lagunaDot = NSView()
    private let qwenLabel = makeLabel("Qwen", font: Theme.font(11, .medium), color: Theme.textSecondary)
    private let lagunaLabel = makeLabel("Laguna", font: Theme.font(11, .medium), color: Theme.textSecondary)
    private var timer: Timer?
    private var polling = false
    private var popover: NSPopover?
    private var configuredKey = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = Theme.glass.cgColor
        layer?.borderColor = Theme.border.withAlphaComponent(0.8).cgColor
        layer?.borderWidth = 0.8
        for dot in [qwenDot, lagunaDot] {
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 3
            addSubview(dot)
        }
        addSubview(qwenLabel)
        addSubview(lagunaLabel)
        toolTip = "Local model health (click for details)"
        startTimer()
        refreshUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { timer?.invalidate() }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            startTimer()
            pollNow()
        }
    }

    func update(config: Config) {
        let qBase = Self.healthBase(config.localURL, fallback: "http://127.0.0.1:8082")
        let lBase = Self.healthBase(config.codingURL, fallback: "http://127.0.0.1:8083")
        let key = qBase + "|" + lBase
        guard key != configuredKey else { return }
        let first = configuredKey.isEmpty
        configuredKey = key
        qwen.baseURL = qBase
        laguna.baseURL = lBase
        if first {
            // Keep initial reachable state unknown until first poll; poll immediately.
            pollNow()
        } else {
            qwen.reachable = false
            laguna.reachable = false
            refreshUI()
            pollNow()
        }
    }

    private static func healthBase(_ raw: String, fallback: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { s = fallback }
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/v1") { s = String(s.dropLast(3)) }
        return s
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 3.0, repeats: true) { [weak self] _ in self?.pollNow() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func pollNow() {
        guard !polling, !configuredKey.isEmpty else { return }
        polling = true
        let snapshotQ = qwen
        let snapshotL = laguna
        var remaining = 2
        let finish: (ServiceHealth, Bool) -> Void = { [weak self] health, isQwen in
            DispatchQueue.main.async {
                guard let self else { return }
                if isQwen { self.qwen = health } else { self.laguna = health }
                remaining -= 1
                if remaining == 0 {
                    self.polling = false
                    self.refreshUI()
                    self.refreshPopoverIfOpen()
                }
            }
        }
        Self.fetchHealth(snapshotQ) { finish($0, true) }
        Self.fetchHealth(snapshotL) { finish($0, false) }
    }

    private static func fetchHealth(_ current: ServiceHealth, completion: @escaping (ServiceHealth) -> Void) {
        var out = current
        guard let url = URL(string: current.baseURL + "/health") else {
            out.reachable = false
            out.error = "invalid URL"
            completion(out)
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.5
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { data, response, error in
            if let error {
                out.reachable = false
                out.error = error.localizedDescription
                completion(out)
                return
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, let data else {
                out.reachable = false
                out.error = "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"
                completion(out)
                return
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                out.reachable = false
                out.error = "invalid health JSON"
                completion(out)
                return
            }
            out.reachable = true
            out.error = ""
            out.model = obj["model"] as? String ?? current.model
            out.active = (obj["active_requests"] as? NSNumber)?.intValue ?? 0
            out.concurrency = (obj["concurrency"] as? NSNumber)?.intValue ?? 0
            out.totalRequests = (obj["total_requests"] as? NSNumber)?.intValue ?? 0
            if let mem = obj["memory"] as? [String: Any],
               let bytes = (mem["phys_footprint_bytes"] as? NSNumber)?.doubleValue {
                out.memoryGiB = bytes / 1_073_741_824.0
            }
            if let spec = obj["speculative"] as? [String: Any] {
                out.draftEnabled = (spec["enabled"] as? Bool) ?? false
                out.draftFormat = spec["format"] as? String ?? ""
                out.draftAccepted = (spec["accepted"] as? NSNumber)?.intValue ?? 0
                out.draftVerified = (spec["verified"] as? NSNumber)?.intValue ?? 0
            } else {
                out.draftEnabled = false
            }
            if let prefix = obj["prefix_cache"] as? [String: Any] {
                out.cacheHits = (prefix["hits"] as? NSNumber)?.intValue ?? 0
                out.cacheEntries = (prefix["entries"] as? NSNumber)?.intValue ?? 0
                out.cacheCapacity = (prefix["capacity"] as? NSNumber)?.intValue ?? 0
            }
            completion(out)
        }.resume()
    }

    private func refreshUI() {
        func label(_ h: ServiceHealth) -> String {
            let name = h.displayName
            if h.reachable {
                let cc = h.concurrency > 0 ? "/\(h.concurrency)" : ""
                return "\(name) \(h.active)\(cc)"
            }
            return "\(name) off"
        }
        qwenLabel.stringValue = label(qwen)
        lagunaLabel.stringValue = label(laguna)
        qwenLabel.textColor = qwen.reachable ? Theme.textSecondary : Theme.danger
        lagunaLabel.textColor = laguna.reachable ? Theme.textSecondary : Theme.danger
        qwenDot.layer?.backgroundColor = (qwen.reachable ? Theme.success : Theme.danger).cgColor
        lagunaDot.layer?.backgroundColor = (laguna.reachable ? Theme.success : Theme.danger).cgColor
        qwenLabel.toolTip = qwen.reachable ? "\(qwen.model) · \(qwen.active)/\(max(1, qwen.concurrency)) active" : "Not reachable at \(qwen.baseURL)"
        lagunaLabel.toolTip = laguna.reachable ? "\(laguna.model) · \(laguna.active)/\(max(1, laguna.concurrency)) active" : "Not reachable at \(laguna.baseURL)"
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override var intrinsicContentSize: NSSize {
        let l1 = labelTextSize(qwenLabel)
        let l2 = labelTextSize(lagunaLabel)
        return NSSize(width: 10 + 6 + 5 + ceil(l1.width) + 11 + 6 + 5 + ceil(l2.width) + 10, height: 26)
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        let l1 = labelTextSize(qwenLabel)
        let l2 = labelTextSize(lagunaLabel)
        let total = 6 + 5 + l1.width + 11 + 6 + 5 + l2.width
        var x = (bounds.width - total) / 2
        let dotY = (bounds.height - 6) / 2
        qwenDot.frame = NSRect(x: x, y: dotY, width: 6, height: 6)
        x += 6 + 5
        qwenLabel.frame = NSRect(x: x, y: (bounds.height - l1.height) / 2, width: ceil(l1.width), height: ceil(l1.height))
        x += l1.width + 11
        lagunaDot.frame = NSRect(x: x, y: dotY, width: 6, height: 6)
        x += 6 + 5
        lagunaLabel.frame = NSRect(x: x, y: (bounds.height - l2.height) / 2, width: ceil(l2.width), height: ceil(l2.height))
    }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        togglePopover()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    private func togglePopover() {
        if let popover, popover.isShown {
            popover.performClose(nil)
            self.popover = nil
            return
        }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentViewController = NSViewController()
        pop.contentViewController?.view = makePopoverView()
        pop.contentSize = NSSize(width: 370, height: 280)
        pop.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        popover = pop
        // Refresh popover content automatically when health polls complete.
        objc_setAssociatedObject(self, &HealthPillView.popKey, pop, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        pollNow()
    }

    private static var popKey: UInt8 = 0

    private func refreshPopoverIfOpen() {
        guard let pop = objc_getAssociatedObject(self, &HealthPillView.popKey) as? NSPopover, pop.isShown else { return }
        let size = pop.contentSize
        pop.contentViewController?.view = makePopoverView()
        pop.contentSize = size
    }

    private func makePopoverView() -> NSView {
        let root = FlippedView()
        root.wantsLayer = true
        root.layer?.backgroundColor = Theme.surface.cgColor
        var rows: [NSView] = []
        let header = makeHStack(spacing: 8, views: [
            makeSymbolView("waveform.path.ecg", size: 13, weight: .semibold, color: Theme.accent),
            makeLabel("Local model health", font: Theme.font(13.5, .semibold), color: Theme.text),
            spacer(),
            ButtonView(title: "Refresh", icon: "arrow.clockwise", style: .ghost) { [weak self] in self?.pollNow() },
        ])
        rows.append(header)
        rows.append(healthSection(qwen, isQwen: true))
        rows.append(healthSection(laguna, isQwen: false))
        let actions = makeHStack(spacing: 8, views: [
            ButtonView(title: "Copy diagnostics", icon: "doc.on.doc", style: .secondary) { [weak self] in
                guard let self else { return }
                let text = Self.diagnostics(self.qwen, self.laguna)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            },
            ButtonView(title: "Open logs", icon: "doc.text.magnifyingglass", style: .secondary) {
                let dir = Paths.dataDir.path
                NSWorkspace.shared.open(URL(fileURLWithPath: dir))
            },
        ])
        rows.append(actions)
        rows.append(makeLabel("Auto-refreshes every 3s · endpoints from Settings", font: Theme.font(10.5), color: Theme.textFaint))
        let stack = makeVStack(spacing: 10, views: rows)
        stack.pin(to: root, insets: NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14))
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        actions.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        for row in rows where row is CardView {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return root
    }

    private func healthSection(_ h: ServiceHealth, isQwen: Bool) -> NSView {
        let card = CardView(radius: 10, fill: Theme.surfaceMuted, border: Theme.border, shadow: false)
        let dot = NSView()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = (h.reachable ? Theme.success : Theme.danger).cgColor
        NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8)])
        let title = makeLabel(h.displayName, font: Theme.font(12.5, .semibold), color: Theme.text)
        let status = makeLabel(h.reachable ? "online" : "offline", font: Theme.font(10.5, .semibold),
                               color: h.reachable ? Theme.success : Theme.danger)
        let top = makeHStack(spacing: 7, views: [dot, title, status, spacer()])
        var rows: [NSView] = [top]
        if h.reachable {
            let sub = "\(h.model) · \(h.baseURL)"
            rows.append(makeLabel(sub, font: Theme.font(10.5, .regular, mono: true), color: Theme.textMuted))
            rows.append(makeLabel("active \(h.active)/\(max(1, h.concurrency)) · total \(h.totalRequests) · \(String(format: "%.1f", h.memoryGiB)) GiB",
                                  font: Theme.font(11), color: Theme.textSecondary))
            if !isQwen {
                if h.draftEnabled {
                    let rate = h.draftVerified > 0 ? String(format: "%.0f%%", h.draftRate * 100) : "—"
                    rows.append(makeLabel("DFlash \(h.draftFormat) · accepted \(h.draftAccepted)/\(h.draftVerified) (\(rate))",
                                          font: Theme.font(11), color: Theme.textSecondary))
                }
                rows.append(makeLabel("prefix cache \(h.cacheHits) hits · \(h.cacheEntries)/\(max(h.cacheCapacity, 0)) entries",
                                      font: Theme.font(11), color: Theme.textSecondary))
            }
        } else {
            rows.append(makeLabel("Not reachable at \(h.baseURL)", font: Theme.font(11), color: Theme.textMuted))
            if !h.error.isEmpty { rows.append(makeLabel(h.error, font: Theme.font(10.5), color: Theme.textFaint, lines: 2)) }
        }
        let stack = makeVStack(spacing: 4, views: rows)
        stack.pin(to: card, insets: NSEdgeInsets(top: 10, left: 11, bottom: 10, right: 11))
        top.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return card
    }

    private static func diagnostics(_ q: ServiceHealth, _ l: ServiceHealth) -> String {
        func line(_ h: ServiceHealth) -> String {
            if !h.reachable { return "\(h.displayName): offline at \(h.baseURL) \(h.error)" }
            return "\(h.displayName): \(h.model) | active \(h.active)/\(h.concurrency) | total \(h.totalRequests) | \(String(format: "%.1f", h.memoryGiB)) GiB | draft \(h.draftEnabled) \(h.draftAccepted)/\(h.draftVerified) \(h.draftFormat) | cache hits \(h.cacheHits) entries \(h.cacheEntries)/\(h.cacheCapacity)"
        }
        return line(q) + "\n" + line(l)
    }
}
