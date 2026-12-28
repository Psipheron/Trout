import Darwin
import Foundation

struct VoiceEvent: Decodable {
    var type: String
    var text: String?
    var state: String?
    var message: String?
    var rms: Double?
    var low: Double?
    var mid: Double?
    var high: Double?
    var backend: String?
    var capabilities: [String]?

    enum CodingKeys: String, CodingKey {
        case type, text, state, message, rms, low, mid, high, backend
        case capabilities = "caps"
    }
}

struct VoiceLevels: Equatable {
    var rms: Double = 0
    var low: Double = 0
    var mid: Double = 0
    var high: Double = 0
}

enum VoiceError: LocalizedError {
    case helperNotFound
    case launch(String)
    case timeout(String, String)
    case socket(String)

    var errorDescription: String? {
        switch self {
        case .helperNotFound:
            return "voice helper trout-voice not found — build it with `cd voice && swift build -c release`, or set TROUT_VOICE_BIN"
        case .launch(let m): return "start voice helper: \(m)"
        case .timeout(let path, let log):
            return "voice helper did not open \(path); see \(log)"
        case .socket(let m): return m
        }
    }
}

/// Minimal line-oriented Unix domain socket client using GCD.
final class UnixLineSocket {
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "trout.voice.socket")
    private var buffer = Data()
    private let writeLock = NSLock()

    var onLine: ((String) -> Void)?
    var onClose: (() -> Void)?

    func connect(path: String) throws {
        close()
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else { throw VoiceError.socket(String(cString: strerror(errno))) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= maxLen else {
            Darwin.close(sock)
            throw VoiceError.socket("voice socket path is too long")
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
                for (i, b) in bytes.enumerated() { dst[i] = b }
            }
        }
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(sock, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let err = String(cString: strerror(errno))
            Darwin.close(sock)
            throw VoiceError.socket("voice daemon at \(path): \(err)")
        }
        fd = sock
        let src = DispatchSource.makeReadSource(fileDescriptor: sock, queue: queue)
        src.setEventHandler { [weak self] in self?.readAvailable() }
        src.setCancelHandler {
            Darwin.close(sock)
        }
        source = src
        src.resume()
    }

    private func readAvailable() {
        guard fd >= 0 else { return }
        var chunk = [UInt8](repeating: 0, count: 8192)
        let n = Darwin.read(fd, &chunk, chunk.count)
        if n > 0 {
            buffer.append(contentsOf: chunk[0..<n])
            while let idx = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: buffer.startIndex..<idx)
                buffer.removeSubrange(buffer.startIndex...idx)
                if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
                    onLine?(line)
                }
            }
        } else if n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR) {
            let callback = onClose
            close()
            callback?()
        }
    }

    func send(_ line: String) throws {
        let currentFD = fd
        guard currentFD >= 0 else { throw VoiceError.socket("voice helper is not connected") }
        var data = Data(line.utf8)
        data.append(0x0A)
        writeLock.lock()
        defer { writeLock.unlock() }
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(currentFD, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw VoiceError.socket(String(cString: strerror(errno)))
                }
                offset += n
            }
        }
    }

    func close() {
        fd = -1
        if let source {
            source.cancel()
            self.source = nil
        }
        buffer.removeAll()
    }
}

/// Connects to (and spawns when needed) the local trout-voice sidecar. The app
/// launches the helper with `--hotkey off`: dictation is driven by the app's
/// own bottom-of-screen animation instead of the small floating pill.
final class VoiceClient {
    private let socket = UnixLineSocket()
    private var spawnProcess: Process?
    var onEvent: ((VoiceEvent) -> Void)?
    var onDisconnect: ((String) -> Void)?

    var isConnected: Bool { socketFDConnected }

    private var socketFDConnected: Bool {
        // send a ping is the only reliable probe; we track connection with a flag
        connected
    }
    private var connected = false

