import Foundation

/// The samples of a theme's completion sound, the way the design synthesizes it
/// (Web Audio in the prototype): each note an oscillator whose gain ramps up
/// over 12 ms and decays exponentially, notes `gap` apart. Pure, so it's
/// testable; `ThemeSoundPlayer` plays it.
public enum ThemeSoundSynth {
    public static let sampleRate: Double = 44_100

    public static func samples(_ spec: Theme.Sound.Spec, sampleRate: Double = sampleRate) -> [Float] {
        let start = 0.01
        let total = start + Double(max(spec.notes.count - 1, 0)) * spec.gap + spec.length + 0.03
        var out = [Float](repeating: 0, count: Int(total * sampleRate))
        for (k, frequency) in spec.notes.enumerated() {
            let t0 = start + Double(k) * spec.gap
            let first = Int(t0 * sampleRate), count = Int((spec.length + 0.03) * sampleRate)
            for i in 0..<count where first + i < out.count {
                let t = Double(i) / sampleRate
                out[first + i] += Float(envelope(t, spec) * wave(spec.wave, phase: frequency * t))
            }
        }
        return out
    }

    /// The sound as a WAV file (16-bit mono PCM): for players that take a file, as Android's does.
    public static func wav(_ spec: Theme.Sound.Spec, sampleRate: Double = sampleRate) -> Data {
        let samples = samples(spec, sampleRate: sampleRate)
        let rate = UInt32(sampleRate), dataSize = UInt32(samples.count * 2)
        var out = Data()
        func put32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        func put16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        out.append(contentsOf: Array("RIFF".utf8)); put32(36 + dataSize); out.append(contentsOf: Array("WAVE".utf8))
        out.append(contentsOf: Array("fmt ".utf8)); put32(16); put16(1); put16(1); put32(rate); put32(rate * 2); put16(2); put16(16)
        out.append(contentsOf: Array("data".utf8)); put32(dataSize)
        for sample in samples {
            let clipped = max(-1, min(1, sample))
            put16(UInt16(bitPattern: Int16((clipped * 32767).rounded())))
        }
        return out
    }

    /// 0.0001 → volume over 12 ms (exponential), then exponential decay to 0.0001 at `length`.
    static func envelope(_ t: Double, _ spec: Theme.Sound.Spec) -> Double {
        let floor = 0.0001, attack = 0.012
        if t <= attack { return floor * pow(spec.volume / floor, t / attack) }
        if t <= spec.length { return spec.volume * pow(floor / spec.volume, (t - attack) / max(spec.length - attack, 0.001)) }
        return 0
    }

    static func wave(_ wave: Theme.Sound.Spec.Wave, phase: Double) -> Double {
        let p = phase - phase.rounded(.down)
        switch wave {
        case .sine: return sin(2 * .pi * p)
        case .square: return p < 0.5 ? 1 : -1
        case .sawtooth: return 2 * p - 1
        case .triangle: return 1 - 4 * abs(p - 0.5)
        }
    }
}

#if os(macOS)
import AudioToolbox

/// Plays short sounds as system sounds. macOS doesn't count those as the app playing audio, so they
/// don't take AirPods from an iPhone that's playing. NSSound counts for seconds after each sound, and
/// a running AVAudioEngine for as long as it runs (Apple: "Tune up your AirPods audio experience", WWDC23).
@MainActor
public enum SystemSound {
    private static var ids: [URL: SystemSoundID] = [:]

    /// `finished` runs when it's over, on a queue of the system's. False when there's no such sound.
    @discardableResult
    public static func play(_ file: URL, finished: (@Sendable () -> Void)? = nil) -> Bool {
        guard let id = id(file) else { return false }
        AudioServicesPlaySystemSoundWithCompletion(id, finished)
        return true
    }

    private static func id(_ file: URL) -> SystemSoundID? {
        if let known = ids[file] { return known }
        var id = SystemSoundID(0)
        guard AudioServicesCreateSystemSoundID(file as CFURL, &id) == noErr else { return nil }
        // Wx has its own setting for sounds: macOS's "Play user interface sound effects" doesn't silence them.
        var isUISound = UInt32(0)
        AudioServicesSetProperty(kAudioServicesPropertyIsUISound, UInt32(MemoryLayout<SystemSoundID>.size), &id,
                                 UInt32(MemoryLayout<UInt32>.size), &isUISound)
        ids[file] = id
        return id
    }
}

/// Plays a theme's completion sound (synthesized, then kept as a file: system sounds play files).
@MainActor
public final class ThemeSoundPlayer {
    public static let shared = ThemeSoundPlayer()
    private var files: [Theme.Sound: URL] = [:]

    public func play(_ sound: Theme.Sound) {
        guard let file = file(sound) else { return }
        SystemSound.play(file)
    }

    func file(_ sound: Theme.Sound) -> URL? {
        if let known = files[sound] { return known }
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "wxnderlist").appendingPathComponent("Sounds")
        let file = folder.appendingPathComponent("\(sound.rawValue).wav")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try ThemeSoundSynth.wav(sound.spec).write(to: file, options: .atomic)
        } catch { return nil } // A sound is a nicety.
        files[sound] = file
        return file
    }
}
#elseif canImport(AVFoundation)
import AVFoundation

/// Plays a theme's completion sound (synthesized; no audio files).
@MainActor
public final class ThemeSoundPlayer {
    public static let shared = ThemeSoundPlayer()
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var started = false
    private var cache: [Theme.Sound: AVAudioPCMBuffer] = [:]

    public func play(_ sound: Theme.Sound) {
        guard let buffer = buffer(sound) else { return }
        do {
            if !started {
                #if os(iOS)
                // Ambient: mixes with whatever's playing (your music keeps going) and
                // follows the silent switch. The default category stops other audio.
                try AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default, options: [.mixWithOthers])
                try AVAudioSession.sharedInstance().setActive(true)
                #endif
                engine.attach(node)
                engine.connect(node, to: engine.mainMixerNode, format: buffer.format)
                try engine.start()
                started = true
            }
            node.scheduleBuffer(buffer, at: nil, options: .interrupts)
            if !node.isPlaying { node.play() }
        } catch {
            // A sound is a nicety.
        }
    }

    private func buffer(_ sound: Theme.Sound) -> AVAudioPCMBuffer? {
        if let cached = cache[sound] { return cached }
        let samples = ThemeSoundSynth.samples(sound.spec)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: ThemeSoundSynth.sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count) }
        cache[sound] = buffer
        return buffer
    }
}
#endif
