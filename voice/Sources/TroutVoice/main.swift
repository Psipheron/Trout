import AVFoundation
import AppKit
import CAVExceptionGuard
import Darwin
import FluidAudio
import Foundation

// trout-voice: a small, local audio sidecar for Trout's Conductor tab.
//
// Trout (Go) owns the conversation, task/calendar tools, and cloud LLM calls.
// This process owns the microphone, Parakeet Unified streaming ASR, and PocketTTS, and
// speaks a newline-delimited JSON protocol over a Unix domain socket:
//
//   Swift -> Go  {"type":"partial","text":"..."}
//                {"type":"eou","text":"..."}
//                {"type":"status","state":"listening","message":"..."}
//                {"type":"ready","state":"listening","message":"..."}
//                {"type":"dictate","state":"recording|processing|idle"}
//                {"type":"hotkey","state":"ready","text":"f8","message":"F8"}
//                {"type":"spoken"}
//                {"type":"error","message":"..."}
//
// The global dictation hotkey lives here because a terminal UI cannot register
// system-wide shortcuts or draw an always-on-top window. Holding it opens a
// text-free waveform overlay and records; releasing it hides the overlay and
// emits one "eou" so Trout answers by voice alone.
//
//   Go -> Swift  {"type":"speak","text":"..."}
//                {"type":"speak_end"}
//                {"type":"stop"}
//                {"type":"listen","enabled":true}
//                {"type":"ping"}
//                {"type":"shutdown"}
//
// Everything stays on-device: no audio and no transcript leaves this machine
// until Trout sends a finalized transcript to the configured LLM provider.

func vlog(_ message: String) {
    let line = "[trout-voice] \(message)\n"
    FileHandle.standardError.write(Data(line.utf8))
}

// MARK: - wire protocol

struct WireEvent: Codable {
    let type: String
    var text: String?
    var state: String?
    var message: String?
    var rms: Float?
    var low: Float?
    var mid: Float?
    var high: Float?
    var backend: String?
    var caps: [String]?
}

struct Incoming: Decodable {
    let type: String
    var text: String?
    var enabled: Bool?
    var voice: String?
}

// MARK: - Unix socket server

enum SocketError: Error, CustomStringConvertible {
    case pathTooLong
    case bind(String)
    case listen(String)

    var description: String {
        switch self {
        case .pathTooLong: return "voice socket path is too long"
        case .bind(let message): return "bind voice socket: \(message)"
        case .listen(let message): return "listen voice socket: \(message)"
        }
    }
}

final class VoiceSocketServer: @unchecked Sendable {
    private let path: String
    private let queue = DispatchQueue(label: "trout-voice.socket")
    private var listenFD: Int32 = -1
    private var sources: [Int32: DispatchSourceRead] = [:]
    private var buffers: [Int32: Data] = [:]
    private let clientsLock = NSLock()
    private var clientCount = 0

    var onLine: ((String) -> Void)?
    var onClient: (() -> Void)?
    var onNoClients: (() -> Void)?

    // Dictation is only useful while Trout is attached to answer it.
    var hasClients: Bool {
        clientsLock.lock()
        defer { clientsLock.unlock() }
        return clientCount > 0
    }

    init(path: String) {
        self.path = path
    }

    func start() throws {
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw SocketError.bind(String(cString: strerror(errno)))
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPath = MemoryLayout.size(ofValue: addr.sun_path)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= maxPath else {
            close(fd)
            throw SocketError.pathTooLong
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: maxPath) { dst in
                for (i, byte) in bytes.enumerated() {
                    dst[i] = byte
                }
            }
        }

        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length)
            }
        }
        guard bound == 0 else {
            let message = String(cString: strerror(errno))
            close(fd)
            throw SocketError.bind(message)
        }
        chmod(path, 0o600)

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        guard Darwin.listen(fd, 8) == 0 else {
            let message = String(cString: strerror(errno))
            close(fd)
            unlink(path)
            throw SocketError.listen(message)
        }
        listenFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptConnections() }
        source.setCancelHandler { close(fd) }
        source.resume()
        sources[fd] = source
        vlog("listening on \(path)")
    }

    func shutdown() -> Never {
        // Called from the socket queue. Do not queue.sync here: that would
        // deadlock on the queue already handling this command.
        unlink(path)
        exit(0)
    }

    func emit(_ event: WireEvent) {
        queue.async {
            guard var line = try? JSONEncoder().encode(event) else { return }
            line.append(0x0a)
            for fd in self.sources.keys where fd != self.listenFD {
                self.writeAll(fd, data: line)
            }
        }
    }

    private func acceptConnections() {
        while true {
            let fd = accept(listenFD, nil, nil)
            if fd < 0 { break }

            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

            buffers[fd] = Data()
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.readClient(fd) }
            source.setCancelHandler { close(fd) }
            source.resume()
            sources[fd] = source
            clientsLock.lock()
            clientCount += 1
            clientsLock.unlock()
            vlog("trout connected")
            onClient?()
        }
    }

    private func readClient(_ fd: Int32) {
        var chunk = [UInt8](repeating: 0, count: 8192)
        let count = recv(fd, &chunk, chunk.count, 0)
        if count <= 0 {
            disconnect(fd)
            return
        }
        buffers[fd, default: Data()].append(contentsOf: chunk[0..<count])

        while let buffer = buffers[fd], let newline = buffer.firstIndex(of: 0x0a) {
            let lineData = buffer[buffer.startIndex..<newline]
            buffers[fd] = Data(buffer[buffer.index(after: newline)...])
            if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
                onLine?(line)
            }
        }
    }

    private func disconnect(_ fd: Int32) {
        sources[fd]?.cancel()
        sources.removeValue(forKey: fd)
        buffers.removeValue(forKey: fd)
        clientsLock.lock()
        clientCount = max(0, clientCount - 1)
        clientsLock.unlock()
        vlog("trout disconnected")
        if sources.keys.allSatisfy({ $0 == listenFD }) {
            // No Trout attached: stop holding the microphone open.
            onNoClients?()
        }
    }

    private func writeAll(_ fd: Int32, data: Data) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = send(fd, base.advanced(by: offset), raw.count - offset, 0)
                if written <= 0 { break }
                offset += written
            }
        }
    }
}

