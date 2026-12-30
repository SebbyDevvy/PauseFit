import Foundation

/// Turns a pause map and a chosen length into a `TimelinePlan` that totals the
/// target to the frame.
///
/// - Shrinking: every flexible gap loses time in proportion to what it can lose.
/// - Growing: every flexible gap grows by one factor of its length. A gap that
///   reaches its cap drops out, and the rest share what is left.
///
/// Edits happen in the middle of each gap, away from the speech on both sides,
/// so speech is never cut and never time-stretched.
public enum TimelinePlanner {

    public static func plan(_ pauseMap: PauseMap, length: TargetLength) -> TimelinePlan {
        let range = LengthRange(pauseMap)
        let natural = pauseMap.totalFrames

        let requestedFrames: Int64
        switch length {
        case .natural: requestedFrames = natural
        case .target(let duration): requestedFrames = PauseMap.frames(duration, at: pauseMap.sampleRate)
        }
        let target = min(max(requestedFrames, range.shortestFrames), range.longestFrames)
        let wasClamped = target != requestedFrames

        let flexible = pauseMap.flexibleGaps
        var edits = [Int64](repeating: 0, count: flexible.count)  // negative removes, positive inserts
        if target < natural {
            let removable = flexible.map { pauseMap.removableFrames(of: $0) }
            let shares = proportionalShares(of: natural - target, weights: removable)
            edits = shares.map { -$0 }
        } else if target > natural {
            let lengths = flexible.map(\.length)
            let caps = flexible.map { pauseMap.growthCapFrames(of: $0) }
            edits = waterFill(target - natural, lengths: lengths, caps: caps)
        }

        var segments: [TimelinePlan.Segment] = []
        var sourceCursor: Int64 = 0
        var outputCursor: Int64 = 0
        func emit(upTo sourceEnd: Int64) {
            let length = sourceEnd - sourceCursor
            guard length > 0 else { return }
            if let last = segments.last,
               last.sourceEnd == sourceCursor, last.outputEnd == outputCursor {
                segments[segments.count - 1].length += length
            } else {
                segments.append(.init(outputStart: outputCursor, sourceStart: sourceCursor, length: length))
            }
            sourceCursor = sourceEnd
            outputCursor += length
        }
        for (gap, edit) in zip(flexible, edits) where edit != 0 {
            let point = pauseMap.editPoint(of: gap)
            if edit < 0 {
                let removed = -edit
                let cutStart = point - removed / 2
                emit(upTo: cutStart)
                sourceCursor = cutStart + removed
            } else {
                emit(upTo: point)
                outputCursor += edit
            }
        }
        emit(upTo: natural)

        // Phrase starts are output frames, so they need the segments first.
        let draft = TimelinePlan(
            sampleRate: pauseMap.sampleRate,
            totalFrames: outputCursor,
            segments: segments,
            requested: length,
            wasClamped: wasClamped,
            phraseStarts: []
        )
        return TimelinePlan(
            sampleRate: draft.sampleRate,
            totalFrames: draft.totalFrames,
            segments: draft.segments,
            requested: length,
            wasClamped: wasClamped,
            phraseStarts: phraseStarts(pauseMap, in: draft)
        )
    }

    /// Phrase starts in output frames: frame 0 when there is no leading gap,
    /// then the end of every gap but the trailing one.
    private static func phraseStarts(_ pauseMap: PauseMap, in plan: TimelinePlan) -> [Int64] {
        var starts: [Int64] = []
        if pauseMap.gaps.first?.kind != .leading { starts.append(0) }
        for gap in pauseMap.gaps where gap.kind != .trailing {
            starts.append(plan.outputFrame(forSource: gap.end))
        }
        return starts
    }

    // MARK: - Allocation

    /// Splits `total` across `weights` in proportion, rounding by largest
    /// remainder so the parts sum to `total` exactly. No part exceeds its
    /// weight while `total ≤ Σ weights`.
    static func proportionalShares(of total: Int64, weights: [Int64]) -> [Int64] {
        let sum = weights.reduce(0, +)
        guard total > 0, sum > 0 else { return weights.map { _ in 0 } }
        let exact = weights.map { Double(total) * Double($0) / Double(sum) }
        return largestRemainder(exact, total: total)
    }

    /// Grows each gap by one factor of its length, capping gaps that would
    /// exceed their cap and sharing the remainder among the rest.
    static func waterFill(_ total: Int64, lengths: [Int64], caps: [Int64]) -> [Int64] {
        var exact = [Double](repeating: 0, count: lengths.count)
        var active = Set(lengths.indices.filter { lengths[$0] > 0 && caps[$0] > 0 })
        var remaining = Double(total)
        while !active.isEmpty {
            let activeLength = active.reduce(0.0) { $0 + Double(lengths[$1]) }
            let factor = remaining / activeLength
            let capped = active.filter { factor * Double(lengths[$0]) >= Double(caps[$0]) }
            if capped.isEmpty {
                for index in active { exact[index] = factor * Double(lengths[index]) }
                break
            }
            for index in capped {
                exact[index] = Double(caps[index])
                remaining -= Double(caps[index])
                active.remove(index)
            }
        }
        return largestRemainder(exact, total: total)
    }

    /// Floors every part, then hands the frames still missing to the parts
    /// with the largest fractional remainders (ties: earliest first).
    private static func largestRemainder(_ exact: [Double], total: Int64) -> [Int64] {
        var parts = exact.map { Int64($0.rounded(.down)) }
        var missing = total - parts.reduce(0, +)
        let remainder = { (index: Int) in exact[index] - exact[index].rounded(.down) }
        // Only parts with a fraction take a frame: a part sitting exactly on
        // its cap or weight has none, and must never be pushed past it.
        let fractional = exact.indices.filter { remainder($0) > 0 }
        let order = (fractional.isEmpty ? Array(exact.indices) : fractional).sorted {
            remainder($0) == remainder($1) ? $0 < $1 : remainder($0) > remainder($1)
        }
        var index = 0
        while missing > 0, !order.isEmpty {
            parts[order[index % order.count]] += 1
            missing -= 1
            index += 1
        }
        return parts
    }
}
