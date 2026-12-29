import AppKit
import Darwin
import QuartzCore

// MARK: - ANSI terminal emulator

enum TermColor: Equatable {
    case `default`
    case indexed(Int)
    case rgb(UInt8, UInt8, UInt8)
}

struct TermCell: Equatable {
    var ch: String = " "
    var fg: TermColor = .default
    var bg: TermColor = .default
    var bold = false
    var italic = false
    var underline = false
    var inverse = false
    var dim = false
}

struct TermAttributes {
    var fg: TermColor = .default
    var bg: TermColor = .default
    var bold = false
    var italic = false
    var underline = false
    var inverse = false
    var dim = false

    mutating func reset() { self = TermAttributes() }
}

final class TerminalEmulator {
    private(set) var cols: Int
    private(set) var rows: Int
    private(set) var grid: [[TermCell]]
    private(set) var scrollback: [[TermCell]] = []
    private(set) var cursorRow = 0
    private(set) var cursorCol = 0
    private(set) var cursorVisible = true
    private(set) var appCursorKeys = false
    var inAltScreen: Bool { mainState != nil }
    var autoWrap = true

    private var attr = TermAttributes()
    private var scrollTop = 0
    private var scrollBottom: Int
    private var wrapPending = false
    private var savedCursor: (Int, Int, TermAttributes)?
    private var mainState: (grid: [[TermCell]], row: Int, col: Int, attr: TermAttributes, top: Int, bottom: Int)?

    private enum ParseState { case ground, escape, csi, osc, oscEsc, charset }
    private var state: ParseState = .ground
    private var csiBuffer = ""

    init(cols: Int = 100, rows: Int = 30) {
        self.cols = max(10, cols)
        self.rows = max(4, rows)
        self.scrollBottom = self.rows - 1
        self.grid = TerminalEmulator.blankGrid(cols: self.cols, rows: self.rows)
    }

    private static func blankRow(_ cols: Int) -> [TermCell] { Array(repeating: TermCell(), count: cols) }
    private static func blankGrid(cols: Int, rows: Int) -> [[TermCell]] {
        (0..<rows).map { _ in blankRow(cols) }
    }

    func reset() {
        cols = max(10, cols); rows = max(4, rows)
        scrollBottom = rows - 1
        grid = Self.blankGrid(cols: cols, rows: rows)
        scrollback.removeAll()
        cursorRow = 0; cursorCol = 0; attr.reset(); scrollTop = 0; scrollBottom = rows - 1
        wrapPending = false; savedCursor = nil; state = .ground; csiBuffer = ""
        mainState = nil
        cursorVisible = true
    }

    func clearScrollback() {
        scrollback.removeAll()
    }

    func clearAll() {
        if let m = mainState {
            mainState = (Self.blankGrid(cols: cols, rows: rows), 0, 0, TermAttributes(), 0, rows - 1)
            _ = m
        } else {
            grid = Self.blankGrid(cols: cols, rows: rows)
            scrollback.removeAll()
        }
        cursorRow = 0; cursorCol = 0; wrapPending = false
    }

    private func resizedGrid(_ old: [[TermCell]], oldCols: Int, newCols: Int, newRows: Int) -> [[TermCell]] {
        var out = Self.blankGrid(cols: newCols, rows: newRows)
        let r = min(old.count, newRows)
        for y in 0..<r {
            let c = min(oldCols, newCols)
            for x in 0..<c { out[y][x] = old[y][x] }
        }
        return out
    }

    func resize(cols newCols: Int, rows newRows: Int) {
        let nc = max(10, newCols), nr = max(4, newRows)
        guard nc != cols || nr != rows else { return }
        if let m = mainState {
            mainState = (resizedGrid(m.grid, oldCols: cols, newCols: nc, newRows: nr),
                         min(m.row, nr - 1), min(m.col, nc - 1), m.attr,
                         min(m.top, nr - 1), min(m.bottom, nr - 1))
        }
        grid = resizedGrid(grid, oldCols: cols, newCols: nc, newRows: nr)
        cols = nc
        rows = nr
        cursorRow = min(cursorRow, rows - 1)
        cursorCol = min(cursorCol, cols - 1)
        scrollTop = 0
        scrollBottom = rows - 1
        wrapPending = false
    }

    // MARK: Input

    func feed(_ text: String) {
        for scalar in text.unicodeScalars { consume(scalar) }
    }