// MARK: - voice service

struct SpeechItem {
    let text: String
    let voice: String?
    let queuedAt: Date
}

final class VoiceService: @unchecked Sendable {
    private let server: VoiceSocketServer
    // Parakeet Unified 0.6B streaming [70,7,7] = 1.12 s latency: English with
    // punctuation/capitalization and much stronger accuracy than the previous
    // 120M EOU model. End-of-utterance is detected from mic energy below.
    private let asr = StreamingUnifiedAsrManager(
        config: UnifiedConfig(leftFrames: 70, chunkFrames: 7, rightFrames: 7)
    )
    private let pocketTTS: PocketTtsManager?
    private let kokoroTTS: KokoroAneManager?
    private let backend: String
    private let defaultVoice: String

    private let audioQueue = DispatchQueue(label: "trout-voice.audio")
    private let micLock = NSLock()
    private var micEnabled = false
    private let levelLogLock = NSLock()
    private var levelLogged = false

    // Metering for the floating waveform. The microphone and TTS output use
    // separate analyzers because their taps run on different audio threads.
    private let micAnalyzer = AudioWaveformAnalyzer(fftSize: 1024)
    private let outputAnalyzer = AudioWaveformAnalyzer(fftSize: 1024)
    private let meterLock = NSLock()
    private var meterSpeaking = false

    // The dictation hotkey is the only thing allowed to own the microphone
    // while it records. Trout's tab switches still arrive over the socket; they
    // are ignored mid-dictation so a pause cannot cut an answer short.
    private enum DictationState { case idle, recording, stopping }
    private let dictationLock = NSLock()
    private var dictationState: DictationState = .idle
    private var micBeforeDictation = false
    private var hotkeySpec = ""
    private var hotkeyLabel = ""
    private var hotkeyAvailable = true
    var overlay: DictationOverlayController?

    // The ASR pump consumes one audio buffer at a time. These counters let the
    // hotkey wait for the pump to catch up before it rebuilds or finalizes the
    // recognizer, so no earlier audio leaks into the new dictation.
    private let pumpLock = NSLock()
    private var buffersYielded = 0
    private var buffersProcessed = 0

    // Snapshot sent to a newly connected Trout so reconnects to a warm helper
    // immediately recover microphone/TTS state instead of waiting for a ready
    // event that already happened.
    private let statusLock = NSLock()
    private var modelsLoading = true
    private var micReady = false
    private var ttsReady = false

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var ttsFormat: AVAudioFormat?
    // Set whenever this class starts the engine itself. The first player play
    // after a start must wait for the engine to complete one IO cycle; see
    // playPlayerIfNeeded. Only touched on audioQueue (except before the graph
    // is handed to the audio queue in startAudioGraph).
    private var enginePendingFirstCycle = false
    private var asrInput: AsyncStream<AVAudioPCMBuffer>.Continuation?

    private var speechQueue: [SpeechItem] = []
    private var speechOpen = false
    private var speechGeneration = 0
    private var speechWorker: Task<Void, Never>?
    private var framesOutstanding = 0
    private var isSpeaking = false

    init(socketPath: String, voice: String, backend: String) {
        self.defaultVoice = voice
        self.backend = backend
        if backend == "kokoro" {
            self.kokoroTTS = KokoroAneManager(defaultVoice: voice, version: .v3)
            self.pocketTTS = nil
        } else {
            // Keep the FlowLM on the ANE as requested, leaving the CPU headroom
            // for Trout, smelt, and the rest of the session.
            self.pocketTTS = PocketTtsManager(defaultVoice: voice, placement: .ane)
            self.kokoroTTS = nil
        }
        self.server = VoiceSocketServer(path: socketPath)
    }

    func start() throws {
        server.onLine = { [weak self] line in self?.handle(line: line) }
        server.onClient = { [weak self] in self?.sendSnapshot() }
        server.onNoClients = { [weak self] in
            // Trout is gone, so nobody can answer a dictation in progress.
            self?.abortDictation()
            self?.setMicEnabled(false)
        }
        try server.start()
        Task { await self.bootstrap() }
    }

