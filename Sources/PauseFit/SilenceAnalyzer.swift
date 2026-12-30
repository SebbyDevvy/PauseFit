import AVFAudio
import Foundation

/// Finds the pauses in a voice recording.
///
/// It takes the RMS level over 20 ms windows on a 10 ms hop, then picks a mode:
/// - `gated`: at least 20 % of hops are digital silence (≤ −90 dBFS). The
///   threshold is a fixed −60 dBFS.
/// - `roomTone`: the threshold is 30 % of the way from the 10th to the 90th
///   percentile level, clamped to −70…−35 dBFS.
/// - `unreliable`: under 15 dB between those percentiles. No gaps, so the
///   recording keeps its natural length.
///
/// A hop enters silence below the threshold and leaves it above threshold
/// + 4 dB, so a level hovering at the threshold can't chatter. Only one level
/// per hop is held in memory.
public enum SilenceAnalyzer {

    static let windowDuration = 0.020
    static let hopDuration = 0.010
    static let digitalSilenceDBFS: Float = -90
    static let gatedFraction = 0.20
    static let gatedThresholdDBFS: Float = -60
    static let minimumContrastDB: Float = 15
    static let roomToneFraction: Float = 0.30
    static let roomToneClamp: ClosedRange<Float> = -70 ... -35
    static let hysteresisDB: Float = 4
    static let floorDBFS: Float = -120

    // MARK: - Entry points

    /// Analyzes mono samples held in memory — the test path, and anything
    /// already decoded.
    public static func analyze(samples: [Float], sampleRate: Double) -> PauseMap {
        var meter = LevelMeter(sampleRate: sampleRate)
        samples.withUnsafeBufferPointer { meter.consume($0) }
        return classify(meter.finish(), sampleRate: sampleRate, totalFrames: Int64(samples.count))
    }

    /// Analyzes a local audio file, streamed in chunks and downmixed to mono.
    ///
    /// It decodes the whole file, so call it off the main actor. Formats and
    /// lengths are validated before AVFAudio is asked to allocate anything, so
    /// a bad file throws instead of raising an Objective-C exception.
    public static func analyze(fileAt url: URL) throws(PauseFitError) -> PauseMap {
        guard url.isFileURL else { throw .notLocalFile }
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw .fileUnreadable
        }
        let format = file.processingFormat
        let totalFrames = file.length
        guard format.sampleRate > 0, format.channelCount > 0, totalFrames > 0 else {
            throw .unsupportedFormat
        }
        let chunk: AVAudioFrameCount = 1 << 16
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
              format.commonFormat == .pcmFormatFloat32
        else { throw .unsupportedFormat }

        var meter = LevelMeter(sampleRate: format.sampleRate)
        var mono = [Float](repeating: 0, count: Int(chunk))
        let channels = Int(format.channelCount)
        while file.framePosition < totalFrames {
            do {
                try file.read(into: buffer, frameCount: chunk)
            } catch {
                throw .fileUnreadable
            }
            let frames = Int(buffer.frameLength)
            guard frames > 0, let data = buffer.floatChannelData else { break }
            for i in 0..<frames {
                var sum: Float = 0
                for channel in 0..<channels { sum += data[channel][i] }
                mono[i] = sum / Float(channels)
            }
            mono.withUnsafeBufferPointer { meter.consume(UnsafeBufferPointer(rebasing: $0[0..<frames])) }
        }
        return classify(meter.finish(), sampleRate: format.sampleRate, totalFrames: totalFrames)
    }

    // MARK: - Levels

    /// Per-hop window levels in dBFS: hop *i* is the RMS of frames
    /// `[i·hop, i·hop + window)`.
    struct LevelMeter {
        let hopFrames: Int
        private var hopSums: [Double] = []
        private var current: Double = 0
        private var filled = 0

        init(sampleRate: Double) {
            hopFrames = max(1, Int((SilenceAnalyzer.hopDuration * sampleRate).rounded()))
        }

        mutating func consume(_ samples: UnsafeBufferPointer<Float>) {
            for sample in samples {
                current += Double(sample) * Double(sample)
                filled += 1
                if filled == hopFrames {
                    hopSums.append(current)
                    current = 0
                    filled = 0
                }
            }
        }

        /// The window levels. The partial last hop counts as a hop of its own,
        /// so a file's final frames are never ignored.
        mutating func finish() -> Levels {
            if filled > 0 {
                hopSums.append(current * Double(hopFrames) / Double(filled))
                current = 0
                filled = 0
            }
            var levels: [Float] = []
            levels.reserveCapacity(hopSums.count)
            for i in hopSums.indices {
                // Two hops make one 20 ms window; the last window is one hop.
                let next = i + 1 < hopSums.count ? hopSums[i + 1] : nil
                let energy = hopSums[i] + (next ?? 0)
                let frames = Double(hopFrames * (next == nil ? 1 : 2))
                let meanSquare = energy / frames
                let db = meanSquare > 0 ? Float(10 * log10(meanSquare)) : SilenceAnalyzer.floorDBFS
                levels.append(max(SilenceAnalyzer.floorDBFS, db))
            }
            return Levels(dbfs: levels, hopFrames: hopFrames)
        }
    }

    struct Levels {
        var dbfs: [Float]
        var hopFrames: Int
    }

    // MARK: - Classification

    static func classify(_ levels: Levels, sampleRate: Double, totalFrames: Int64) -> PauseMap {
        let dbfs = levels.dbfs
        guard !dbfs.isEmpty else {
            return PauseMap(sampleRate: sampleRate, totalFrames: totalFrames, mode: .unreliable, thresholdDBFS: nil, silentRuns: [])
        }

        let digitallySilent = dbfs.lazy.filter { $0 <= digitalSilenceDBFS }.count
        let mode: PauseMap.AnalysisMode
        let threshold: Float
        if Double(digitallySilent) / Double(dbfs.count) >= gatedFraction {
            mode = .gated
            threshold = gatedThresholdDBFS
        } else {
            let sorted = dbfs.sorted()
            let p10 = percentile(sorted, 0.10)
            let p90 = percentile(sorted, 0.90)
            let contrast = p90 - p10
            guard contrast >= minimumContrastDB else {
                return PauseMap(sampleRate: sampleRate, totalFrames: totalFrames, mode: .unreliable, thresholdDBFS: nil, silentRuns: [])
            }
            mode = .roomTone
            threshold = min(max(p10 + roomToneFraction * contrast, roomToneClamp.lowerBound), roomToneClamp.upperBound)
        }

        let hop = Int64(levels.hopFrames)
        var runs: [Range<Int64>] = []
        var runStart: Int?
        for (i, level) in dbfs.enumerated() {
            if let start = runStart {
                if level > threshold + hysteresisDB {
                    // Window i−1 was the last quiet one; it ends one hop later.
                    runs.append(Int64(start) * hop ..< min(totalFrames, (Int64(i) + 1) * hop))
                    runStart = nil
                }
            } else if level < threshold {
                runStart = i
            }
        }
        if let start = runStart {
            runs.append(Int64(start) * hop ..< totalFrames)
        }
        return PauseMap(
            sampleRate: sampleRate,
            totalFrames: totalFrames,
            mode: mode,
            thresholdDBFS: Double(threshold),
            silentRuns: runs
        )
    }

    private static func percentile(_ sorted: [Float], _ fraction: Double) -> Float {
        let index = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * fraction).rounded())))
        return sorted[index]
    }
}
