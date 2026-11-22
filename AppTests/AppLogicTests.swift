import AVFoundation
import MirzaCore
import XCTest
@testable import MirzaKeyboard

final class AppLogicTests: XCTestCase {
    private func emptyDefaults() -> UserDefaults {
        let name = "tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testTheDefaultsAreFastCleanupBothLanguagesFiveMinutes() {
        let settings = AppSettings(defaults: emptyDefaults())
        XCTAssertEqual(settings.cleanup, .speed)
        XCTAssertEqual(settings.languages.hints, ["fa", "en"])
        XCTAssertEqual(settings.idleTimeout, 300)
    }

    func testChosenSettingsAreRead() {
        let defaults = emptyDefaults()
        defaults.set("off", forKey: AppSettings.cleanupKey)
        defaults.set("persian", forKey: AppSettings.languagesKey)
        defaults.set(15, forKey: AppSettings.idleMinutesKey)
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.cleanup, .off)
        XCTAssertEqual(settings.languages.hints, ["fa"])
        XCTAssertEqual(settings.idleTimeout, 900)

        // Values this version does not know fall back to the defaults.
        defaults.set("turbo", forKey: AppSettings.cleanupKey)
        defaults.set(7, forKey: AppSettings.idleMinutesKey)
        XCTAssertEqual(AppSettings(defaults: defaults).cleanup, .speed)
        XCTAssertEqual(AppSettings(defaults: defaults).idleTimeout, 300)
        XCTAssertEqual(LanguageChoice.english.hints, ["en"])
    }

    func testMicrophoneBlocksBecome16kMono16Bit() throws {
        // One second of a 440 Hz tone as the phone's microphone gives it: 48 kHz, float.
        let source = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let converter = try XCTUnwrap(AVAudioConverter(from: source, to: AudioCapture.target))
        var bytes = 0
        var loudest: Int16 = 0
        for block in 0..<10 {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4800))
            buffer.frameLength = 4800
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            for frame in 0..<4800 {
                samples[frame] = 0.5 * sin(2 * .pi * 440 * Float(block * 4800 + frame) / 48_000)
            }
            let data = try XCTUnwrap(AudioCapture.convert(buffer, with: converter))
            XCTAssertEqual(data.count % 2, 0)
            bytes += data.count
            data.withUnsafeBytes { raw in
                for sample in raw.bindMemory(to: Int16.self) { loudest = max(loudest, sample) }
            }
        }
        // About 16000 samples (32000 bytes); the converter may hold back a few at the end.
        XCTAssertGreaterThan(bytes, 31_000)
        XCTAssertLessThanOrEqual(bytes, 32_000)
        // Half of full scale, give or take the filter.
        XCTAssertGreaterThan(loudest, 14_000)
        XCTAssertLessThan(loudest, 18_500)
        XCTAssertEqual(AudioCapture.target.sampleRate, Double(LiveProtocol.sampleRate))
    }

    func testTheRouterGivesAudioOnlyToTheRunningDictation() async {
        let router = AudioRouter()
        router.push(Data([1]))  // nobody is dictating: dropped
        let first = router.begin()
        router.push(Data([2]))
        router.push(Data([3]))
        router.end()
        router.push(Data([4]))
        var heard: [Data] = []
        for await block in first { heard.append(block) }
        XCTAssertEqual(heard, [Data([2]), Data([3])])

        // A new dictation ends the old one's audio.
        let second = router.begin()
        let third = router.begin()
        router.push(Data([5]))
        router.end()
        var old: [Data] = []
        for await block in second { old.append(block) }
        var new: [Data] = []
        for await block in third { new.append(block) }
        XCTAssertEqual(old, [])
        XCTAssertEqual(new, [Data([5])])
    }
}