    private func bootstrap() async {
        emitStatus("loading", "loading Parakeet Unified…")
        setStatus(loading: true, mic: false, tts: false)
        do {
            try await asr.loadModels()
        } catch {
            emitError("could not load Parakeet Unified: \(error)")
            // Without ASR there is no voice sidecar. Exit so Trout's next
            // reconnect spawns a fresh helper instead of talking to a dead one.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { exit(1) }
            return
        }

        await asr.setPartialTranscriptCallback { [weak self] text in
            self?.handlePartial(text)
        }

        emitStatus("loading", "starting microphone…")
        var micStarted = false
        let micAllowed = await Self.ensureMicrophonePermission()
        vlog("microphone authorization: \(micAllowed ? "granted" : "denied")")
        if micAllowed {
            do {
                try startAudioGraph()
                micStarted = true
                setStatus(mic: true)
            } catch {
                // Keep the socket alive: typed conductor messages still work,
                // and TTS replies can still be spoken when mic capture failed.
                setStatus(mic: false)
                vlog("microphone unavailable: \(error)")
                emitStatus("ready", "microphone unavailable: \(error)")
            }
        } else {
            setStatus(mic: false)
            emitStatus("ready", "microphone permission denied — enable your terminal in System Settings → Privacy & Security → Microphone")
        }

        emitStatus("loading", backend == "kokoro" ? "loading Kokoro TTS + warming voices (one-time)…" : "loading \(backend) TTS…")
        do {
            if let kokoroTTS {
                // Load and run every decoder bucket now, rather than lazily on
                // the first longer sentence (which caused 1-10 s mid-reply stalls).
                try await kokoroTTS.initialize(prewarm: .all)
            } else if let pocketTTS {
                try await pocketTTS.initialize()
            } else {
                throw NSError(domain: "trout-voice", code: 2, userInfo: [NSLocalizedDescriptionKey: "no TTS backend"])
            }
            setStatus(tts: true)
            // The first synthesis compiles a few Core ML stages. Warm them up
            // now so the first spoken reply is not noticeably slower.
            vlog("warming up \(backend) TTS…")
            if let kokoroTTS {
                _ = try? await kokoroTTS.synthesize(text: "Ready.")
            } else if let pocketTTS {
                _ = try? await pocketTTS.synthesize(text: "Ready.")
            }
        } catch {
            setStatus(loading: false, tts: false)
            vlog("\(backend) TTS unavailable: \(error)")
            emitStatus("listening", "voice output unavailable: \(error)")
            emit(WireEvent(type: "ready", state: "input-only", message: "voice input ready, TTS unavailable", backend: backend, caps: ["bands", "dictate", "prewarm", "unified"]))
            return
        }

        setStatus(loading: false)
        vlog("voice ready (microphone: \(micStarted))")
        if micStarted {
            emitStatus("listening", "microphone live")
            emit(WireEvent(type: "ready", state: "listening", message: "voice ready", backend: backend, caps: ["bands", "dictate", "prewarm", "unified"]))
        } else {
            emitStatus("ready", "TTS ready, microphone unavailable")
            emit(WireEvent(type: "ready", state: "ready", message: "voice output ready, microphone unavailable", backend: backend, caps: ["bands", "dictate", "prewarm", "unified"]))
        }
    }

    private func setStatus(loading: Bool? = nil, mic: Bool? = nil, tts: Bool? = nil) {
        statusLock.lock()
        if let loading { modelsLoading = loading }
        if let mic { micReady = mic }
        if let tts { ttsReady = tts }
        statusLock.unlock()
    }

    private func statusSnapshot() -> (loading: Bool, mic: Bool, tts: Bool) {
        statusLock.lock()
        defer { statusLock.unlock() }
        return (modelsLoading, micReady, ttsReady)
    }

    // sendSnapshot replays the current readiness to a newly connected Trout.
    // Without this a reconnect to an already-warm helper would sit in
    // "text-only" until the next model load.
    private func sendSnapshot() {
        let (loading, mic, tts) = statusSnapshot()
        emitHotkeySnapshot()
        if loading {
            emitStatus("loading", "loading voice models…")
            return
        }
        switch (mic, tts) {
        case (true, true):
            let active = micIsEnabled()
            emitStatus(active ? "listening" : "paused", active ? "microphone live" : "microphone paused")
            emit(WireEvent(type: "ready", state: active ? "listening" : "paused", message: active ? "voice ready" : "voice ready (mic paused)", backend: backend, caps: ["bands", "dictate", "prewarm", "unified"]))
        case (true, false):
            emitStatus("listening", "voice output unavailable")
            emit(WireEvent(type: "ready", state: "input-only", message: "voice input ready, TTS unavailable", backend: backend, caps: ["bands", "dictate", "prewarm", "unified"]))
        case (false, true):
            emitStatus("ready", "microphone unavailable")
            emit(WireEvent(type: "ready", state: "ready", message: "voice output ready, microphone unavailable", backend: backend, caps: ["bands", "dictate", "prewarm", "unified"]))
        case (false, false):
            emitError("voice unavailable")
        }
    }

    // MARK: commands from Go

    private func handle(line: String) {
        guard let data = line.data(using: .utf8),
            let command = try? JSONDecoder().decode(Incoming.self, from: data)
        else {
            emitError("invalid command: \(line)")
            return
        }

        switch command.type {
        case "speak":
            guard let text = command.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            enqueueSpeech(text, voice: command.voice ?? defaultVoice)
        case "speak_end":
            markSpeechEnd()
        case "stop":
            stopSpeaking()
        case "listen":
            setMicEnabled(command.enabled ?? true)
        case "dictate_start":
            beginDictation()
        case "dictate_end":
            endDictation()
        case "ping":
            sendSnapshot()
        case "shutdown":
            server.shutdown()
        default:
            emitError("unknown command: \(command.type)")
        }
    }

    // MARK: ASR callbacks

