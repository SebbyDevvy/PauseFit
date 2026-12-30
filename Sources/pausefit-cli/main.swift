import Foundation
import PauseFit

let usage = """
    Make spoken audio longer or shorter by changing only its pauses.

    usage: pausefit <recording>                       show the lengths it can have
           pausefit <recording> --minutes <n> [options]

    options:
      --minutes <n>     the length you want, such as 15 or 12.5
      --seconds <n>     the same, in seconds
      -o, --output <file>
                        where to save it: wav, aiff, caf or m4a
                        (default: next to the recording, as "<name> 15 min.m4a")
      --closest         if the length can't be reached, use the closest one
      --force           replace the output if it exists
      -h, --help        show this help
    """

/// Exit codes: 1 when the job can't be done, 2 when the command is wrong.
func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("pausefit: \(message)\n".utf8))
    exit(code)
}

func clock(_ duration: Duration, _ rounding: FloatingPointRoundingRule = .toNearestOrAwayFromZero) -> String {
    let seconds = Int((Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18).rounded(rounding))
    let (hours, minutes) = (seconds / 3600, seconds / 60 % 60)
    let rest = String(format: "%02d", seconds % 60)
    return hours > 0 ? "\(hours):\(String(format: "%02d", minutes)):\(rest)" : "\(minutes):\(rest)"
}

func explain(_ error: any Error, input: URL, output: URL) -> String {
    switch error as? PauseFitError {
    case .fileUnreadable, .notLocalFile: "can't read \(input.path)"
    case .unsupportedFormat: "\(input.lastPathComponent) is empty, or has a format that isn't supported (mono and stereo are)"
    case .unsupportedOutputType: "the output has to end in .wav, .aiff, .caf or .m4a"
    case .outputExists: "\(output.path) already exists; add --force to replace it"
    case .outputIsInput: "the output is the recording itself; choose another name"
    case .writeFailed: "can't write \(output.path)"
    case .pauseMapMismatch: "\(input.lastPathComponent) changed while it was being read"
    case nil: error.localizedDescription
    }
}

// MARK: - Arguments

var input: String?
var output: String?
var target: (duration: Duration, label: String)?
var useClosest = false
var overwrite = false

var arguments = Array(CommandLine.arguments.dropFirst())
@MainActor func value(for option: String) -> String {
    guard !arguments.isEmpty else { fail("\(option) needs a value", code: 2) }
    return arguments.removeFirst()
}
@MainActor func length(for option: String, unit: Double, name: String) -> (Duration, String) {
    let text = value(for: option)
    // The limit keeps frame counts well inside Int64.
    guard let number = Double(text), number > 0, number * unit <= 604_800 else {
        fail("\(option) needs a number above 0, not \"\(text)\"", code: 2)
    }
    return (.seconds(number * unit), "\(text) \(name)")
}

var onlyFiles = false
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case _ where onlyFiles || !argument.hasPrefix("-"):
        guard input == nil else { fail("one recording at a time, please", code: 2) }
        input = argument
    case "--": onlyFiles = true
    case "-h", "--help": print(usage); exit(0)
    case "--minutes": target = length(for: argument, unit: 60, name: "min")
    case "--seconds": target = length(for: argument, unit: 1, name: "sec")
    case "-o", "--output": output = value(for: argument)
    case "--closest": useClosest = true
    case "--force": overwrite = true
    default: fail("unknown option \(argument)\n\n\(usage)", code: 2)
    }
}
guard let input else { fail("which recording?\n\n\(usage)", code: 2) }
if target == nil, output != nil { fail("add --minutes or --seconds to say how long it should be", code: 2) }

// MARK: - Work

let source = URL(fileURLWithPath: input)
let destination = output.map { URL(fileURLWithPath: $0) }
    ?? source.deletingLastPathComponent().appendingPathComponent(
        "\(source.deletingPathExtension().lastPathComponent) \(target?.label ?? "").m4a")

do {
    let map = try SilenceAnalyzer.analyze(fileAt: source)
    let range = LengthRange(map)
    // Rounded inward, so every length shown can be asked for.
    let (shortest, longest) = (clock(range.shortest, .up), clock(range.longest, .down))

    guard let target else {
        print("Length     \(clock(range.natural))")
        if range.isAdjustable {
            print("Can be     \(shortest) to \(longest)")
            print("Pauses     \(map.flexibleGaps.count) that can change")
            let options = LengthOptions.suggest(for: range).filter { !$0.isNatural }.map { "\($0.minutes)" }
            if !options.isEmpty { print("Try        --minutes \(options.joined(separator: ", "))") }
        } else if map.mode == .unreliable {
            print("Its pauses can't be told apart from the speech, so the length can't change.")
        } else {
            print("It has no pauses of 1.5 seconds or more, so the length can't change.")
        }
        exit(0)
    }

    let plan = TimelinePlanner.plan(map, length: .target(target.duration))
    if plan.wasClamped, !useClosest {
        fail(range.isAdjustable
            ? "\(source.lastPathComponent) can be \(shortest) to \(longest) long; "
                + "add --closest to get \(clock(plan.duration))"
            : "\(source.lastPathComponent) has no pauses that can change, so it stays \(clock(range.natural))")
    }
    try PauseFitExporter.export(plan, pauseMap: map, from: source, to: destination, overwrite: overwrite)
    print("\(clock(range.natural)) → \(clock(plan.duration))  \(destination.path)")
} catch {
    fail(explain(error, input: source, output: destination))
}
