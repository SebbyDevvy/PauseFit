import Foundation

/// Lengthens a pause with the sound already in it.
///
/// Added frames are a walk through the quiet part of the same gap: back from
/// the edit point, forward again, past it, and back to where it started. Each
/// turn repeats the frame it turns on, so the sound never jumps, at the ends or
/// in the middle, and no crossfade is needed.
enum RoomTone {
    /// A stretch of source frames, played forward or backward.
    struct Run: Equatable {
        var start: Int64
        var count: Int64
        var isReversed: Bool
    }

    /// At most this much tone is used on each side of the edit point.
    static let reach: Duration = .seconds(5)

    /// The runs that add exactly `count` frames at `point`.
    ///
    /// - Parameter tone: the quiet source frames to use. Contains `point`, or
    ///   ends at it.
    static func runs(adding count: Int64, at point: Int64, tone: Range<Int64>) -> [Run] {
        let before = point - tone.lowerBound
        let after = tone.upperBound - point
        guard count > 0, before >= 0, after >= 0, before + after > 0 else { return [] }

        // Equal laps, rather than full ones and a short last one, which could
        // repeat a few milliseconds of sound.
        let fullLap = 2 * (before + after)
        let laps = (count + fullLap - 1) / fullLap
        var runs: [Run] = []
        for lap in 0..<laps {
            let frames = count * (lap + 1) / laps - count * lap / laps
            let half = frames / 2
            // Split between the two sides in proportion, so both can hold it.
            let back = min(before, (half * before + before + after - 1) / (before + after))
            let forward = half - back
            if back > 0 {
                runs.append(Run(start: point - back, count: back, isReversed: true))
                runs.append(Run(start: point - back, count: back, isReversed: false))
            }
            if forward > 0 {
                runs.append(Run(start: point, count: forward, isReversed: false))
                runs.append(Run(start: point, count: forward, isReversed: true))
            }
            if frames % 2 == 1 {
                // An odd frame repeats the one next to the edit point.
                let start = forward > 0 || before == 0 ? point : point - 1
                runs.append(Run(start: start, count: 1, isReversed: false))
            }
        }
        return runs
    }
}