    private func handlePartial(_ text: String) {
        let trimmed = Self.normalizeTranscript(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        emit(WireEvent(type: "partial", text: trimmed, rms: 0.5))
        // Barge-in: the instant the user starts talking, flush whatever the
        // conductor was saying. Go also sends stop, which is harmless.
        if isSpeakingSnapshot() {
            stopSpeaking()
        }
    }

    /// Auto-endpoint from listening mode (energy-based silence detection).
    private func handleAutoEndpoint(_ text: String) {
        let trimmed = Self.normalizeTranscript(text).trimmingCharacters(in: .whitespacesAndNewlines)
        stopSpeaking()
        if !trimmed.isEmpty {
            emit(WireEvent(type: "eou", text: trimmed))
        }
    }

    static func normalizeTranscript(_ raw: String) -> String {
        var s = raw
        func repl(_ pattern: String, _ template: String) {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            let range = NSRange(s.startIndex..., in: s)
            s = re.stringByReplacingMatches(in: s, range: range, withTemplate: template)
        }
        let tlds = "com|org|net|io|dev|ai|co|uk|edu|gov|app|me|tv|gg|xyz|info|us|ca|de|fr|jp|html?"
        // "w w w dot" / "double u double u double u dot" -> www.
        repl("(?i)\\b(?:double\\s+u\\s+double\\s+u\\s+double\\s+u|w\\s+w\\s+w|triple\\s+w)\\s+(?:dot|\\.)\\s*", "www.")
        // "news dot com" -> "news.com"
        repl("(?i)\\s*\\bdot\\s+(\(tlds))\\b", ".$1")
        // Once the utterance contains a dotted domain, convert remaining "dot"
        // separators and tighten whitespace around the dots.
        if s.range(of: "(?i)\\b[a-z0-9][a-z0-9-]*\\.(?:\(tlds))\\b", options: .regularExpression) != nil {
            repl("(?i)\\s*\\bdot\\b\\s*", ".")
            repl("\\s*\\.\\s*", ".")
        }
        // Common domains the acoustic model splits into words.
        repl("(?i)\\bnews\\.?(?:y|why)\\s+combinator\\.com\\b", "news.ycombinator.com")
        repl("(?i)\\bnews\\s+(?:y|why)\\s+combinator\\.com\\b", "news.ycombinator.com")
        repl("(?i)\\bnew\\s+york\\s+times\\.com\\b", "newyorktimes.com")
        repl("(?i)\\bnewyork\\s+times\\.com\\b", "newyorktimes.com")
        return s
    }

    // MARK: dictation hotkey

    private func dictationStateSnapshot() -> DictationState {
        dictationLock.lock()
        defer { dictationLock.unlock() }
        return dictationState
    }

    private func dictationActive() -> Bool {
        dictationStateSnapshot() == .recording
    }

    /// Records the state of the dictation shortcut (registered, taken, or off)
    /// so Trout can show it and so a reconnecting TUI learns the truth.
    func noteHotkey(spec: String, label: String, available: Bool) {
        dictationLock.lock()
        hotkeySpec = spec
        hotkeyLabel = label
        hotkeyAvailable = available
        dictationLock.unlock()
        emitHotkeySnapshot()
    }

    private func emitHotkeySnapshot() {
        dictationLock.lock()
        let spec = hotkeySpec
        let label = hotkeyLabel
        let available = hotkeyAvailable
        dictationLock.unlock()
        guard !spec.isEmpty else { return }
        if available {
            emit(WireEvent(type: "hotkey", text: spec, state: "ready", message: label))
        } else {
            emit(WireEvent(
                type: "hotkey",
                text: spec,
                state: "unavailable",
                message: "\(label) is already used by another app"
            ))
        }
    }

    /// Hold-to-talk, called on the main thread by the global hotkey. The key
    /// going down starts capture and shows the overlay; letting it up hides
    /// the overlay instantly and sends the transcript on for a voice-only
    /// answer. A press that cannot start (no Trout, mic not ready) makes the
    /// matching release a no-op.
    func startDictation() {
        beginDictation()
    }

    func releaseDictation() {
        endDictation()
    }

    private func beginDictation() {
        let (loading, micReady, _) = statusSnapshot()
        guard micReady else {
            vlog("dictation ignored: microphone unavailable")
            if loading {
                emitStatus("loading", "voice models are still loading; dictation starts when ready")
            }
            return
        }
        guard server.hasClients else {
            vlog("dictation ignored: Trout is not connected")
            return
        }

        dictationLock.lock()
        guard dictationState == .idle else {
            dictationLock.unlock()
            return
        }
        dictationState = .recording
        micBeforeDictation = micIsEnabled()
        dictationLock.unlock()

        // Pause capture while the recognizer is rebuilt, and cut any answer
        // that is playing so the hotkey works mid-reply too.
        setCapture(false)
        stopSpeaking()
        overlay?.show()
        emit(WireEvent(type: "dictate", state: "recording"))

        Task { [weak self] in
            guard let self else { return }
            await self.drainASR()
            try? await self.asr.reset()
            guard self.dictationActive() else { return }
            self.setCapture(true)
        }
    }

    private func endDictation() {
        dictationLock.lock()
        guard dictationState == .recording else {
            dictationLock.unlock()
            return
        }
        dictationState = .stopping
        let restoreMic = micBeforeDictation
        dictationLock.unlock()

        // Keep the pill on screen with its quiet idle wave while the conductor
        // transcribes and thinks; the TTS output meter takes over when the
        // answer starts to speak, and the pill hides when that audio drains.
        overlay?.thinking()
        emit(WireEvent(type: "dictate", state: "processing"))
        setCapture(false)

        Task { [weak self] in
            guard let self else { return }
            await self.drainASR()
            var transcript = ""
            do {
                transcript = try await self.asr.finish()
            } catch {
                vlog("dictation finalize failed: \(error)")
            }
            try? await self.asr.reset()
            self.setDictationState(.idle)

            // Put the microphone back the way Trout left it before dictation.
            self.setCapture(restoreMic)

            let text = Self.normalizeTranscript(transcript).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty {
                self.overlay?.hide()
                self.emit(WireEvent(type: "dictate", state: "idle"))
            } else {
                self.emit(WireEvent(type: "eou", text: text))
            }
        }
    }

    /// Cancels a dictation when the TUI disconnects, without telling anybody.
    private func abortDictation() {
        dictationLock.lock()
        guard dictationState == .recording else {
            dictationLock.unlock()
            return
        }
        dictationState = .stopping
        micBeforeDictation = false
        dictationLock.unlock()

        overlay?.hide()
        setCapture(false)
        Task { [weak self] in
            guard let self else { return }
            await self.drainASR()
            try? await self.asr.reset()
            self.setDictationState(.idle)
        }
    }

    private func setDictationState(_ state: DictationState) {
        dictationLock.lock()
        dictationState = state
        dictationLock.unlock()
    }

    /// Waits for the ASR pump to consume every buffer the tap already yielded.
    /// The microphone is paused before this is called, so the target cannot
    /// move while we wait.
    private func drainASR() async {
        let deadline = Date().addingTimeInterval(0.5)
        while Date() < deadline {
            let (yielded, processed) = pumpSnapshot()
            if processed >= yielded { return }
            try? await Task.sleep(nanoseconds: 8_000_000)
        }
        vlog("asr drain timed out; finalizing with buffered audio")
    }

    private func pumpSnapshot() -> (yielded: Int, processed: Int) {
        pumpLock.lock()
        defer { pumpLock.unlock() }
        return (buffersYielded, buffersProcessed)
    }

    private func noteBufferProcessed() {
        pumpLock.lock()
        buffersProcessed += 1
        pumpLock.unlock()
    }

    private func noteBufferYielded() {
        pumpLock.lock()
        buffersYielded += 1
        pumpLock.unlock()
    }

    // MARK: microphone

    private func micIsEnabled() -> Bool {
        micLock.lock()
        defer { micLock.unlock() }
        return micEnabled
    }

    private func setMicEnabled(_ enabled: Bool) {
        if dictationActive() {
            // The hotkey owns capture from the moment it starts recording until
            // it stops; a tab switch must not cut a dictation short.
            return
        }
        setCapture(enabled)
        if enabled {
            emitStatus("listening", "microphone live")
        } else {
            emitStatus("paused", "microphone paused")
        }
    }

    // setCapture flips the microphone without announcing it. The dictation
    // flow uses it so its own "dictate" events, not a paused/listening status,
    // describe what the user is seeing.
    private func setCapture(_ enabled: Bool) {
        micLock.lock()
        micEnabled = enabled
        micLock.unlock()
        if !enabled {
            stopSpeaking()
            audioQueue.async { [self] in
                engine?.pause()
            }
        } else {
            audioQueue.async { [self] in
                if let engine, !engine.isRunning {
                    do {
                        try engine.start()
                        enginePendingFirstCycle = true
                    } catch {
                        vlog("microphone resume failed: \(error)")
                        return
                    }
                }
                playPlayerIfNeeded()
            }
        }
    }

    private func startAudioGraph() throws {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)

        guard let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1) else {
            throw NSError(domain: "trout-voice", code: 1, userInfo: [NSLocalizedDescriptionKey: "could not create 24 kHz output format"])
        }
        engine.connect(player, to: engine.mainMixerNode, format: format)

