import Foundation

/// The length you want a recording to be.
public enum TargetLength: Equatable, Hashable, Sendable {
    /// The recording as delivered.
    case natural
    /// A total length; pauses are edited to reach it, clamped to the range.
    case target(Duration)
}

/// The lengths a voice recording's pauses allow, in frames of its sample rate.
public struct LengthRange: Equatable, Sendable {
    public let sampleRate: Double
    public let naturalFrames: Int64
    public let shortestFrames: Int64
    public let longestFrames: Int64

    public init(_ pauseMap: PauseMap) {
        sampleRate = pauseMap.sampleRate
        naturalFrames = pauseMap.totalFrames
        let flexible = pauseMap.flexibleGaps
        shortestFrames = naturalFrames - flexible.reduce(0) { $0 + pauseMap.removableFrames(of: $1) }
        longestFrames = naturalFrames + flexible.reduce(0) { $0 + pauseMap.growthCapFrames(of: $1) }
    }

    public var natural: Duration { .frames(naturalFrames, at: sampleRate) }
    public var shortest: Duration { .frames(shortestFrames, at: sampleRate) }
    public var longest: Duration { .frames(longestFrames, at: sampleRate) }

    /// False when the pauses can't change anything — `unreliable` analysis or
    /// no flexible gaps — so only the natural length is offered.
    public var isAdjustable: Bool { shortestFrames < naturalFrames || longestFrames > naturalFrames }
}
