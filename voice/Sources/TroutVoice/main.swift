import AVFoundation
import Darwin
import FluidAudio
import Foundation

// trout-voice: a small, local audio sidecar for Trout's Conductor tab.
//
// Trout (Go) owns the conversation, task/calendar tools, and cloud LLM calls.
// This process owns the microphone, Parakeet streaming ASR, and PocketTTS, and
// speaks a newline-delimited JSON protocol over a Unix domain socket:
//
//   Swift -> Go  {"type":"partial","text":"..."}
//                {"type":"eou","text":"..."}
//                {"type":"status","state":"listening","message":"..."}
//                {"type":"ready","state":"listening","message":"..."}
//                {"type":"spoken"}
//                {"type":"error","message":"..."}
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
    var backend: String?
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

    var onLine: ((String) -> Void)?
    var onClient: (() -> Void)?
    var onNoClients: (() -> Void)?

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
    // 160 ms chunks keep partials responsive; 800 ms of sustained silence is
    // enough to confirm end-of-utterance without making the user wait.
    private let asr = StreamingEouAsrManager(chunkSize: .ms160, eouDebounceMs: 800)
    private let pocketTTS: PocketTtsManager?
    private let kokoroTTS: KokoroAneManager?
    private let backend: String
    private let defaultVoice: String

    private let audioQueue = DispatchQueue(label: "trout-voice.audio")
    private let micLock = NSLock()
    private var micEnabled = false
    private let levelLogLock = NSLock()
    private var levelLogged = false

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
        server.onNoClients = { [weak self] in self?.setMicEnabled(false) }
        try server.start()
        Task { await self.bootstrap() }
    }

    private func bootstrap() async {
        emitStatus("loading", "loading Parakeet EOU…")
        setStatus(loading: true, mic: false, tts: false)
        do {
            try await asr.loadModels()
        } catch {
            emitError("could not load Parakeet EOU: \(error)")
            // Without ASR there is no voice sidecar. Exit so Trout's next
            // reconnect spawns a fresh helper instead of talking to a dead one.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { exit(1) }
            return
        }

        await asr.setPartialCallback { [weak self] text in
            self?.handlePartial(text)
        }
        await asr.setEouCallback { [weak self] text in
            self?.handleEndOfUtterance(text)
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

        emitStatus("loading", "loading \(backend) TTS…")
        do {
            if let kokoroTTS {
                try await kokoroTTS.initialize()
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
            emit(WireEvent(type: "ready", state: "input-only", message: "voice input ready, TTS unavailable", backend: backend))
            return
        }

        setStatus(loading: false)
        vlog("voice ready (microphone: \(micStarted))")
        if micStarted {
            emitStatus("listening", "microphone live")
            emit(WireEvent(type: "ready", state: "listening", message: "voice ready", backend: backend))
        } else {
            emitStatus("ready", "TTS ready, microphone unavailable")
            emit(WireEvent(type: "ready", state: "ready", message: "voice output ready, microphone unavailable", backend: backend))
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
        if loading {
            emitStatus("loading", "loading voice models…")
            return
        }
        switch (mic, tts) {
        case (true, true):
            let active = micIsEnabled()
            emitStatus(active ? "listening" : "paused", active ? "microphone live" : "microphone paused")
            emit(WireEvent(type: "ready", state: active ? "listening" : "paused", message: active ? "voice ready" : "voice ready (mic paused)", backend: backend))
        case (true, false):
            emitStatus("listening", "voice output unavailable")
            emit(WireEvent(type: "ready", state: "input-only", message: "voice input ready, TTS unavailable", backend: backend))
        case (false, true):
            emitStatus("ready", "microphone unavailable")
            emit(WireEvent(type: "ready", state: "ready", message: "voice output ready, microphone unavailable", backend: backend))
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
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        emit(WireEvent(type: "partial", text: trimmed, rms: 0.5))
        // Barge-in: the instant the user starts talking, flush whatever the
        // conductor was saying. Go also sends stop, which is harmless.
        if isSpeakingSnapshot() {
            stopSpeaking()
        }
    }

    private func handleEndOfUtterance(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        stopSpeaking()
        if !trimmed.isEmpty {
            emit(WireEvent(type: "eou", text: trimmed))
        }
        Task { [asr] in
            try? await asr.rearm(keepTranscript: false)
        }
    }

    // MARK: microphone

    private func micIsEnabled() -> Bool {
        micLock.lock()
        defer { micLock.unlock() }
        return micEnabled
    }

    private func setMicEnabled(_ enabled: Bool) {
        micLock.lock()
        micEnabled = enabled
        micLock.unlock()
        if !enabled {
            stopSpeaking()
            audioQueue.async { [self] in
                engine?.pause()
            }
            emitStatus("paused", "microphone paused")
        } else {
            audioQueue.async { [self] in
                if let engine, !engine.isRunning {
                    do {
                        try engine.start()
                    } catch {
                        vlog("microphone resume failed: \(error)")
                    }
                }
                player?.play()
            }
            emitStatus("listening", "microphone live")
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
        Task { [asr] in
            for await buffer in stream {
                _ = try? await asr.process(audioBuffer: buffer)
            }
        }

        input.installTap(onBus: 0, bufferSize: 2_560, format: inputFormat) { [weak self] buffer, _ in
            guard let self, self.micIsEnabled() else { return }
            self.emitLevel(buffer)
            guard let copy = Self.copy(buffer) else { return }
            self.asrInput?.yield(copy)
        }

        engine.prepare()
        try engine.start()
        if micIsEnabled() {
            player.play()
        } else {
            engine.pause()
        }

        self.engine = engine
        self.player = player
        self.ttsFormat = format
        vlog("audio engine started at \(inputFormat.sampleRate) Hz input (mic enabled: \(micIsEnabled()))")
    }

    // emitLevel drives the small waveform in the Conductor status line. One
    // event per tap buffer is roughly 20 Hz at 48 kHz, cheap and smooth enough.
    private func emitLevel(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return }
        var sum: Float = 0
        for i in 0..<frames {
            let sample = channel[i]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(frames))
        levelLogLock.lock()
        if !levelLogged {
            levelLogged = true
            vlog(String(format: "microphone levels active (first rms %.4f)", rms))
        }
        levelLogLock.unlock()
        emit(WireEvent(type: "level", rms: min(1, rms * 6)))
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
        audioQueue.async {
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
                var firstAudio = true
                if let kokoroTTS {
                    let kokoroVoice = item.voice.flatMap { $0.isEmpty ? nil : $0 }
                    let stream = kokoroTTS.synthesizeStreaming(text: item.text, voice: kokoroVoice)
                    for try await result in stream {
                        if Task.isCancelled { return }
                        if audioQueue.sync(execute: { generation != self.speechGeneration }) {
                            return
                        }
                        if firstAudio && !result.samples.isEmpty {
                            firstAudio = false
                            vlog(String(format: "first audio after %.0f ms (%@, %d chars)",
                                Date().timeIntervalSince(item.queuedAt) * 1000, backend, item.text.count))
                        }
                        schedule(result.samples, generation: generation)
                    }
                } else if let pocketTTS {
                    let stream = try await pocketTTS.synthesizeStreaming(text: item.text, voice: item.voice)
                    for try await frame in stream {
                        if Task.isCancelled { return }
                        if audioQueue.sync(execute: { generation != self.speechGeneration }) {
                            return
                        }
                        if firstAudio && !frame.samples.isEmpty {
                            firstAudio = false
                            vlog(String(format: "first audio after %.0f ms (%@, %d chars)",
                                Date().timeIntervalSince(item.queuedAt) * 1000, backend, item.text.count))
                        }
                        schedule(frame.samples, generation: generation)
                    }
                }
            } catch {
                setStatus(tts: false)
                emit(WireEvent(type: "ready", state: "input-only", message: "voice output unavailable"))
                emitStatus("listening", "speech failed: \(error)")
            }
        }

        audioQueue.async {
            guard generation == self.speechGeneration else { return }
            self.speechWorker = nil
            self.maybeFinishLocked(generation: generation)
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
            if !player.isPlaying {
                player.play()
            }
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
        emit(WireEvent(type: "spoken"))
        emitStatus("listening", "microphone live")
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
        }
    }

    private func isSpeakingSnapshot() -> Bool {
        audioQueue.sync { isSpeaking }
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
dispatchMain()