    private func consume(_ scalar: UnicodeScalar) {
        let v = scalar.value
        switch state {
        case .ground:
            switch v {
            case 0x1B: state = .escape
            case 0x0D: cursorCol = 0; wrapPending = false
            case 0x0A: lineFeed(); wrapPending = false
            case 0x08:
                if cursorCol > 0 { cursorCol -= 1 }
                wrapPending = false
            case 0x09:
                cursorCol = min(cols - 1, ((cursorCol / 8) + 1) * 8)
                wrapPending = false
            case 0x07, 0x00: break
            default:
                if v >= 32 { put(String(scalar)) }
            }
        case .escape:
            switch v {
            case 0x5B: state = .csi; csiBuffer = ""          // [
            case 0x5D: state = .osc                         // ]
            case 0x37: saveCursor(); state = .ground        // 7
            case 0x38: restoreCursor(); state = .ground     // 8
            case 0x4D: reverseIndex(); state = .ground      // M
            case 0x44: lineFeed(); state = .ground          // D
            case 0x45: cursorCol = 0; lineFeed(); state = .ground // E
            case 0x63: reset(); state = .ground             // c
            case 0x28, 0x29, 0x2A, 0x2B: state = .charset   // ( ) * +
            case 0x50, 0x5E, 0x5F, 0x58: state = .osc       // P ^ _ X
            default: state = .ground
            }
        case .charset:
            state = .ground
        case .csi:
            if v >= 0x40 && v <= 0x7E {
                handleCSI(buffer: csiBuffer, final: Character(scalar))
                state = .ground
                csiBuffer = ""
            } else if v >= 0x20 && v <= 0x3F {
                if csiBuffer.count < 128 { csiBuffer.append(Character(scalar)) }
            } else {
                state = .ground
                csiBuffer = ""
            }
        case .osc:
            if v == 0x07 { state = .ground }
            else if v == 0x1B { state = .oscEsc }
        case .oscEsc:
            if v == 0x5C { state = .ground }
            else if v == 0x1B { state = .oscEsc }
            else { state = .osc }
        }
    }

    private func currentCell(_ ch: String) -> TermCell {
        TermCell(ch: ch, fg: attr.fg, bg: attr.bg, bold: attr.bold, italic: attr.italic,
                 underline: attr.underline, inverse: attr.inverse, dim: attr.dim)
    }

    private func put(_ ch: String) {
        if wrapPending && autoWrap {
            cursorCol = 0
            lineFeed()
            wrapPending = false
        }
        if cursorRow >= 0 && cursorRow < rows && cursorCol >= 0 && cursorCol < cols {
            grid[cursorRow][cursorCol] = currentCell(ch)
        }
        if cursorCol >= cols - 1 {
            if autoWrap { wrapPending = true }
        } else {
            cursorCol += 1
        }
    }

    private func lineFeed() {
        if cursorRow == scrollBottom {
            scrollUp(1)
        } else if cursorRow < rows - 1 {
            cursorRow += 1
        }
    }

    private func reverseIndex() {
        if cursorRow == scrollTop {
            scrollDown(1)
        } else if cursorRow > 0 {
            cursorRow -= 1
        }
    }

    private func scrollUp(_ n: Int) {
        let count = max(1, n)
        for _ in 0..<count {
            let removed = grid.remove(at: scrollTop)
            if scrollTop == 0 && mainState == nil {
                scrollback.append(removed)
                if scrollback.count > 2000 { scrollback.removeFirst(scrollback.count - 2000) }
            }
            grid.insert(Self.blankRow(cols), at: scrollBottom)
        }
    }

    private func scrollDown(_ n: Int) {
        let count = max(1, n)
        for _ in 0..<count {
            grid.remove(at: scrollBottom)
            grid.insert(Self.blankRow(cols), at: scrollTop)
        }
    }

    private func saveCursor() {
        savedCursor = (cursorRow, cursorCol, attr)
    }

    private func restoreCursor() {
        if let s = savedCursor {
            cursorRow = min(max(0, s.0), rows - 1)
            cursorCol = min(max(0, s.1), cols - 1)
            attr = s.2
            wrapPending = false
        }
    }

    private func enterAltScreen() {
        guard mainState == nil else { return }
        mainState = (grid, cursorRow, cursorCol, attr, scrollTop, scrollBottom)
        grid = Self.blankGrid(cols: cols, rows: rows)
        cursorRow = 0; cursorCol = 0; scrollTop = 0; scrollBottom = rows - 1
        wrapPending = false
    }

    private func leaveAltScreen() {
        guard let m = mainState else { return }
        grid = m.grid
        cursorRow = min(m.row, rows - 1)
        cursorCol = min(m.col, cols - 1)
        attr = m.attr
        scrollTop = min(m.top, rows - 1)
        scrollBottom = min(m.bottom, rows - 1)
        mainState = nil
        wrapPending = false
    }

    // MARK: CSI