        do {
            try engine.inputNode.setVoiceProcessingEnabled(true)
        } catch {
            vlog("voice processing unavailable, continuing without hardware echo cancellation: \(error)")
        }

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)

        // A bounded AsyncStream keeps tap buffers in order. Firing an
        // unstructured Task per buffer lets the actor consume them out of
        // order and can scramble the transcript under load.
        let (stream, continuation) = AsyncStream<AVAudioPCMBuffer>.makeStream(
            bufferingPolicy: .bufferingNewest(64)
        )
        asrInput = continuation
        Task { [weak self] in
            var heardSpeech = false
            var silenceDuration = 0.0
            for await buffer in stream {
                guard let self else { return }
                let dictState = self.dictationStateSnapshot()
                if dictState != .idle {
                    heardSpeech = false
                    silenceDuration = 0
                } else {
                    let rms = Self.bufferRMS(buffer)
                    let duration = Double(buffer.frameLength) / max(1, buffer.format.sampleRate)
                    if rms >= 0.015 {
                        heardSpeech = true
                        silenceDuration = 0
                    } else if heardSpeech {
                        silenceDuration += duration
                    }
                }
                try? await self.asr.appendAudio(buffer)
                try? await self.asr.processBufferedAudio()
                self.noteBufferProcessed()
                if dictState == .idle, heardSpeech, silenceDuration >= 0.8,
                   self.dictationStateSnapshot() == .idle {
                    var finalText = ""
                    if let done = try? await self.asr.finish() { finalText = done }
                    try? try? await self.asr.reset()
                    heardSpeech = false
                    silenceDuration = 0
                    let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { self.handleAutoEndpoint(trimmed) }
                }
            }
        }

        input.installTap(onBus: 0, bufferSize: 2_560, format: inputFormat) { [weak self] buffer, _ in
            guard let self, self.micIsEnabled() else { return }
            self.emitLevel(buffer)
            guard let copy = Self.copy(buffer) else { return }
            guard let input = self.asrInput else { return }
            // Count before yielding so drainASR cannot observe an equal
            // completed count while this buffer is still on its way to the
            // recognizer.
            self.noteBufferYielded()
            input.yield(copy)
        }

        // TTS output meter: the main mixer sees exactly what the player renders,
        // so the floating waveform follows the spoken audio in real time. The
        // microphone tap covers dictation; this tap is skipped unless speech is
        // active so silence does not fight the mic meter.
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1_024, format: nil) { [weak self] buffer, _ in
            guard let self, self.meterSpeakingSnapshot() else { return }
            let levels = self.outputAnalyzer.analyze(buffer, sampleRate: buffer.format.sampleRate)
            self.emit(WireEvent(type: "level", rms: levels.rms, low: levels.low, mid: levels.mid, high: levels.high))
            if self.overlay?.isVisible == true {
                self.overlay?.push(levels: levels)
            }
        }

        engine.prepare()
        try engine.start()
        if micIsEnabled() {
            enginePendingFirstCycle = true
        } else {
            engine.pause()
        }

        self.engine = engine
        self.player = player
        self.ttsFormat = format
        vlog("audio engine started at \(inputFormat.sampleRate) Hz input (mic enabled: \(micIsEnabled()))")
        if micIsEnabled() {
            playPlayerIfNeeded()
        }
    }

    /// Starts the player safely. AVAudioPlayerNode.play() raises an
    /// NSException ("player did not see an IO cycle") when the node's IO state
    /// is out of sync — most often after the engine has been paused and
    /// restarted several times. Swift cannot catch that exception, so the call
    /// goes through trout_player_play_safely (@try/@catch shim) and failures
    /// are retried instead of killing the daemon. Also avoids playing against
    /// a stopped engine and waits one dispatch tick after a fresh start so the
    /// first IO cycle completes.
    /// Callable from any thread; the work is scheduled on audioQueue.
    private func playPlayerIfNeeded() {
        audioQueue.async { [weak self] in
            guard let self, let engine = self.engine, let player = self.player else { return }
            if engine.isRunning && !self.enginePendingFirstCycle {
                if !player.isPlaying {
                    self.startPlayer(player, attempt: 0)
                }
                return
            }
            if !engine.isRunning {
                do {
                    try engine.start()
                } catch {
                    vlog("audio engine start failed: \(error)")
                    return
                }
                self.enginePendingFirstCycle = true
            }
            // Defer one tick: the engine's IO thread needs to render at least
            // one cycle before the player may start.
            audioQueue.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, let engine = self.engine, let player = self.player else { return }
                guard engine.isRunning, !player.isPlaying else { return }
                self.enginePendingFirstCycle = false
                self.startPlayer(player, attempt: 0)
            }
        }
    }

    /// Start the player with exception-safe retries. A wedged node graph
    /// (repeated engine pause/start cycles) can make play() throw even while
    /// the engine reports running; a full engine stop/start resets the node
    /// graph's IO state, so the second failure triggers one restart.
    /// Must run on audioQueue.
    private func startPlayer(_ player: AVAudioPlayerNode, attempt: Int) {
        var reason: UnsafeMutablePointer<CChar>?
        let ok = trout_player_play_safely(player, &reason) != 0
        if let reason {
            vlog("player.play refused (\(String(cString: reason))); attempt \(attempt)")
            free(reason)
        }
        if ok {
            return
        }
        guard attempt < 3 else {
            emitError("voice output could not start; restart the voice helper to reset audio")
            return
        }
        audioQueue.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, let engine = self.engine, let player = self.player else { return }
            guard engine.isRunning, !player.isPlaying else { return }
            if attempt >= 1 {
                // The node graph is wedged: a full stop/start resets it.
                engine.stop()
                do {
                    try engine.start()
                } catch {
                    vlog("audio engine restart failed: \(error)")
                    return
                }
            }
            self.startPlayer(player, attempt: attempt + 1)
        }
    }

    // emitLevel drives the small waveform in the Conductor status line and the
    // floating overlay. One event per tap buffer is roughly 20 Hz at 48 kHz,
    // cheap and smooth enough; the overlay's 60 fps timer interpolates between
    // frames.
    private func emitLevel(_ buffer: AVAudioPCMBuffer) {
        let levels = micAnalyzer.analyze(buffer, sampleRate: buffer.format.sampleRate)
        levelLogLock.lock()
        if !levelLogged {
            levelLogged = true
            vlog(String(format: "microphone levels active (first rms %.4f)", levels.rawRMS))
        }
        levelLogLock.unlock()
        emit(WireEvent(type: "level", rms: levels.rms, low: levels.low, mid: levels.mid, high: levels.high))
        // The floating overlay lives here, in the audio tap, because Trout's
        // TUI may not be the frontmost window while the user dictates.
        if dictationActive() {
            overlay?.push(levels: levels)
        }
    }

    private static func ensureMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        default:
            return false
        }
    }

    private static func bufferRMS(_ buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        var sum: Float = 0
        if let data = buffer.floatChannelData {
            let ch = data[0]
            for i in 0..<frames { let v = ch[i]; sum += v * v }
        } else if let data = buffer.int16ChannelData {
            let ch = data[0]
            for i in 0..<frames { let v = Float(ch[i]) / 32768.0; sum += v * v }
        } else {
            return 0
        }
        return sqrt(sum / Float(frames))
    }

    private static func copy(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let destination = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
            return nil
        }
        destination.frameLength = source.frameLength
        let frames = Int(source.frameLength)
        if let src = source.floatChannelData, let dst = destination.floatChannelData {
            for channel in 0..<Int(source.format.channelCount) {
                dst[channel].update(from: src[channel], count: frames)
            }
            return destination
        }
        if let src = source.int16ChannelData, let dst = destination.int16ChannelData {
            for channel in 0..<Int(source.format.channelCount) {
                dst[channel].update(from: src[channel], count: frames)
            }
            return destination
        }
        return nil
    }

    // MARK: speech queue

    private func enqueueSpeech(_ text: String, voice: String?) {
        setMeterSpeaking(true)
        overlay?.beginSpeech()
        audioQueue.async {
            // Capture pauses the whole AVAudioEngine to release the microphone,
            // but the player shares that engine. A reply dictated from another
            // app therefore has to wake the output side again or it is silent.
            if let engine = self.engine, !engine.isRunning {
                do {
                    try engine.start()
                    self.enginePendingFirstCycle = true
                } catch {
                    vlog("playback engine start failed: \(error)")
                }
            }
            if !self.isSpeaking {
                self.isSpeaking = true
                self.emitStatus("speaking", "speaking")
            }
            self.speechQueue.append(SpeechItem(text: text, voice: voice, queuedAt: Date()))
            self.speechOpen = true
            self.startWorkerLocked()
        }
    }

    private func markSpeechEnd() {
        audioQueue.async {
            self.speechOpen = false
            self.maybeFinishLocked(generation: self.speechGeneration)
        }
    }

    private func startWorkerLocked() {
        guard speechWorker == nil else { return }
        let generation = speechGeneration
        speechWorker = Task { [weak self] in
            await self?.runSpeechWorker(generation: generation)
        }
    }

    private func runSpeechWorker(generation: Int) async {
        while true {
            let snapshot = audioQueue.sync { () -> (stale: Bool, open: Bool, item: SpeechItem?) in
                if generation != self.speechGeneration {
                    return (true, false, nil)
                }
                if !self.speechQueue.isEmpty {
                    return (false, self.speechOpen, self.speechQueue.removeFirst())
                }
                return (false, self.speechOpen, nil)
            }
            if snapshot.stale { return }
            guard let item = snapshot.item else {
                if !snapshot.open { break }
                try? await Task.sleep(nanoseconds: 40_000_000)
                continue
            }

            do {
                try await speak(item, generation: generation)
            } catch is CancellationError {
                return
            } catch {
                setStatus(tts: false)
                emit(WireEvent(type: "ready", state: "input-only", message: "voice output unavailable", caps: ["bands", "dictate", "prewarm", "unified"]))
                emitStatus("listening", "speech failed: \(error)")
            }
        }

        audioQueue.async {
            guard generation == self.speechGeneration else { return }
            self.speechWorker = nil
            self.maybeFinishLocked(generation: generation)
        }
    }

    /// Synthesize one queued utterance. Both backends expose a streaming
    /// synthesis that yields audio as it is decoded; scheduling each chunk
    /// immediately lets playback start before the utterance is finished.
    /// If the stream fails or yields nothing before any audio is scheduled,
    /// fall back to the backend's one-shot synthesis. Once playback has
    /// started, a stream error is reported rather than replaying the text
    /// from the beginning.
    private func speak(_ item: SpeechItem, generation: Int) async throws {
        // Escape hatch for comparing playback and for environments where the
        // streaming decoders are unavailable.
        if ProcessInfo.processInfo.environment["TROUT_VOICE_NO_STREAM"] == "1" {
            try await speakOneShot(item, generation: generation)
            return
        }
        var delivered = false
        do {
            if let kokoroTTS {
                let voice = item.voice.flatMap { $0.isEmpty ? nil : $0 }
                for try await result in kokoroTTS.synthesizeStreaming(text: item.text, voice: voice) {
                    if Task.isCancelled { throw CancellationError() }
                    if audioQueue.sync(execute: { generation != self.speechGeneration }) { return }
                    delivered = deliver(result.samples, item: item, generation: generation, delivered: delivered)
                }
            } else if let pocketTTS {
                let stream = try await pocketTTS.synthesizeStreaming(text: item.text, voice: item.voice)
                for try await frame in stream {
                    if Task.isCancelled { throw CancellationError() }
                    if audioQueue.sync(execute: { generation != self.speechGeneration }) { return }
                    delivered = deliver(frame.samples, item: item, generation: generation, delivered: delivered)
                }
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if delivered { throw error }
            vlog("streaming synthesis failed before audio; falling back to one-shot: \(error)")
            try await speakOneShot(item, generation: generation)
            return
        }

        // A backend may expose streaming but return no audio (for example when
        // its stream is a stub). Fall back to the one-shot path so the reply is
        // not silently dropped.
        if !delivered {
            try await speakOneShot(item, generation: generation)
        }
    }

    /// Schedules one decoded chunk. Empty chunks are ignored and the first
    /// non-empty chunk logs the latency. Buffers are scheduled in order on the
    /// audio queue, which keeps chunk boundaries gapless.
    private func deliver(_ samples: [Float], item: SpeechItem, generation: Int, delivered: Bool) -> Bool {
        guard !samples.isEmpty else { return delivered }
        if !delivered {
            vlog(String(format: "first audio after %.0f ms (%@, %d chars)",
                Date().timeIntervalSince(item.queuedAt) * 1000, backend, item.text.count))
        }
        schedule(samples, generation: generation)
        return true
    }

    /// Non-streaming synthesis used when streaming cannot deliver audio.
    private func speakOneShot(_ item: SpeechItem, generation: Int) async throws {
        if let kokoroTTS {
            let voice = item.voice.flatMap { $0.isEmpty ? nil : $0 }
            let result = try await kokoroTTS.synthesizeDetailed(text: item.text, voice: voice)
            schedule(result.samples, generation: generation)
        } else if let pocketTTS {
            let result = try await pocketTTS.synthesizeDetailed(text: item.text, voice: item.voice)
            schedule(result.samples, generation: generation)
        }
    }

    private func schedule(_ samples: [Float], generation: Int) {
        guard !samples.isEmpty else { return }
        audioQueue.async { [self] in
            guard generation == self.speechGeneration,
                let format = self.ttsFormat,
                let player = self.player,
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
            else { return }

            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress, let channel = buffer.floatChannelData?[0] else { return }
                channel.update(from: base, count: samples.count)
            }

            self.framesOutstanding += 1
            player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: { [weak self] in
                guard let self else { return }
                self.audioQueue.async {
                    if self.framesOutstanding > 0 {
                        self.framesOutstanding -= 1
                    }
                    self.maybeFinishLocked(generation: generation)
                }
            })
            self.playPlayerIfNeeded()
        }
    }

    private func maybeFinishLocked(generation: Int) {
        guard generation == speechGeneration,
            speechWorker == nil,
            !speechOpen,
            speechQueue.isEmpty,
            framesOutstanding == 0,
            isSpeaking
        else { return }
        isSpeaking = false
        setMeterSpeaking(false)
        if !dictationActive() {
            overlay?.endSpeech()
        }
        emit(WireEvent(type: "spoken"))
        if micIsEnabled() {
            emitStatus("listening", "microphone live")
        } else {
            // Nobody needs the microphone now that the reply has drained, so
            // release it again. The next speak starts the engine once more.
            engine?.pause()
        }
    }

    private func stopSpeaking() {
        audioQueue.async {
            self.speechGeneration += 1
            self.speechQueue.removeAll()
            self.speechOpen = false
            self.speechWorker?.cancel()
            self.speechWorker = nil
            self.framesOutstanding = 0
            self.player?.stop()
            if self.isSpeaking {
                self.isSpeaking = false
                self.emit(WireEvent(type: "spoken"))
                if self.micIsEnabled() {
                    self.emitStatus("listening", "microphone live")
                }
            }
            if !self.micIsEnabled() {
                self.engine?.pause()
            }
            self.setMeterSpeaking(false)
            if !self.dictationActive() {
                self.overlay?.hide()
            }
        }
    }

    private func isSpeakingSnapshot() -> Bool {
        audioQueue.sync { isSpeaking }
    }

    private func setMeterSpeaking(_ value: Bool) {
        meterLock.lock()
        meterSpeaking = value
        meterLock.unlock()
    }

    private func meterSpeakingSnapshot() -> Bool {
        meterLock.lock()
        defer { meterLock.unlock() }
        return meterSpeaking
    }

    // MARK: events

    private func emit(_ event: WireEvent) {
        server.emit(event)
    }

    private func emitStatus(_ state: String, _ message: String) {
        emit(WireEvent(type: "status", state: state, message: message))
    }

    private func emitError(_ message: String) {
        vlog(message)
        emit(WireEvent(type: "error", message: message))
    }
}

