// swift-tools-version: 6.2
import PackageDescription

// trout-voice is the tiny local audio sidecar for Trout's Conductor tab.
// FluidAudio runs Parakeet EOU streaming ASR and PocketTTS on the Apple Neural
// Engine; Trout itself stays pure Go and talks to this process over ~/.task-agent/voice.sock.
let package = Package(
    name: "trout-voice",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "trout-voice", targets: ["TroutVoice"])
    ],
    dependencies: [
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            from: "0.18.8",
            traits: ["TTS"]
        )
    ],
    targets: [
        // Tiny Objective-C shim: AVAudioPlayerNode.play() can raise an
        // NSException Swift cannot catch; @try/@catch keeps the daemon alive.
        .target(
            name: "CAVExceptionGuard",
            path: "Sources/CAVExceptionGuard",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "TroutVoice",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                "CAVExceptionGuard"
            ],
            path: "Sources/TroutVoice"
        )
    ],
    swiftLanguageModes: [.v5]
)
