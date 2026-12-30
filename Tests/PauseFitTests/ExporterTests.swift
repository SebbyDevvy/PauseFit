import AVFAudio
import Foundation
import Testing
@testable import PauseFit

/// Exports real files and compares them with the recording, sample by sample.
@Suite("Export")
final class ExporterTests {
    private let folder: URL
    private static let rate = 44_100.0

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("PauseFitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Speech, a 3 s pause, speech, a 5 s pause, speech, over room tone.
    private func recording(_ name: String = "talk.wav", channels: Int = 1) throws -> URL {
        var random = SeededGenerator(state: 42)
        var samples: [Float] = []
        for (seconds, isSpeech) in [(2.0, true), (3.0, false), (2.0, true), (5.0, false), (2.0, true)] {
            for _ in 0..<Int(seconds * Self.rate) {
                let tone = Float.random(in: -0.002...0.002, using: &random)
                let voice = isSpeech ? 0.3 * sin(Float(samples.count) * 2 * .pi * 210 / Float(Self.rate)) : 0
                samples.append(voice + tone)
            }
        }
        let url = folder.appendingPathComponent(name)
        // The right channel is the left one at half level, to catch a mix-up.
        try Self.write((0..<channels).map { c in samples.map { $0 / Float(c + 1) } }, to: url)
        return url
    }

    private static func write(_ channels: [[Float]], to url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels.count,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let count = channels[0].count
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)))
        for (c, samples) in channels.enumerated() {
            for i in 0..<count { buffer.floatChannelData![c][i] = samples[i] }
        }
        buffer.frameLength = AVAudioFrameCount(count)
        try file.write(from: buffer)
    }

    private func samples(_ url: URL) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return (0..<Int(file.processingFormat.channelCount)).map {
            Array(UnsafeBufferPointer(start: buffer.floatChannelData![$0], count: Int(buffer.frameLength)))
        }
    }

    private func level(_ samples: ArraySlice<Float>) -> Float {
        10 * log10(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))
    }

    @Test("Speech comes out untouched, and the length is right to the frame", arguments: [9.5, 11, 14, 17.3, 25], [1, 2])
    func speechIsUntouched(seconds: Double, channels: Int) throws {
        let source = try recording(channels: channels)
        let output = folder.appendingPathComponent("out.wav")
        let map = try SilenceAnalyzer.analyze(fileAt: source)
        #expect(map.flexibleGaps.count == 2)
        let plan = TimelinePlanner.plan(map, length: .target(.seconds(seconds)))
        #expect(!plan.wasClamped)

        try PauseFitExporter.export(plan, pauseMap: map, from: source, to: output)

        let before = try samples(source), after = try samples(output)
        #expect(after.count == channels)
        for c in 0..<channels {
            #expect(after[c].count == Int((seconds * Self.rate).rounded()))
            // Everything between the pauses.
            var start: Int64 = 0
            for gap in map.gaps + [.init(start: map.totalFrames, end: map.totalFrames, kind: .trailing)] {
                let at = Int(plan.outputFrame(forSource: start))
                let count = Int(gap.start - start)
                #expect(before[c][Int(start) ..< Int(start) + count] == after[c][at ..< at + count])
                start = gap.end
            }
        }
    }

    @Test("A longer pause keeps the room's sound at the same level, with no dead air")
    func roomToneFillsPauses() throws {
        let source = try recording()
        let output = folder.appendingPathComponent("out.wav")
        let map = try SilenceAnalyzer.analyze(fileAt: source)
        let plan = TimelinePlanner.plan(map, length: .target(.seconds(25)))
        try PauseFitExporter.export(plan, pauseMap: map, from: source, to: output)

        let before = try samples(source)[0], after = try samples(output)[0]
        let gap = map.flexibleGaps[1]
        let original = level(before[Int(gap.start) + 5_000 ..< Int(gap.end) - 5_000])
        let window = Int(Self.rate / 10)
        for (a, b) in zip(plan.segments, plan.segments.dropFirst()) {
            for start in stride(from: Int(a.outputEnd), to: Int(b.outputStart) - window, by: window) {
                #expect(abs(level(after[start ..< start + window]) - original) < 1)
            }
        }
    }

    @Test("A shorter pause stays at the room's level through the cut")
    func cutIsSmooth() throws {
        let source = try recording()
        let output = folder.appendingPathComponent("out.wav")
        let map = try SilenceAnalyzer.analyze(fileAt: source)
        let plan = TimelinePlanner.plan(map, length: .target(.seconds(9.5)))
        try PauseFitExporter.export(plan, pauseMap: map, from: source, to: output)

        let after = try samples(output)[0]
        let frames = Int(Self.rate * 0.02)
        for segment in plan.segments.dropFirst() {
            let cut = Int(segment.outputStart)
            let around = level(after[cut - 5 * frames ..< cut])
            #expect(abs(level(after[cut ..< cut + frames]) - around) < 1.5)
        }
    }

    @Test("Every output type opens again at the planned length", arguments: PauseFitExporter.supportedExtensions)
    func outputTypes(type: String) throws {
        let source = try recording()
        let output = folder.appendingPathComponent("out.\(type)")
        let map = try SilenceAnalyzer.analyze(fileAt: source)
        let plan = TimelinePlanner.plan(map, length: .target(.seconds(20)))
        try PauseFitExporter.export(plan, pauseMap: map, from: source, to: output)
        #expect(try AVAudioFile(forReading: output).length == plan.totalFrames)
    }

    @Test("An m4a recording can be read back in")
    func compressedInput() throws {
        let wav = try recording()
        let compressed = folder.appendingPathComponent("talk.m4a")
        let map = try SilenceAnalyzer.analyze(fileAt: wav)
        try PauseFitExporter.export(TimelinePlanner.plan(map, length: .natural), pauseMap: map, from: wav, to: compressed)

        let second = try SilenceAnalyzer.analyze(fileAt: compressed)
        #expect(second.flexibleGaps.count == 2)
        let plan = TimelinePlanner.plan(second, length: .target(.seconds(20)))
        let output = folder.appendingPathComponent("out.wav")
        try PauseFitExporter.export(plan, pauseMap: second, from: compressed, to: output)
        #expect(try AVAudioFile(forReading: output).length == plan.totalFrames)
    }

    @Test("It never replaces a file unless told to, and never the recording")
    func protectsFiles() throws {
        let source = try recording()
        let original = try Data(contentsOf: source)
        let output = folder.appendingPathComponent("out.wav")
        try Data("keep me".utf8).write(to: output)
        let map = try SilenceAnalyzer.analyze(fileAt: source)
        let plan = TimelinePlanner.plan(map, length: .target(.seconds(20)))

        #expect(throws: PauseFitError.outputExists) {
            try PauseFitExporter.export(plan, pauseMap: map, from: source, to: output)
        }
        #expect(try Data(contentsOf: output) == Data("keep me".utf8))

        let link = folder.appendingPathComponent("link.wav")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        for same in [source, link] {
            #expect(throws: PauseFitError.outputIsInput) {
                try PauseFitExporter.export(plan, pauseMap: map, from: source, to: same, overwrite: true)
            }
        }
        #expect(try Data(contentsOf: source) == original)

        try PauseFitExporter.export(plan, pauseMap: map, from: source, to: output, overwrite: true)
        #expect(try AVAudioFile(forReading: output).length == plan.totalFrames)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".pausefit-") }
        #expect(left.isEmpty)
    }

    @Test("A plan for another recording, an unknown type and a missing file are refused")
    func refusals() throws {
        let source = try recording()
        let map = try SilenceAnalyzer.analyze(fileAt: source)
        let plan = TimelinePlanner.plan(map, length: .natural)
        let other = PauseMap(sampleRate: Self.rate, totalFrames: 10, mode: .gated, thresholdDBFS: -60, silentRuns: [])

        #expect(throws: PauseFitError.pauseMapMismatch) {
            try PauseFitExporter.export(plan, pauseMap: other, from: source, to: folder.appendingPathComponent("a.wav"))
        }
        #expect(throws: PauseFitError.unsupportedOutputType) {
            try PauseFitExporter.export(plan, pauseMap: map, from: source, to: folder.appendingPathComponent("a.mp3"))
        }
        #expect(throws: PauseFitError.fileUnreadable) {
            try SilenceAnalyzer.analyze(fileAt: folder.appendingPathComponent("missing.wav"))
        }
    }
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
