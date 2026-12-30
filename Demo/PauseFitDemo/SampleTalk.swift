import AVFAudio
import Foundation

/// Makes a short talk with the device's own voice, over quiet room noise, so
/// the demo has something to play before you choose a recording.
enum SampleTalk {
    struct NoVoice: Error {}

    private static let phrases: [(text: String, pause: Double)] = [
        ("Find a comfortable seat, and let your shoulders drop.", 4),
        ("Take a slow breath in through your nose.", 3),
        ("And let it go.", 5),
        ("Notice where you feel the breath most clearly.", 6),
        ("If your mind wanders, that is fine. Simply come back.", 5),
        ("When you are ready, open your eyes.", 1)
    ]

    /// Starting the voice takes a few seconds, so the talk is made once and kept.
    nonisolated static func write(to url: URL) async throws {
        let files = FileManager.default
        let kept = URL.cachesDirectory.appendingPathComponent("Sample talk.wav")
        if (try? files.copyItem(at: kept, to: url)) != nil { return }
        try await make(url)
        try? files.createDirectory(at: .cachesDirectory, withIntermediateDirectories: true)
        try? files.copyItem(at: url, to: kept)
    }

    private nonisolated static func make(_ url: URL) async throws {
        var samples: [Float] = []
        var rate = 0.0
        let speaker = Speaker()
        for phrase in phrases {
            try Task.checkCancellation()
            let spoken = try await speaker.speak(phrase.text)
            rate = spoken.rate
            samples += spoken.samples
            samples += [Float](repeating: 0, count: Int(phrase.pause * rate))
        }
        for i in samples.indices { samples[i] += .random(in: -0.0015...0.0015) }

        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0]
        else { throw NoVoice() }
        for (i, sample) in samples.enumerated() { channel[i] = sample }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        try file.write(from: buffer)
    }

    /// Speaks one phrase at a time into memory. Queuing several at once can
    /// lose the first one.
    private final class Speaker: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        typealias Speech = (samples: [Float], rate: Double)

        private let synthesizer = AVSpeechSynthesizer()
        private let lock = NSLock()
        private var speech: Speech = ([], 0)
        private var onFinish: ((Speech) -> Void)?
        private var phrase = 0

        override init() {
            super.init()
            synthesizer.delegate = self
        }

        func speak(_ text: String) async throws -> Speech {
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
            utterance.rate = 0.44
            let result = await withCheckedContinuation { continuation in
                let current = lock.withLock {
                    speech = ([], 0)
                    onFinish = { continuation.resume(returning: $0) }
                    phrase += 1
                    return phrase
                }
                synthesizer.write(utterance) { self.add($0) }
                // The first phrase can take 10 seconds. A device without a
                // working voice never finishes.
                DispatchQueue.global().asyncAfter(deadline: .now() + 30) { self.finish(current) }
            }
            guard result.rate > 0, !result.samples.isEmpty else { throw NoVoice() }
            return result
        }

        private func add(_ buffer: AVAudioBuffer) {
            guard let buffer = buffer as? AVAudioPCMBuffer else { return }
            let count = Int(buffer.frameLength), step = buffer.stride
            lock.withLock {
                speech.rate = buffer.format.sampleRate
                if let data = buffer.floatChannelData?[0] {
                    speech.samples += (0..<count).map { data[$0 * step] }
                } else if let data = buffer.int16ChannelData?[0] {
                    speech.samples += (0..<count).map { Float(data[$0 * step]) / 32_768 }
                }
            }
        }

        /// - Parameter only: finish this phrase, and no later one.
        private func finish(_ only: Int? = nil) {
            let (callback, result) = lock.withLock { () -> (((Speech) -> Void)?, Speech) in
                guard only == nil || only == phrase else { return (nil, speech) }
                defer { onFinish = nil }
                return (onFinish, speech)
            }
            callback?(result)
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { finish() }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { finish() }
    }
}