    private func handleCSI(buffer raw: String, final: Character) {
        var privateMode = false
        var body = raw
        if let first = body.first, first == "?" || first == ">" || first == "=" || first == "<" {
            if first == "?" { privateMode = true }
            body.removeFirst()
        }
        // Strip intermediates (e.g. space) after parameters.
        var paramString = body
        while let last = paramString.last, !(last.isNumber || last == ";") {
            paramString.removeLast()
        }
        let rawParts = paramString.isEmpty ? [] : paramString.split(separator: ";", omittingEmptySubsequences: false).map { String($0) }
        let params: [Int] = rawParts.map { Int($0) ?? 0 }

        func p(_ idx: Int, _ def: Int) -> Int {
            idx < params.count ? (params[idx] == 0 && def > 0 ? def : params[idx]) : def
        }

        switch final {
        case "m":
            applySGR(rawParts)
        case "A":
            cursorRow = max(scrollTop, cursorRow - max(1, p(0, 1))); wrapPending = false
        case "B":
            cursorRow = min(scrollBottom, cursorRow + max(1, p(0, 1))); wrapPending = false
        case "C":
            cursorCol = min(cols - 1, cursorCol + max(1, p(0, 1))); wrapPending = false
        case "D":
            cursorCol = max(0, cursorCol - max(1, p(0, 1))); wrapPending = false
        case "E":
            cursorRow = min(scrollBottom, cursorRow + max(1, p(0, 1))); cursorCol = 0; wrapPending = false
        case "F":
            cursorRow = max(scrollTop, cursorRow - max(1, p(0, 1))); cursorCol = 0; wrapPending = false
        case "G", "`":
            cursorCol = min(cols - 1, max(0, p(0, 1) - 1)); wrapPending = false
        case "d":
            cursorRow = min(rows - 1, max(0, p(0, 1) - 1)); wrapPending = false
        case "H", "f":
            let r = min(rows - 1, max(0, p(0, 1) - 1))
            let c = min(cols - 1, max(0, p(1, 1) - 1))
            cursorRow = r; cursorCol = c; wrapPending = false
        case "a":
            cursorCol = min(cols - 1, cursorCol + max(1, p(0, 1))); wrapPending = false
        case "J":
            eraseDisplay(params.first ?? 0)
        case "K":
            eraseLine(params.first ?? 0)
        case "L":
            insertLines(max(1, p(0, 1)))
        case "M":
            deleteLines(max(1, p(0, 1)))
        case "P":
            deleteChars(max(1, p(0, 1)))
        case "@":
            insertChars(max(1, p(0, 1)))
        case "X":
            eraseChars(max(1, p(0, 1)))
        case "S":
            scrollUp(max(1, p(0, 1)))
        case "T":
            scrollDown(max(1, p(0, 1)))
        case "r":
            let top = max(0, p(0, 1) - 1)
            let bottom = min(rows - 1, (params.count > 1 ? params[1] : rows) - 1)
            if bottom > top {
                scrollTop = top
                scrollBottom = bottom
                cursorRow = 0; cursorCol = 0
            }
        case "s":
            saveCursor()
        case "u":
            restoreCursor()
        case "h", "l":
            let on = final == "h"
            if privateMode {
                for mode in params {
                    switch mode {
                    case 25: cursorVisible = on
                    case 1: appCursorKeys = on
                    case 7: autoWrap = on
                    case 1049, 47, 1047:
                        if on { enterAltScreen() } else { leaveAltScreen() }
                    default: break
                    }
                }
            }
        case "n", "c", "t", "q", "b", "g":
            break
        default:
            break
        }
    }

    private func applySGR(_ parts: [String]) {
        if parts.isEmpty {
            attr.reset()
            return
        }
        let nums = parts.map { Int($0) ?? 0 }
        var i = 0
        while i < nums.count {
            let n = nums[i]
            switch n {
            case 0: attr.reset()
            case 1: attr.bold = true
            case 2: attr.dim = true
            case 3: attr.italic = true
            case 4: attr.underline = true
            case 7: attr.inverse = true
            case 22: attr.bold = false; attr.dim = false
            case 23: attr.italic = false
            case 24: attr.underline = false
            case 27: attr.inverse = false
            case 30...37: attr.fg = .indexed(n - 30)
            case 39: attr.fg = .default
            case 40...47: attr.bg = .indexed(n - 40)
            case 49: attr.bg = .default
            case 90...97: attr.fg = .indexed(8 + n - 90)
            case 100...107: attr.bg = .indexed(8 + n - 100)
            case 38, 48:
                let isFg = n == 38
                if i + 1 < nums.count {
                    let mode = nums[i + 1]
                    if mode == 5, i + 2 < nums.count {
                        let idx = nums[i + 2]
                        if isFg { attr.fg = .indexed(idx) } else { attr.bg = .indexed(idx) }
                        i += 2
                    } else if mode == 2, i + 4 < nums.count {
                        let r = UInt8(clamping: nums[i + 2]), g = UInt8(clamping: nums[i + 3]), b = UInt8(clamping: nums[i + 4])
                        if isFg { attr.fg = .rgb(r, g, b) } else { attr.bg = .rgb(r, g, b) }
                        i += 4
                    }
                }
            default:
                break
            }
            i += 1
        }
    }

