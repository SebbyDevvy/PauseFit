import Foundation

/// One length to offer, such as a button in a player.
public struct LengthOption: Equatable, Hashable, Sendable {
    /// The label, in whole minutes.
    public let minutes: Int
    /// What to plan when it is chosen. The natural option plays the recording
    /// exactly, even though its label is rounded.
    public let length: TargetLength

    public var isNatural: Bool { length == .natural }
}

public enum LengthOptions {

    /// At most this many options.
    public static let maximumCount = 4
    /// Every option is at least this many minutes from every other.
    public static let minimumSpacing = 2

    /// The options for one recording, ascending:
    ///
    /// 1. the natural length, labelled to the nearest minute;
    /// 2. one option below it: the nearest multiple of 5, else the shortest
    ///    whole minute in range — likewise one above, else the longest;
    /// 3. the remaining slots: more multiples of 5, nearest the natural first.
    ///
    /// Each side is filled before the extras, so multiples on one side can
    /// never crowd out the only shorter (or longer) choice.
    ///
    /// Every option is a whole minute, at least `minimumSpacing` from every
    /// other, and at most `maximumCount` in all.
    public static func suggest(for range: LengthRange) -> [LengthOption] {
        let natural = max(1, Int((range.natural.seconds / 60).rounded()))
        var chosen = [natural]
        guard range.isAdjustable else { return [LengthOption(minutes: natural, length: .natural)] }

        let shortest = max(1, Int((range.shortest.seconds / 60).rounded(.up)))
        let longest = Int((range.longest.seconds / 60).rounded(.down))
        func fits(_ minutes: Int) -> Bool {
            chosen.count < maximumCount && chosen.allSatisfy { abs($0 - minutes) >= minimumSpacing }
        }

        if shortest <= longest {
            // Nearest the natural length first, and the shorter one on a tie.
            // Spelled out because Swift 6.1 can't type-check it as one expression.
            func isNearer(_ first: Int, _ second: Int) -> Bool {
                let firstDistance = abs(first - natural)
                let secondDistance = abs(second - natural)
                if firstDistance == secondDistance { return first < second }
                return firstDistance < secondDistance
            }
            let firstMultiple: Int = (shortest + 4) / 5 * 5
            let multiplesOfFive = Array(stride(from: firstMultiple, through: longest, by: 5)).sorted(by: isNearer)
            if let below = multiplesOfFive.first(where: { $0 < natural && fits($0) }) {
                chosen.append(below)
            } else if shortest < natural, fits(shortest) {
                chosen.append(shortest)
            }
            if let above = multiplesOfFive.first(where: { $0 > natural && fits($0) }) {
                chosen.append(above)
            } else if longest > natural, fits(longest) {
                chosen.append(longest)
            }
            for minutes in multiplesOfFive where fits(minutes) {
                chosen.append(minutes)
            }
        }

        return chosen.sorted().map { minutes in
            LengthOption(minutes: minutes, length: minutes == natural ? .natural : .target(.seconds(minutes * 60)))
        }
    }
}