// MARK: - main

func defaultSocketPath() -> String {
    if let override = ProcessInfo.processInfo.environment["TROUT_VOICE_SOCKET"], !override.isEmpty {
        return (override as NSString).expandingTildeInPath
    }
    return ("~/.task-agent/voice.sock" as NSString).expandingTildeInPath
}

var socketPath = defaultSocketPath()
var voiceName = "alba"
var synthText: String?
var synthOut: String?
var backendName = "kokoro"
var placement: PocketTtsModelPlacement = .ane
var hotkeySetting = "f8"

var arguments = Array(CommandLine.arguments.dropFirst())
var index = 0
while index < arguments.count {
    switch arguments[index] {
    case "--socket", "-s":
        index += 1
        if index < arguments.count { socketPath = (arguments[index] as NSString).expandingTildeInPath }
    case "--voice", "-v":
        index += 1
        if index < arguments.count { voiceName = arguments[index] }
    case "--synth":
        index += 1
        if index < arguments.count { synthText = arguments[index] }
    case "--out", "-o":
        index += 1
        if index < arguments.count { synthOut = arguments[index] }
    case "--backend":
        index += 1
        if index < arguments.count { backendName = arguments[index].lowercased() }
    case "--hotkey":
        index += 1
        if index < arguments.count { hotkeySetting = arguments[index].trimmingCharacters(in: .whitespaces) }
    case "--placement":
        index += 1
        if index < arguments.count {
            switch arguments[index].lowercased() {
            case "gpu": placement = .gpu
            case "ane-state", "ane_state": placement = .aneState
            default: placement = .ane
            }
        }
    case "--help", "-h":
        print("""
        usage: trout-voice [--socket PATH] [--voice NAME] [--placement ane|gpu|ane-state]
               trout-voice [--backend pocket|kokoro] [--hotkey f8|ctrl+alt+space|off]
               trout-voice --synth "text" --out file.wav [--backend pocket|kokoro] [--voice NAME] [--placement ...]
        """)
        exit(0)
    default:
        break
    }
    index += 1
}