    private func eraseDisplay(_ mode: Int) {
        switch mode {
        case 0:
            for x in cursorCol..<cols { grid[cursorRow][x] = TermCell() }
            if cursorRow + 1 < rows {
                for y in (cursorRow + 1)..<rows { grid[y] = Self.blankRow(cols) }
            }
        case 1:
            for x in 0...min(cursorCol, cols - 1) { grid[cursorRow][x] = TermCell() }
            if cursorRow > 0 {
                for y in 0..<cursorRow { grid[y] = Self.blankRow(cols) }
            }
        default:
            grid = Self.blankGrid(cols: cols, rows: rows)
            if mainState == nil { scrollback.removeAll() }
        }
    }

    private func eraseLine(_ mode: Int) {
        switch mode {
        case 0:
            for x in cursorCol..<cols { grid[cursorRow][x] = TermCell() }
        case 1:
            for x in 0...min(cursorCol, cols - 1) { grid[cursorRow][x] = TermCell() }
        default:
            grid[cursorRow] = Self.blankRow(cols)
        }
    }

    private func insertLines(_ n: Int) {
        guard cursorRow >= scrollTop && cursorRow <= scrollBottom else { return }
        let count = min(n, scrollBottom - cursorRow + 1)
        for _ in 0..<count {
            grid.remove(at: scrollBottom)
            grid.insert(Self.blankRow(cols), at: cursorRow)
        }
    }

    private func deleteLines(_ n: Int) {
        guard cursorRow >= scrollTop && cursorRow <= scrollBottom else { return }
        let count = min(n, scrollBottom - cursorRow + 1)
        for _ in 0..<count {
            grid.remove(at: cursorRow)
            grid.insert(Self.blankRow(cols), at: scrollBottom)
        }
    }

    private func deleteChars(_ n: Int) {
        guard cursorRow < rows else { return }
        let count = min(n, cols - cursorCol)
        if count <= 0 { return }
        var row = grid[cursorRow]
        row.removeSubrange(cursorCol..<(cursorCol + count))
        row.append(contentsOf: Array(repeating: TermCell(), count: count))
        grid[cursorRow] = row
    }

    private func insertChars(_ n: Int) {
        guard cursorRow < rows else { return }
        let count = min(n, cols - cursorCol)
        if count <= 0 { return }
        var row = grid[cursorRow]
        row.insert(contentsOf: Array(repeating: TermCell(), count: count), at: cursorCol)
        row.removeLast(count)
        grid[cursorRow] = row
    }

    private func eraseChars(_ n: Int) {
        guard cursorRow < rows else { return }
        let end = min(cols, cursorCol + n)
        if cursorCol < end {
            for x in cursorCol..<end { grid[cursorRow][x] = TermCell() }
        }
    }
}

// MARK: - PTY session

final class TerminalSession {
    private(set) var masterFD: Int32 = -1
    private(set) var childPID: pid_t = -1
    private var readSource: DispatchSourceRead?
    private var processSource: DispatchSourceProcess?
    private let queue = DispatchQueue(label: "trout.terminal.pty")
    var onData: ((Data) -> Void)?
    var onExit: (() -> Void)?
    private var closed = false

