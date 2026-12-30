import Foundation

/// The rules every gap is classified and edited by.
public enum PauseRules {
    /// Silent runs shorter than this are not gaps at all — a breath, a plosive.
    public static let minimumGap: Duration = .milliseconds(300)
    /// Gaps shorter than this are never edited.
    public static let fixedBelow: Duration = .milliseconds(1500)
    /// A flexible gap never shrinks below this.
    public static let minimumKept: Duration = .milliseconds(1500)
    /// Kept after the phrase before a gap, so its decay is never clipped.
    public static let tailMargin: Duration = .milliseconds(250)
    /// Kept before the phrase after a gap, so its onset is never clipped.
    public static let headMargin: Duration = .milliseconds(150)
    /// A flexible gap grows to at most this multiple of its length…
    public static let maximumGrowthFactor: Int64 = 3
    /// …and by at most this much.
    public static let maximumGrowth: Duration = .seconds(120)
}

/// The silent gaps of one voice recording, classified.
///
/// It's `Codable`, so you can analyze a file once and keep the result. Frames
/// are in the file's sample rate.
public struct PauseMap: Codable, Equatable, Sendable {

    /// Bumped whenever analysis or classification changes, so a cached map
    /// from an older build is re-analyzed rather than trusted.
    public static let currentVersion = 1

    /// How the gaps were found.
    public enum AnalysisMode: String, Codable, Sendable {
        /// Pauses are digital silence, as in audio that went through a noise
        /// gate: a fixed −60 dBFS threshold.
        case gated
        /// Pauses are room tone: a threshold between the quiet and loud levels.
        case roomTone
        /// Too little contrast to tell pauses from speech: natural length only.
        case unreliable
    }

    /// What may happen to a gap.
    public enum GapKind: String, Codable, Sendable {
        /// Silence before the first phrase. Never edited.
        case leading
        /// Silence after the last phrase. Never edited.
        case trailing
        /// Shorter than `PauseRules.fixedBelow`. Never edited.
        case fixed
        /// Shrinks or grows to change the length.
        case flexible
    }

    /// One silent run, `[start, end)` in frames.
    public struct Gap: Codable, Equatable, Sendable {
        public var start: Int64
        public var end: Int64
        public var kind: GapKind

        public init(start: Int64, end: Int64, kind: GapKind) {
            self.start = start
            self.end = end
            self.kind = kind
        }

        public var length: Int64 { end - start }
    }

    public var version: Int
    public var sampleRate: Double
    public var totalFrames: Int64
    public var mode: AnalysisMode
    /// The threshold the gaps were found with; nil when `unreliable`.
    public var thresholdDBFS: Double?
    public var gaps: [Gap]

    /// Classifies raw silent runs into a map.
    ///
    /// - Parameter silentRuns: ascending, non-overlapping `[start, end)` frame
    ///   ranges. Runs under `PauseRules.minimumGap` are dropped unless they
    ///   touch either end of the file.
    public init(
        sampleRate: Double,
        totalFrames: Int64,
        mode: AnalysisMode,
        thresholdDBFS: Double?,
        silentRuns: [Range<Int64>]
    ) {
        self.version = Self.currentVersion
        self.sampleRate = sampleRate
        self.totalFrames = totalFrames
        self.mode = mode
        self.thresholdDBFS = thresholdDBFS

        let minimum = Self.frames(PauseRules.minimumGap, at: sampleRate)
        let fixedBelow = Self.frames(PauseRules.fixedBelow, at: sampleRate)
        var gaps: [Gap] = []
        for run in silentRuns {
            let start = max(0, run.lowerBound)
            let end = min(totalFrames, run.upperBound)
            guard end > start else { continue }
            let kind: GapKind
            if start == 0 {
                kind = .leading
            } else if end == totalFrames {
                kind = .trailing
            } else if end - start < minimum {
                continue
            } else if end - start < fixedBelow || mode == .unreliable {
                kind = .fixed
            } else {
                kind = .flexible
            }
            gaps.append(Gap(start: start, end: end, kind: kind))
        }
        self.gaps = gaps
    }

    /// Whether a cached map can be used as-is.
    public var isCurrent: Bool { version == Self.currentVersion }

    /// The gaps that may change length.
    public var flexibleGaps: [Gap] { gaps.filter { $0.kind == .flexible } }

    /// Frames a flexible gap can lose: everything above `minimumKept`.
    func removableFrames(of gap: Gap) -> Int64 {
        guard gap.kind == .flexible else { return 0 }
        return max(0, gap.length - Self.frames(PauseRules.minimumKept, at: sampleRate))
    }

    /// Frames a flexible gap can gain: up to `min(3 × length, length + 120 s)`.
    func growthCapFrames(of gap: Gap) -> Int64 {
        guard gap.kind == .flexible else { return 0 }
        let byFactor = gap.length * (PauseRules.maximumGrowthFactor - 1)
        return min(byFactor, Self.frames(PauseRules.maximumGrowth, at: sampleRate))
    }

    /// The quiet part of a gap: after the tail margin of the previous phrase,
    /// before the head margin of the next.
    func safeInterior(of gap: Gap) -> Range<Int64> {
        let start = gap.start + Self.frames(PauseRules.tailMargin, at: sampleRate)
        let end = gap.end - Self.frames(PauseRules.headMargin, at: sampleRate)
        return start < end ? start ..< end : gap.start ..< gap.end
    }

    /// Where a flexible gap is edited: the middle of its safe interior.
    func editPoint(of gap: Gap) -> Int64 {
        let interior = safeInterior(of: gap)
        return interior.lowerBound + (interior.upperBound - interior.lowerBound) / 2
    }

    static func frames(_ duration: Duration, at sampleRate: Double) -> Int64 {
        Int64((duration.seconds * sampleRate).rounded())
    }
}

extension Duration {
    /// Seconds as a `Double`.
    var seconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) / 1e18
    }

    /// A duration from a frame count.
    static func frames(_ frames: Int64, at sampleRate: Double) -> Duration {
        .seconds(Double(frames) / sampleRate)
    }
}