    static func defaultBinaryPath() -> String? {
        let env = ProcessInfo.processInfo.environment["TROUT_VOICE_BIN"]?.trimmingCharacters(in: .whitespaces)
        if let env, !env.isEmpty {
            let path = Paths.expandPath(env)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        var roots: [URL] = []
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            roots.append(exe.deletingLastPathComponent())
        }
        roots.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
        let relatives = [
            "trout-voice",
            "voice/.build/release/trout-voice",
            "voice/.build/debug/trout-voice",
            ".build/release/trout-voice",
            ".build/debug/trout-voice",
        ]
        for root in roots {
            var cursor = root
            for _ in 0..<7 {
                for rel in relatives {
                    let candidate = cursor.appendingPathComponent(rel).path
                    if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
                }
                let parent = cursor.deletingLastPathComponent()
                if parent.path == cursor.path { break }
                cursor = parent
            }
        }
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in pathEnv.split(separator: ":") {
            let candidate = String(dir) + "/trout-voice"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    func connectOrLaunch(config: Config, force: Bool = false) throws {
        disconnect()
        let socketPath = config.socketPath
        if force {
            // Politely ask an existing helper to exit before relaunching.
            stopExistingHelper(socketPath: socketPath)
        }
        if (try? connect(path: socketPath)) != nil {
            return
        }
        let binary: String
        if let custom = Optional(config.voiceBinary.trimmingCharacters(in: .whitespaces)), !custom.isEmpty {
            let expanded = Paths.expandPath(custom)
            guard FileManager.default.isExecutableFile(atPath: expanded) else { throw VoiceError.helperNotFound }
            binary = expanded
        } else {
            guard let found = Self.defaultBinaryPath() else { throw VoiceError.helperNotFound }
            binary = found
        }
        try? FileManager.default.createDirectory(at: URL(fileURLWithPath: socketPath).deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: socketPath) {
            try? FileManager.default.removeItem(atPath: socketPath)
        }
        let logPath = socketPath + ".log"
        let logURL = URL(fileURLWithPath: logPath)
        if !FileManager.default.fileExists(atPath: logPath) {
            FileManager.default.createFile(atPath: logPath, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: logURL)
        try? handle.seekToEnd()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        let backend = config.voiceBackend.isEmpty ? "kokoro" : config.voiceBackend
        let voice = config.voiceName.isEmpty ? (backend == "kokoro" ? "am_puck" : "alba") : config.voiceName
        proc.arguments = ["--socket", socketPath, "--backend", backend, "--voice", voice, "--hotkey", "off"]
        proc.standardOutput = handle
        proc.standardError = handle
        proc.standardInput = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            try? handle.close()
            throw VoiceError.launch(error.localizedDescription)
        }
        spawnProcess = proc
        let deadline = Date().addingTimeInterval(10)
        var lastError: Error?
        while Date() < deadline {
            do {
                try connect(path: socketPath)
                return
            } catch {
                lastError = error
                Thread.sleep(forTimeInterval: 0.12)
            }
        }
        _ = lastError
        throw VoiceError.timeout(socketPath, logPath)
    }

    private func stopExistingHelper(socketPath: String) {
        let temp = UnixLineSocket()
        try? temp.connect(path: socketPath)
        try? temp.send(#"{"type":"shutdown"}"#)
        temp.close()
        let deadline = Date().addingTimeInterval(2.0)
        while FileManager.default.fileExists(atPath: socketPath) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.08)
        }
        if FileManager.default.fileExists(atPath: socketPath) {
            try? FileManager.default.removeItem(atPath: socketPath)
        }
    }

    private func connect(path: String) throws {
        socket.onLine = { [weak self] line in
            guard let data = line.data(using: .utf8),
                  let event = try? JSONDecoder().decode(VoiceEvent.self, from: data) else { return }
            self?.connected = true
            DispatchQueue.main.async { self?.onEvent?(event) }
        }
        socket.onClose = { [weak self] in
            self?.connected = false
            DispatchQueue.main.async { self?.onDisconnect?("voice helper disconnected") }
        }
        try socket.connect(path: path)
        connected = true
    }

    func disconnect() {
        connected = false
        socket.onLine = nil
        socket.onClose = nil
        socket.close()
    }

    private func send(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let line = String(data: data, encoding: .utf8) else { return }
        try socket.send(line)
    }

    func speak(_ text: String, voice: String? = nil) throws {
        var obj: [String: Any] = ["type": "speak", "text": text]
        if let voice, !voice.isEmpty { obj["voice"] = voice }
        try send(obj)
    }

    func speakEnd() throws { try send(["type": "speak_end"]) }
    func stop() throws { try send(["type": "stop"]) }
    func listen(_ enabled: Bool) throws { try send(["type": "listen", "enabled": enabled]) }
    func ping() throws { try send(["type": "ping"]) }
    func dictateStart() throws { try send(["type": "dictate_start"]) }
    func dictateEnd() throws { try send(["type": "dictate_end"]) }
}
