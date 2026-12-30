import PauseFit
import SwiftUI

/// The recording and its new version, drawn to the same scale. Speech keeps
/// its width, and only the space between moves.
struct TimelineBars: View {
    let map: PauseMap
    let range: LengthRange
    let plan: TimelinePlan
    let version: DemoModel.Version
    /// The place now playing, as a frame of the original.
    let place: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            row("Original", duration: range.natural, isActive: version == .original) { $0 }
            row("New", duration: plan.duration, isActive: version == .new) { plan.outputFrame(forSource: $0) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timeline")
        .accessibilityValue(
            "Original \(spoken(range.natural)), new version \(spoken(plan.duration)). \(map.flexibleGaps.count) pauses change."
        )
    }

    private func row(
        _ title: String, duration: Duration, isActive: Bool, position: @escaping (Int64) -> Int64
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(clock(duration)).monospacedDigit()
            }
            .font(.subheadline)
            .foregroundStyle(isActive ? .primary : .secondary)

            Canvas { context, size in
                let scale = size.width / Double(range.longestFrames)
                let end = position(map.totalFrames)
                context.fill(
                    Path(roundedRect: CGRect(x: 0, y: 0, width: Double(end) * scale, height: size.height), cornerRadius: 6),
                    with: .color(.accentColor.opacity(0.18))
                )
                for speech in spokenParts {
                    let x = Double(position(speech.lowerBound)) * scale
                    let width = max(1, Double(speech.count) * scale)
                    context.fill(
                        Path(roundedRect: CGRect(x: x, y: 6, width: width, height: size.height - 12), cornerRadius: 2),
                        with: .color(.accentColor)
                    )
                }
                if isActive {
                    let x = min(Double(position(place)) * scale, size.width - 2)
                    context.fill(Path(CGRect(x: x, y: 0, width: 2, height: size.height)), with: .color(.primary))
                }
            }
            .frame(height: 44)
        }
    }

    /// The source frames between the pauses that can change.
    private var spokenParts: [Range<Int64>] {
        var parts: [Range<Int64>] = []
        var start: Int64 = 0
        for gap in map.gaps where gap.kind != .fixed {
            if gap.start > start { parts.append(start ..< gap.start) }
            start = gap.end
        }
        if start < map.totalFrames { parts.append(start ..< map.totalFrames) }
        return parts
    }
}

func clock(_ duration: Duration) -> String {
    let duration = Duration.seconds(duration.seconds.rounded())
    return duration.formatted(.time(pattern: duration >= .seconds(3600) ? .hourMinuteSecond : .minuteSecond))
}

func spoken(_ duration: Duration) -> String {
    Duration.seconds(duration.seconds.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
}