    init(cwd: String, cols: Int, rows: Int) throws {
        let shellPath = "/bin/zsh"
        let shellCStr = strdup(shellPath)!
        let cwdCStr = strdup(cwd)!
        let argStrings = [shellPath, "-f"]
        var args: [UnsafeMutablePointer<CChar>?] = argStrings.map { strdup($0) }
        args.append(nil)
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["TERM_PROGRAM"] = "Trout"
        env["PROMPT"] = "%F{75}trout%f %1~ %# "
        env["RPROMPT"] = ""
        let envStrings = env.map { "\($0.key)=\($0.value)" }
        var envp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) }
        envp.append(nil)

        var master: Int32 = 0
        var ws = winsize(ws_row: UInt16(max(1, rows)), ws_col: UInt16(max(1, cols)), ws_xpixel: 0, ws_ypixel: 0)
        var pid: pid_t = -1
        args.withUnsafeMutableBufferPointer { abuf in
            envp.withUnsafeMutableBufferPointer { ebuf in
                pid = forkpty(&master, nil, nil, &ws)
                if pid == 0 {
                    _ = chdir(cwdCStr)
                    _ = execve(shellCStr, abuf.baseAddress, ebuf.baseAddress)
                    _exit(127)
                }
            }
        }
        for ptr in args { free(ptr) }
        for ptr in envp { free(ptr) }
        free(shellCStr)
        free(cwdCStr)

        guard pid > 0 else {
            if master >= 0 { _ = close(master) }
            throw NSError(domain: "Terminal", code: 2, userInfo: [NSLocalizedDescriptionKey: "forkpty failed: \(String(cString: strerror(errno)))"])
        }
        masterFD = master
        childPID = pid
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL, 0) | O_NONBLOCK)

        let src = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        src.setEventHandler { [weak self] in
            guard let self, self.masterFD >= 0 else { return }
            var buf = [UInt8](repeating: 0, count: 8192)
            let n = read(self.masterFD, &buf, buf.count)
            if n > 0 {
                let data = Data(buf[0..<n])
                DispatchQueue.main.async { self.onData?(data) }
            } else if n == 0 {
                DispatchQueue.main.async { self.onExit?() }
            }
        }
        src.setCancelHandler {
            if master >= 0 { _ = Darwin.close(master) }
        }
        readSource = src
        src.resume()

        let psrc = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        psrc.setEventHandler { [weak self] in
            var status: Int32 = 0
            _ = waitpid(pid, &status, WNOHANG)
            DispatchQueue.main.async { self?.onExit?() }
            psrc.cancel()
        }
        processSource = psrc
        psrc.resume()

    }

    deinit {
        shutdown()
    }

    func send(_ text: String) {
        guard masterFD >= 0 else { return }
        let data = Data(text.utf8)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count && masterFD >= 0 {
                let n = write(masterFD, base.advanced(by: offset), raw.count - offset)
                if n > 0 {
                    offset += n
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    usleep(800)
                } else if errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }

    func resize(cols: Int, rows: Int) {
        guard masterFD >= 0 else { return }
        var ws = winsize(ws_row: UInt16(max(1, rows)), ws_col: UInt16(max(1, cols)), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(masterFD, UInt(TIOCSWINSZ), &ws)
        if childPID > 0 { _ = kill(childPID, SIGWINCH) }
    }

    func shutdown() {
        guard !closed else { return }
        closed = true
        let pid = childPID
        if pid > 0 {
            _ = kill(-pid, SIGHUP)
            _ = kill(pid, SIGHUP)
            for _ in 0..<20 {
                var status: Int32 = 0
                let r = waitpid(pid, &status, WNOHANG)
                if r == pid || r < 0 { break }
                usleep(5_000)
            }
        }
        readSource?.cancel()
        readSource = nil
        processSource?.cancel()
        processSource = nil
        masterFD = -1
    }
}

// MARK: - Rendering helpers

enum TerminalPalette {
    static let background = NSColor(hex: 0x0F141E)
    static let foreground = NSColor(hex: 0xDCE4F2)
    static let cursor = NSColor(hex: 0x6D8BFF)
    static let defaultPalette: [NSColor] = [
        NSColor(hex: 0x1C2230), NSColor(hex: 0xF07178), NSColor(hex: 0x7FD99A), NSColor(hex: 0xE5C07B),
        NSColor(hex: 0x7AA2F7), NSColor(hex: 0xBB9AF7), NSColor(hex: 0x7DD3FC), NSColor(hex: 0xC9D4E5),
        NSColor(hex: 0x4B5568), NSColor(hex: 0xFF8B92), NSColor(hex: 0x9AE6B4), NSColor(hex: 0xF4D69B),
        NSColor(hex: 0x9BB8FF), NSColor(hex: 0xD3B8FF), NSColor(hex: 0xA5E4FF), NSColor(hex: 0xFFFFFF),
    ]

    static func color(_ c: TermColor, isBackground: Bool) -> NSColor? {
        switch c {
        case .default: return nil
        case .rgb(let r, let g, let b):
            return NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        case .indexed(let n):
            if n < 0 { return nil }
            if n < 16 { return defaultPalette[n] }
            if n < 232 {
                let v = n - 16
                let levels: [CGFloat] = [0, 95, 135, 175, 215, 255]
                let r = levels[(v / 36) % 6] / 255
                let g = levels[(v / 6) % 6] / 255
                let b = levels[v % 6] / 255
                return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
            }
            let gray = CGFloat(8 + (n - 232) * 10) / 255
            return NSColor(srgbRed: gray, green: gray, blue: gray, alpha: 1)
        }
    }
}

// MARK: - Terminal view

final class TerminalView: NSView {
    let emulator = TerminalEmulator(cols: 100, rows: 30)
    private var session: TerminalSession?
    private let scrollView = NSScrollView()
    private let textView = NSTextView()
    private let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    private let boldFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold)
    private let italicFont: NSFont
    private let lineHeight: CGFloat
    private let charWidth: CGFloat
    private var pendingData = Data()
    private var lastCols = 0
    private var lastRows = 0
    private var started = false
    private let cwd: String
    var onFocusChange: ((Bool) -> Void)?
    var onEscape: (() -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(cwd: String) {
        self.cwd = cwd
        self.italicFont = NSFontManager.shared.convert(NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular),
                                                       toHaveTrait: .italicFontMask)
        let probe = ("M" as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)])
        self.charWidth = max(6, probe.width)
        let asc = font.ascender, desc = font.descender
        self.lineHeight = ceil(asc - desc + 4)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = TerminalPalette.background.cgColor

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = true
        scrollView.backgroundColor = TerminalPalette.background
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainerInset = NSSize(width: 12, height: 10)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.autoresizingMask = [.width]
        scrollView.documentView = textView
        addSubview(scrollView)
        scrollView.pin(to: self)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && !started {
            started = true
            startSession()
        }
    }

    private func startSession() {
        let cols = max(20, Int((max(200, bounds.width) - 24) / charWidth))
        let rows = max(6, Int((max(120, bounds.height) - 20) / lineHeight))
        emulator.resize(cols: cols, rows: rows)
        lastCols = cols; lastRows = rows
        do {
            let s = try TerminalSession(cwd: cwd, cols: cols, rows: rows)
            s.onData = { [weak self] data in self?.handleData(data) }
            s.onExit = { [weak self] in self?.render() }
            session = s
            session?.resize(cols: cols, rows: rows)
        } catch {
            emulator.feed("Failed to start shell: \(error.localizedDescription)\r\n")
            render()
        }
    }

    private func handleData(_ data: Data) {
        pendingData.append(data)
        while !pendingData.isEmpty {
            if let s = String(data: pendingData, encoding: .utf8) {
                emulator.feed(s)
                pendingData.removeAll()
                break
            }
            var decoded = false
            for cut in stride(from: min(3, pendingData.count), through: 1, by: -1) {
                let prefix = pendingData.prefix(pendingData.count - cut)
                if let s = String(data: prefix, encoding: .utf8) {
                    emulator.feed(s)
                    pendingData.removeFirst(prefix.count)
                    decoded = true
                    break
                }
            }
            if !decoded { break }
        }
        render()
    }

    func shutdown() {
        session?.shutdown()
        session = nil
    }

    func renderNow() {
        render()
    }

    func sendText(_ text: String) {
        send(text)
    }

    override func layout() {
        super.layout()
        let cols = max(20, Int((bounds.width - 24) / charWidth))
        let rows = max(6, Int((bounds.height - 20) / lineHeight))
        if cols != lastCols || rows != lastRows {
            lastCols = cols; lastRows = rows
            emulator.resize(cols: cols, rows: rows)
            session?.resize(cols: cols, rows: rows)
            render()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    override func becomeFirstResponder() -> Bool {
        onFocusChange?(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        onFocusChange?(false)
        return true
    }

    private func send(_ text: String) {
        session?.send(text)
    }

    @objc func copy(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(textView.string, forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        if let s = NSPasteboard.general.string(forType: .string) {
            send(s.replacingOccurrences(of: "\n", with: "\r"))
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": copy(nil); return true
            case "v": paste(nil); return true
            case "k": emulator.clearAll(); render(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags
        if mods.contains(.command) {
            if performKeyEquivalent(with: event) { return }
            return
        }
        if mods.contains(.control), event.keyCode == 8 { // Ctrl-C (robust even if chars is empty)
            send("\u{3}")
            return
        }
        if mods.contains(.control), let chars = event.charactersIgnoringModifiers?.lowercased(), let first = chars.first {
            let v = first.unicodeScalars.first?.value ?? 0
            if v >= 97 && v <= 122 {
                send(String(UnicodeScalar(v - 96)!))
                return
            }
            if first == " " { send("\u{00}"); return }
            if first == "[" { send("\u{1B}"); return }
            if first == "\\" { send("\u{1C}"); return }
            if first == "]" { send("\u{1D}"); return }
        }
        switch event.keyCode {
        case 36, 76: send("\r"); return
        case 48: send("\t"); return
        case 51: send("\u{7F}"); return
        case 53:
            // Esc closes the Trout terminal overlay; Option-Esc still sends a
            // raw ESC byte to the PTY for editors/TUIs that need it.
            if mods.contains(.option) { send("\u{1B}") } else { onEscape?() }
            return
        case 117: send("\u{1B}[3~"); return
        case 115: send("\u{1B}[H"); return
        case 119: send("\u{1B}[F"); return
        case 116: send("\u{1B}[5~"); return
        case 121: send("\u{1B}[6~"); return
        case 123: send(emulator.appCursorKeys ? "\u{1B}OD" : "\u{1B}[D"); return
        case 124: send(emulator.appCursorKeys ? "\u{1B}OC" : "\u{1B}[C"); return
        case 125: send(emulator.appCursorKeys ? "\u{1B}OB" : "\u{1B}[B"); return
        case 126: send(emulator.appCursorKeys ? "\u{1B}OA" : "\u{1B}[A"); return
        default: break
        }
        if let chars = event.characters, !chars.isEmpty {
            send(chars)
        }
    }

    private func render() {
        let cursorLine: Int?
        if emulator.cursorVisible {
            cursorLine = emulator.inAltScreen ? emulator.cursorRow : (emulator.scrollback.count + emulator.cursorRow)
        } else {
            cursorLine = nil
        }
        let para = NSMutableParagraphStyle()
        para.minimumLineHeight = lineHeight
        para.maximumLineHeight = lineHeight
        para.lineBreakMode = .byClipping

        let output = NSMutableAttributedString()
        let allLineCount = emulator.scrollback.count + emulator.rows
        var renderedLines = 0
        for lineIndex in 0..<allLineCount {
            let isGridLine = lineIndex >= emulator.scrollback.count
            let cells = isGridLine ? emulator.grid[lineIndex - emulator.scrollback.count] : emulator.scrollback[lineIndex]
            var lastNeeded = -1
            for (x, cell) in cells.enumerated() {
                if cell.ch != " " || cell.bg != .default || cell.inverse || cell.underline {
                    lastNeeded = x
                }
            }
            if cursorLine == lineIndex {
                lastNeeded = max(lastNeeded, emulator.cursorCol)
            }
            if !isGridLine && lastNeeded < 0 {
                // Keep a single empty line in scrollback.
                output.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: para]))
                renderedLines += 1
                continue
            }
            if isGridLine {
                // Render the whole width so full-screen backgrounds paint cleanly.
                lastNeeded = emulator.cols - 1
            }
            let end = min(cells.count - 1, max(0, lastNeeded))
            if end >= 0 {
                for x in 0...end {
                    let cell = cells[x]
                    let isCursor = (cursorLine == lineIndex && emulator.cursorCol == x)
                    appendCell(cell, isCursor: isCursor, to: output, paragraph: para)
                }
            }
            if lineIndex < allLineCount - 1 {
                output.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: para]))
            }
            renderedLines += 1
        }
        textView.textStorage?.setAttributedString(output)
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        let usedHeight = textView.layoutManager?.usedRect(for: textView.textContainer!).height ?? 0
        let clipHeight = scrollView.contentView.bounds.height
        let y = max(0, usedHeight + 20 - clipHeight)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func appendCell(_ cell: TermCell, isCursor: Bool, to out: NSMutableAttributedString, paragraph: NSParagraphStyle) {
        var fgColor = TerminalPalette.color(cell.fg, isBackground: false) ?? TerminalPalette.foreground
        var bgColor = TerminalPalette.color(cell.bg, isBackground: true)
        if cell.inverse {
            let newFG = bgColor ?? TerminalPalette.background
            let newBG = fgColor
            fgColor = newFG
            bgColor = newBG
        }
        if cell.dim { fgColor = fgColor.withAlphaComponent(0.65) }
        if isCursor {
            fgColor = TerminalPalette.background
            bgColor = TerminalPalette.cursor
        }
        let f: NSFont = cell.bold ? boldFont : (cell.italic ? italicFont : font)
        var attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: fgColor, .paragraphStyle: paragraph]
        if let bgColor { attrs[.backgroundColor] = bgColor }
        if cell.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        out.append(NSAttributedString(string: cell.ch.isEmpty ? " " : cell.ch, attributes: attrs))
    }
}

