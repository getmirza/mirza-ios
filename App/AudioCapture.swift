import AVFoundation
import MirzaCore

/// The microphone as the dictation session uses it (replaced by a fake in the tests).
protocol Microphone: AnyObject {
    /// Called on the audio thread with each block of 16 kHz mono 16-bit audio.
    var onAudio: ((Data) -> Void)? { get set }
    /// Asks for the microphone if the user has not answered yet.
    func requestPermission() async -> Bool
    func start() throws
    func stop()
}

/// The microphone, as 16 kHz mono 16-bit blocks (what the live socket takes).
final class AudioCapture: Microphone {
    enum CaptureError: Error {
        case noInput
    }

    static let target = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: Double(LiveProtocol.sampleRate),
        channels: 1,
        interleaved: true
    )!

    private let engine = AVAudioEngine()

    var onAudio: ((Data) -> Void)?

    func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        // Mixes with other apps' sound, so music or a call screen does not stop the session.
        try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
        try session.setActive(true)

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let converter = AVAudioConverter(from: format, to: AudioCapture.target)
        else { throw CaptureError.noInput }

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let data = AudioCapture.convert(buffer, with: converter), !data.isEmpty else { return }
            self?.onAudio?(data)
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// One microphone block as 16 kHz mono 16-bit little-endian bytes.
    static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> Data? {
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if given {
                inputStatus.pointee = .noDataNow
                return nil
            }
            given = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let samples = output.int16ChannelData else { return nil }
        return Data(bytes: samples[0], count: Int(output.frameLength) * MemoryLayout<Int16>.size)
    }
}