// Offline synthesis mode: writes a WAV for comparing voices/placements without
// starting the socket or microphone.
if let synthText {
    let outPath = (synthOut ?? "trout-tts.wav") as NSString
    let expanded = outPath.expandingTildeInPath
    Task {
        do {
            let wav: Data
            if backendName == "kokoro" {
                let manager = KokoroAneManager(version: .v3)
                try await manager.initialize()
                // "alba" is the PocketTTS default; use Kokoro's own default
                // voice when the caller did not name a Kokoro voice.
                wav = try await manager.synthesize(text: synthText, voice: voiceName == "alba" ? nil : voiceName)
            } else {
                let manager = PocketTtsManager(defaultVoice: voiceName, placement: placement)
                try await manager.initialize()
                wav = try await manager.synthesize(text: synthText)
            }
            try wav.write(to: URL(fileURLWithPath: expanded))
            print("wrote \(expanded)")
            exit(0)
        } catch {
            vlog("synth failed: \(error)")
            exit(1)
        }
    }
    dispatchMain()
}

signal(SIGPIPE, SIG_IGN)
let parent = (socketPath as NSString).deletingLastPathComponent
try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)

let service = VoiceService(socketPath: socketPath, voice: voiceName, backend: backendName)
do {
    try service.start()
} catch {
    vlog("failed to start: \(error)")
    exit(1)
}

