#if os(macOS)
import CoreAudio
import Foundation
import Testing
@testable import WxCore

/// Our sounds never make macOS think the app is playing audio: that takes AirPods from an iPhone.
@MainActor
struct SystemSoundTests {
    /// Whether Core Audio says this process is playing.
    private func playing() -> Bool {
        var ours = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var pid = getpid(), process = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &ours, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process)
        guard process != kAudioObjectUnknown else { return false }
        var running = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningOutput,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var on = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(process, &running, 0, nil, &size, &on)
        return on == 1
    }

    @Test func playingASoundIsntTheAppPlayingAudio() async throws {
        // Too quiet to hear, so testing makes no noise.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("quiet-\(UUID().uuidString).wav")
        try ThemeSoundSynth.wav(.init(label: "Quiet", wave: .sine, notes: [440], gap: 0, length: 0.3, volume: 0.0001)).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        #expect(SystemSound.play(file))
        for _ in 0..<25 {
            #expect(!playing())
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func everyThemesSoundIsAFile() throws {
        for sound in Theme.Sound.allCases {
            let file = try #require(ThemeSoundPlayer.shared.file(sound))
            #expect(try Data(contentsOf: file) == ThemeSoundSynth.wav(sound.spec))
        }
    }
}
#endif
