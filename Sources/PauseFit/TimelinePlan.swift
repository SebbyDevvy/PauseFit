import Foundation

/// A recording at one chosen length: which source frames play at which output
/// frames. The space between two segments is added pause. `PauseFitExporter`
/// fills it with room tone; a live player can schedule each segment at its
/// output frame and leave the space silent.
public struct TimelinePlan: Equatable, Sendable {

    /// A contiguous run of the recording, placed on the output timeline.
    public struct Segment: Equatable, Sendable {
        public var outputStart: Int64
        public var sourceStart: Int64
        public var length: Int64

        public var outputEnd: Int64 { outputStart + length }
        public var sourceEnd: Int64 { sourceStart + length }
    }

    /// Frames are in the recording's sample rate.
    public let sampleRate: Double
    /// The output length — equal to the clamped target, to the frame.
    public let totalFrames: Int64
    /// Ascending and non-overlapping in both output and source frames.
    public let segments: [Segment]
    /// What was asked for.
    public let requested: TargetLength
    /// True when the request fell outside the `LengthRange` and was clamped.
    public let wasClamped: Bool
    /// Output frames where a phrase begins: the end of every non-trailing gap,
    /// plus frame 0 when the recording opens on speech.
    public let phraseStarts: [Int64]

    public var duration: Duration { .frames(totalFrames, at: sampleRate) }

    /// The segments still to play from `outputFrame`, the first one trimmed to
    /// start there. This is what every start, resume and seek schedules.
    public func segments(from outputFrame: Int64) -> [Segment] {
        segments.compactMap { segment in
            if segment.outputEnd <= outputFrame { return nil }
            guard segment.outputStart < outputFrame else { return segment }
            let skipped = outputFrame - segment.outputStart
            return Segment(
                outputStart: outputFrame,
                sourceStart: segment.sourceStart + skipped,
                length: segment.length - skipped
            )
        }
    }

    /// The nearest phrase start within `tolerance` of `outputFrame`, or the
    /// frame itself — so a scrub that lands just before or after a phrase
    /// starts the phrase rather than its middle.
    public func snappedSeekTarget(_ outputFrame: Int64, tolerance: Duration = .seconds(2)) -> Int64 {
        let clamped = min(max(0, outputFrame), totalFrames)
        let window = PauseMap.frames(tolerance, at: sampleRate)
        let nearest = phraseStarts.min { abs($0 - clamped) < abs($1 - clamped) }
        guard let nearest, abs(nearest - clamped) <= window else { return clamped }
        return nearest
    }

    /// Converts a duration on the output timeline to a frame, clamped.
    public func frame(at position: Duration) -> Int64 {
        min(max(0, PauseMap.frames(position, at: sampleRate)), totalFrames)
    }

    /// Converts an output frame to a duration.
    public func position(ofFrame frame: Int64) -> Duration {
        .frames(frame, at: sampleRate)
    }

    /// The source frame playing at `outputFrame`. Inside inserted silence it
    /// is the point the silence was inserted at; past the end, the source end.
    public func sourceFrame(forOutput outputFrame: Int64) -> Int64 {
        var previousEnd: Int64 = 0
        for segment in segments {
            if outputFrame < segment.outputStart { return previousEnd }
            if outputFrame < segment.outputEnd { return segment.sourceStart + (outputFrame - segment.outputStart) }
            previousEnd = segment.sourceEnd
        }
        return previousEnd
    }

    /// The output frame a source frame plays at. A frame inside a removed
    /// stretch maps to the cut.
    public func outputFrame(forSource sourceFrame: Int64) -> Int64 {
        var previousEnd: Int64 = 0
        for segment in segments {
            if sourceFrame < segment.sourceStart { return previousEnd }
            if sourceFrame < segment.sourceEnd { return segment.outputStart + (sourceFrame - segment.sourceStart) }
            previousEnd = segment.outputEnd
        }
        return previousEnd
    }
}