// MARK: - Dark terminal chrome

final class TerminalPillButton: NSView {
    private let onClick: () -> Void
    private let label: NSTextField
    private let iconView: NSImageView?
    private var hovering = false
    private var tracking: NSTrackingArea?

    init(title: String, icon: String? = nil, onClick: @escaping () -> Void) {
        self.onClick = onClick
        self.label = makeLabel(title, font: Theme.font(11.5, .medium), color: NSColor(hex: 0xC7D2E4))
        self.iconView = icon.map { makeSymbolView($0, size: 10.5, weight: .semibold, color: NSColor(hex: 0xC7D2E4)) }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 7
        let views: [NSView] = iconView.map { [$0, label] } ?? [label]
        let stack = makeHStack(spacing: 5, views: views)
        stack.pin(to: self, insets: NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8))
        if let iconView {
            NSLayoutConstraint.activate([iconView.widthAnchor.constraint(equalToConstant: 12),
                                         iconView.heightAnchor.constraint(equalToConstant: 12)])
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { layer?.backgroundColor = NSColor(hex: 0x232C3D).cgColor }
    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = NSColor.clear.cgColor }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// The dark, rounded terminal card shown over the content area. It keeps the
/// app's quiet aesthetic but adds the small refinements a terminal deserves.
final class TerminalOverlayView: NSView {
    private let model: AppModel
    private let card = NSView()
    private let terminal: TerminalView
    private let pathLabel: NSTextField