vlog("trout-voice started (backend: \(backendName), voice: \(voiceName))")

// The dictation hotkey and its floating overlay need an AppKit run loop. With
// --hotkey off the helper stays a pure audio daemon and keeps the old dispatch
// loop; the Conductor tab still works exactly as before.
let hotkeySpec = hotkeySetting.lowercased() == "off" ? nil : HotkeySpec.parse(hotkeySetting)
if let hotkeySpec {
    let app = NSApplication.shared
    _ = app.setActivationPolicy(.accessory)

    let overlay = DictationOverlayController()
    service.overlay = overlay

    let hotkey = GlobalHotkey()
    let registered = hotkey.register(
        hotkeySpec,
        onPress: { service.startDictation() },
        onRelease: { service.releaseDictation() }
    )
    if registered {
        vlog("dictation hotkey: \(hotkeySpec.label)")
    } else {
        vlog("dictation hotkey \(hotkeySpec.label) is already used by another app")
    }
    service.noteHotkey(spec: hotkeySetting, label: hotkeySpec.label, available: registered)
    app.run()
} else {
    if hotkeySetting.lowercased() != "off" {
        vlog("dictation hotkey \(hotkeySetting) is not a valid shortcut; expected e.g. f8 or ctrl+alt+space")
    }
    // Tell Trout the shortcut is intentionally off so its config screen can
    // show that, and so it does not keep restarting the helper.
    service.noteHotkey(spec: "off", label: "", available: true)
    dispatchMain()
}
