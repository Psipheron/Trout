import Accelerate
import AVFoundation
import Darwin

/// One metering frame. `rms` is loudness (0...1); `low`/`mid`/`high` are the
/// relative energies of three FFT bands and sum to about 1 when audio is
/// present. Passing this by value keeps the audio taps allocation-free.
struct WaveformLevels {
    var rms: Float = 0
    var rawRMS: Float = 0
    var low: Float = 0
    var mid: Float = 0
    var high: Float = 0
}

/// Real-time RMS + 3-band FFT meter for the floating waveform.
///
/// Buffers, the Hann window, the FFT setup and the split-complex storage are
/// allocated once in `init`, so `analyze` can run on an audio tap without
/// allocating. Create one instance per tap: the microphone and the TTS output
/// run on different threads.
final class AudioWaveformAnalyzer {
    private let fftSize: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup?
    private let window: UnsafeMutablePointer<Float>
    private let samples: UnsafeMutablePointer<Float>
    private let windowed: UnsafeMutablePointer<Float>
    private let real: UnsafeMutablePointer<Float>
    private let imag: UnsafeMutablePointer<Float>
    private let magnitudes: UnsafeMutablePointer<Float>

    init(fftSize requested: Int = 1024) {
        let size = max(64, 1 << Int(floor(log2(Double(requested)))))
        fftSize = size
        log2n = vDSP_Length(log2(Double(size)))
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))

        window = .allocate(capacity: size)
        samples = .allocate(capacity: size)
        windowed = .allocate(capacity: size)
        real = .allocate(capacity: size / 2)
        imag = .allocate(capacity: size / 2)
        magnitudes = .allocate(capacity: size / 2)

        window.initialize(repeating: 0, count: size)
        samples.initialize(repeating: 0, count: size)
        windowed.initialize(repeating: 0, count: size)
        real.initialize(repeating: 0, count: size / 2)
        imag.initialize(repeating: 0, count: size / 2)
        magnitudes.initialize(repeating: 0, count: size / 2)

        vDSP_hann_window(window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
    }

    deinit {
        window.deallocate()
        samples.deallocate()
        windowed.deallocate()
        real.deallocate()
        imag.deallocate()
        magnitudes.deallocate()
        if let setup {
            vDSP_destroy_fftsetup(setup)
        }
    }

    func analyze(_ buffer: AVAudioPCMBuffer, sampleRate: Double) -> WaveformLevels {
        guard let setup, let channel = buffer.floatChannelData?[0], sampleRate > 0 else {
            return WaveformLevels()
        }
        let available = Int(buffer.frameLength)
        guard available > 0 else { return WaveformLevels() }

        // Analyze the newest window so the meter tracks what is being heard
        // right now rather than the start of a large tap buffer.
        let count = min(available, fftSize)
        let offset = available - count
        memcpy(samples, channel + offset, count * MemoryLayout<Float>.size)
        if count < fftSize {
            memset(samples + count, 0, (fftSize - count) * MemoryLayout<Float>.size)
        }

        var rms: Float = 0
        vDSP_rmsqv(samples, 1, &rms, vDSP_Length(count))

        vDSP_vmul(samples, 1, window, 1, windowed, 1, vDSP_Length(fftSize))

        var split = DSPSplitComplex(realp: real, imagp: imag)
        let complex = UnsafeRawPointer(windowed).assumingMemoryBound(to: DSPComplex.self)
        vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(fftSize / 2))
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
        vDSP_zvabs(&split, 1, magnitudes, 1, vDSP_Length(fftSize / 2))

        let binHz = sampleRate / Double(fftSize)
        // Pre-emphasize the higher bands: speech spectra roll off quickly, and
        // without this the low band would dominate every frame and the
        // consonant ripples would disappear.
        let low = bandEnergy(from: 20, to: 250, binHz: binHz)
        let mid = bandEnergy(from: 250, to: 2_000, binHz: binHz) * 1.6
        let high = bandEnergy(from: 2_000, to: 8_000, binHz: binHz) * 2.8
        let total = low + mid + high

        var levels = WaveformLevels()
        levels.rawRMS = rms
        // A gentle compression keeps normal speech usable without making a
        // loud phrase slam the wave into its ceiling.
        levels.rms = min(1, sqrt(max(rms, 0)) * 3)
        if total > 0.000_001 {
            levels.low = low / total
            levels.mid = mid / total
            levels.high = high / total
        }
        return levels
    }

    private func bandEnergy(from lowHz: Double, to highHz: Double, binHz: Double) -> Float {
        let first = max(1, Int(lowHz / binHz))
        let last = min(fftSize / 2 - 1, Int(highHz / binHz))
        guard last > first else { return 0 }
        var sum: Float = 0
        vDSP_sve(magnitudes + first, 1, &sum, vDSP_Length(last - first))
        return sum / Float(last - first)
    }
}