    override var isFlipped: Bool { true }

    init(model: AppModel, cwd: String, title: String) {
        self.model = model
        self.terminal = TerminalView(cwd: cwd)
        self.pathLabel = makeLabel(cwd, font: Theme.font(11, .regular, mono: true), color: NSColor(hex: 0x8B98AD))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        wantsLayer = true
        layer?.backgroundColor = Theme.windowBg.withAlphaComponent(0.82).cgColor

        card.translatesAutoresizingMaskIntoConstraints = true
        card.wantsLayer = true
        card.layer?.backgroundColor = TerminalPalette.background.cgColor
        card.layer?.cornerRadius = 16
        card.layer?.cornerCurve = .continuous
        card.layer?.borderColor = NSColor(hex: 0x2A3345).cgColor
        card.layer?.borderWidth = 1
        card.layer?.masksToBounds = true
        card.layer?.shadowColor = NSColor.black.cgColor
        card.layer?.shadowOpacity = 0.22
        card.layer?.shadowRadius = 22
        card.layer?.shadowOffset = CGSize(width: 0, height: 10)
        addSubview(card)

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.wantsLayer = true
        header.layer?.backgroundColor = NSColor(hex: 0x151B27).cgColor
        card.addSubview(header)

        let dots = NSStackView()
        dots.orientation = .horizontal
        dots.spacing = 6
        dots.translatesAutoresizingMaskIntoConstraints = false
        for hex in [0xE06C75, 0xE5C07B, 0x98C379] {
            let dot = NSView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 5
            dot.layer?.backgroundColor = NSColor(hex: UInt32(hex), alpha: 0.85).cgColor
            NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 10), dot.heightAnchor.constraint(equalToConstant: 10)])
            dots.addArrangedSubview(dot)
        }
        let titleLabel = makeLabel(title, font: Theme.font(12.5, .semibold), color: NSColor(hex: 0xE4EBF7))
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let clearButton = TerminalPillButton(title: "Clear", icon: "eraser") { [weak self] in
            self?.terminal.emulator.clearAll()
            self?.terminal.renderNow()
        }
        let closeButton = TerminalPillButton(title: "Close", icon: "xmark") { [weak model] in
            model?.closeTerminal()
        }
        closeButton.toolTip = "Close terminal (Esc)"
        let headerRow = makeHStack(spacing: 10, views: [dots, titleLabel, pathLabel, spacer(), clearButton, closeButton])
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerRow)
        let line = NSView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor(hex: 0x222B3B).cgColor
        header.addSubview(line)

        terminal.onFocusChange = { [weak self] focused in
            self?.card.layer?.borderColor = (focused ? Theme.accent.withAlphaComponent(0.75) : NSColor(hex: 0x2A3345)).cgColor
            self?.card.layer?.borderWidth = focused ? 1.3 : 1
        }
        terminal.onEscape = { [weak model] in model?.closeTerminal() }
        terminal.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(terminal)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            header.topAnchor.constraint(equalTo: card.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 38),
            headerRow.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            headerRow.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            headerRow.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            line.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
            terminal.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            terminal.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            terminal.topAnchor.constraint(equalTo: header.bottomAnchor),
            terminal.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])

        DispatchQueue.main.async { [weak self] in self?.focus() }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let inset: CGFloat = 16
        card.frame = bounds.insetBy(dx: inset, dy: inset)
    }

    func focus() {
        window?.makeFirstResponder(terminal)
    }

    func shutdown() {
        terminal.shutdown()
    }

    func sendText(_ text: String) {
        terminal.sendText(text)
    }
}
