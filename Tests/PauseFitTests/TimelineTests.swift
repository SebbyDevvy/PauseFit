import Foundation
import Testing
@testable import PauseFit

/// A synthetic voice track: tone for speech, digital silence for pauses.
struct SyntheticVoice {
    let sampleRate: Double
    var samples: [Float] = []

    init(sampleRate: Double = 1000) {
        self.sampleRate = sampleRate
    }

    mutating func speech(_ seconds: Double, amplitude: Float = 0.3) {
        let count = Int(seconds * sampleRate)
        let start = samples.count
        let step: Float = 2 * .pi * 110 / Float(sampleRate)
        for i in 0..<count {
            samples.append(amplitude * sin(Float(start + i) * step))
        }
    }

    mutating func silence(_ seconds: Double, floor: Float = 0) {
        let count = Int(seconds * sampleRate)
        // A deterministic noise floor for room-tone recordings.
        for i in 0..<count {
            let isEven = (i * 7919 % 2003) % 2 == 0
            samples.append(isEven ? floor : -floor)
        }
    }

    func frames(_ seconds: Double) -> Int64 { Int64((seconds * sampleRate).rounded()) }
}

@Suite("Silence analysis")
struct SilenceAnalysisTests {

    @Test("Digital-silence pauses are gated at −60 dBFS and classified by length")
    func gatedClassification() throws {
        var voice = SyntheticVoice()
        voice.silence(1.0)      // leading
        voice.speech(3)
        voice.silence(0.2)      // a breath: not a gap
        voice.speech(2)
        voice.silence(1.0)      // fixed (< 1.5 s)
        voice.speech(2)
        voice.silence(6.0)      // flexible
        voice.speech(3)
        voice.silence(2.0)      // trailing

        let map = SilenceAnalyzer.analyze(samples: voice.samples, sampleRate: voice.sampleRate)

        #expect(map.mode == .gated)
        #expect(map.thresholdDBFS == -60)
        #expect(map.gaps.map(\.kind) == [.leading, .fixed, .flexible, .trailing])
        // Gap edges land within one 10 ms hop (+ the window) of the truth.
        let flexible = try #require(map.flexibleGaps.first)
        #expect(abs(flexible.start - voice.frames(9.2)) <= voice.frames(0.02))
        #expect(abs(flexible.end - voice.frames(15.2)) <= voice.frames(0.02))
    }

    @Test("Room-tone pauses get a threshold between the quiet and loud levels")
    func roomTone() throws {
        var voice = SyntheticVoice()
        for _ in 0..<4 {
            voice.speech(3)
            voice.silence(3, floor: 0.002)   // ≈ −54 dBFS room tone
        }
        voice.speech(3)

        let map = SilenceAnalyzer.analyze(samples: voice.samples, sampleRate: voice.sampleRate)

        #expect(map.mode == .roomTone)
        let threshold = try #require(map.thresholdDBFS)
        #expect((-70 ... -35).contains(threshold))
        #expect(map.flexibleGaps.count == 4)
    }

    @Test("Too little contrast is unreliable: no gaps, natural length only")
    func unreliable() {
        var voice = SyntheticVoice()
        for _ in 0..<5 {
            voice.speech(2, amplitude: 0.3)
            voice.speech(2, amplitude: 0.15)   // 6 dB quieter "pause" — not a pause
        }

        let map = SilenceAnalyzer.analyze(samples: voice.samples, sampleRate: voice.sampleRate)

        #expect(map.mode == .unreliable)
        #expect(map.gaps.isEmpty)
        #expect(LengthRange(map).isAdjustable == false)
        #expect(LengthOptions.suggest(for: LengthRange(map)) == [LengthOption(minutes: 1, length: .natural)])
    }

    @Test("Hysteresis: a level hovering just above the threshold doesn't split a gap")
    func hysteresis() {
        var voice = SyntheticVoice()
        voice.speech(2)
        voice.silence(2)
        voice.silence(0.1, floor: 0.0012)   // ≈ −58 dBFS: above −60, below −56
        voice.silence(2)
        voice.speech(2)

        let map = SilenceAnalyzer.analyze(samples: voice.samples, sampleRate: voice.sampleRate)
        #expect(map.flexibleGaps.count == 1)
    }

    @Test("A PauseMap round-trips through JSON with its schema version")
    func codable() throws {
        var voice = SyntheticVoice()
        voice.speech(2); voice.silence(4); voice.speech(2)
        let map = SilenceAnalyzer.analyze(samples: voice.samples, sampleRate: voice.sampleRate)

        let decoded = try JSONDecoder().decode(PauseMap.self, from: JSONEncoder().encode(map))
        #expect(decoded == map)
        #expect(decoded.isCurrent)
    }
}

@Suite("Length range and planning")
struct TimelinePlanningTests {

    /// 2 s speech, a 6 s and a 3 s flexible gap, 2 s speech between and after.
    /// Natural 15 s at 1 kHz; removable 4.5 + 1.5 = 6 s; growth caps 12 + 6 s.
    private func map() -> PauseMap {
        PauseMap(
            sampleRate: 1000,
            totalFrames: 15_000,
            mode: .gated,
            thresholdDBFS: -60,
            silentRuns: [2_000 ..< 8_000, 10_000 ..< 13_000]
        )
    }

    @Test("The range is natural minus every removable part … natural plus every growth cap")
    func range() {
        let range = LengthRange(map())
        #expect(range.naturalFrames == 15_000)
        #expect(range.shortestFrames == 9_000)
        #expect(range.longestFrames == 33_000)
        #expect(range.isAdjustable)
    }

    @Test("Growth is capped at min(3×, +120 s)")
    func growthCap() {
        let long = PauseMap(sampleRate: 1000, totalFrames: 200_000, mode: .gated, thresholdDBFS: -60,
                            silentRuns: [10_000 ..< 90_000])
        // 80 s gap: 3× would add 160 s, so +120 s wins.
        #expect(LengthRange(long).longestFrames == 200_000 + 120_000)
    }

    @Test("Every target is planned to the exact frame", arguments: [9_000, 9_001, 12_345, 15_000, 15_001, 22_222, 33_000])
    func exactFrames(target: Int) {
        let plan = TimelinePlanner.plan(map(), length: .target(.milliseconds(target)))
        #expect(plan.totalFrames == Int64(target))
        #expect(plan.wasClamped == false)
        // Segments are contiguous in source (nothing but pause is ever lost)
        // and ascending in output.
        let played = plan.segments.reduce(0) { $0 + $1.length }
        #expect(played <= 15_000)
        for (a, b) in zip(plan.segments, plan.segments.dropFirst()) {
            #expect(a.outputEnd <= b.outputStart)
            #expect(a.sourceEnd <= b.sourceStart)
        }
        #expect(plan.segments.last?.outputEnd == plan.totalFrames)
    }

    @Test("Shrinking removes in proportion to each gap's removable part, at its edit point")
    func proportionalShrink() {
        // Remove 3 s: gap 1 can lose 4.5 s, gap 2 1.5 s → 2.25 s and 0.75 s.
        let plan = TimelinePlanner.plan(map(), length: .target(.seconds(12)))
        #expect(plan.segments.count == 3)
        let cut1 = plan.segments[1].sourceStart - plan.segments[0].sourceEnd
        let cut2 = plan.segments[2].sourceStart - plan.segments[1].sourceEnd
        #expect(cut1 == 2_250)
        #expect(cut2 == 750)
        // Neither cut reaches into the protected margins.
        #expect(plan.segments[0].sourceEnd >= 2_000 + 250)
        #expect(plan.segments[1].sourceStart <= 8_000 - 150)
    }

    @Test("Growing uses one factor, and a capped gap drops out")
    func waterFillGrowth() {
        // Uniform factor over lengths 6 s and 3 s: +9 s is a factor of 1.
        let even = TimelinePlanner.plan(map(), length: .target(.seconds(24)))
        let inserted = zip(even.segments, even.segments.dropFirst()).map { $1.outputStart - $0.outputEnd }
        #expect(inserted == [6_000, 3_000])

        // An 80 s gap caps at +120 s (factor 1.5) before a 4 s gap caps at
        // +8 s (factor 2). +127 s caps the long gap; the short one takes the
        // remaining 7 s on its own.
        let mixed = PauseMap(sampleRate: 100, totalFrames: 20_000, mode: .gated, thresholdDBFS: -60,
                             silentRuns: [1_000 ..< 9_000, 12_000 ..< 12_400])
        let capped = TimelinePlanner.plan(mixed, length: .target(.seconds(327)))
        let insertedCapped = zip(capped.segments, capped.segments.dropFirst()).map { $1.outputStart - $0.outputEnd }
        #expect(insertedCapped == [12_000, 700])
        #expect(capped.totalFrames == 32_700)
    }

    @Test("Targets outside the range clamp and say so")
    func clamping() {
        let short = TimelinePlanner.plan(map(), length: .target(.seconds(5)))
        #expect(short.totalFrames == 9_000)
        #expect(short.wasClamped)

        let long = TimelinePlanner.plan(map(), length: .target(.seconds(600)))
        #expect(long.totalFrames == 33_000)
        #expect(long.wasClamped)

        let natural = TimelinePlanner.plan(map(), length: .natural)
        #expect(natural.totalFrames == 15_000)
        #expect(natural.segments.count == 1)
        #expect(natural.wasClamped == false)
    }

    @Test("Phrase starts follow the edits, and seeks within 2 s snap to them")
    func seekSnapping() {
        let plan = TimelinePlanner.plan(map(), length: .target(.seconds(24)))
        // Speech opens the file, then phrases after each grown gap.
        #expect(plan.phraseStarts == [0, 14_000, 22_000])

        #expect(plan.snappedSeekTarget(12_500) == 14_000)   // 1.5 s before
        #expect(plan.snappedSeekTarget(15_900) == 14_000)   // 1.9 s after
        #expect(plan.snappedSeekTarget(16_500) == 16_500)   // 2.5 s: no snap
        #expect(plan.snappedSeekTarget(-50) == 0)
    }

    @Test("Output and source positions map through cuts and insertions")
    func positionMapping() {
        let plan = TimelinePlanner.plan(map(), length: .target(.seconds(24)))
        // Inside inserted silence, the source position is the edit point.
        let editPoint = plan.segments[0].sourceEnd
        #expect(plan.sourceFrame(forOutput: plan.segments[0].outputEnd + 1_000) == editPoint)
        #expect(plan.outputFrame(forSource: 13_000) == plan.segments[2].outputStart + (13_000 - plan.segments[2].sourceStart))

        let sliced = plan.segments(from: 1_000)
        #expect(sliced.first?.outputStart == 1_000)
        #expect(sliced.first?.sourceStart == 1_000)
        #expect(sliced.count == 3)
    }
}

@Suite("Length options")
struct LengthOptionsTests {

    @Test("9.7 min natural, 7.9–14.5 min range gives [8, 10*, 14]")
    func shortRecording() {
        // 9.7 min natural; 24 flexible 6 s pauses → shortest 7.9, longest 14.5 min.
        let map = PauseMap(sampleRate: 100, totalFrames: 58_200, mode: .gated, thresholdDBFS: -60,
                           silentRuns: Self.runs(totalPause: 144, count: 24, from: 1_000))
        let range = LengthRange(map)
        let options = LengthOptions.suggest(for: range)
        #expect(range.shortest.seconds / 60 > 7 && range.shortest.seconds / 60 <= 8)
        #expect(options.map(\.minutes) == [8, 10, 14])
        #expect(options.filter(\.isNatural).map(\.minutes) == [10])
    }

    @Test("12.3 min natural, 9.2–21.7 min range gives [10, 12*, 15, 20]")
    func longRecording() {
        // 12.3 min natural; 63 flexible 4.46 s pauses → shortest 9.2, longest 21.7 min.
        let map = PauseMap(sampleRate: 100, totalFrames: 73_800, mode: .gated, thresholdDBFS: -60,
                           silentRuns: Self.runs(totalPause: 281, count: 63, from: 1_000))
        let options = LengthOptions.suggest(for: LengthRange(map))
        #expect(options.map(\.minutes) == [10, 12, 15, 20])
        #expect(options.first(where: \.isNatural)?.minutes == 12)
        #expect(options.first?.length == .target(.seconds(600)))
    }

    @Test("Multiples of 5 on one side never crowd out the only shorter option")
    func shorterOptionReserved() {
        // 9 min natural, 6.6–25.8 min range: nearest-first would take 15, 20
        // and 25 and leave no shorter choice ([9, 15, 20, 25]). 240 pauses of
        // 2.1 s, 0.15 s of speech between (100 Hz frames).
        let runs = (0..<Int64(240)).map { index in
            let start = 25 + index * 225
            return start ..< start + 210
        }
        let map = PauseMap(sampleRate: 100, totalFrames: 54_025, mode: .gated, thresholdDBFS: -60, silentRuns: runs)
        let options = LengthOptions.suggest(for: LengthRange(map))
        #expect(options.map(\.minutes) == [7, 9, 15, 20])
        #expect(options.first(where: \.isNatural)?.minutes == 9)
    }

    @Test("Options are whole minutes, ≥ 2 apart, at most 4, always including the natural length")
    func invariants() {
        for natural in stride(from: 3.0, through: 40.0, by: 0.7) {
            let map = PauseMap(sampleRate: 100, totalFrames: Int64(natural * 6_000), mode: .gated, thresholdDBFS: -60,
                               silentRuns: Self.runs(totalPause: natural * 25, count: Int(natural * 3), from: 500))
            let options = LengthOptions.suggest(for: LengthRange(map))
            #expect(options.count <= 4)
            #expect(options.filter(\.isNatural).count == 1)
            for (a, b) in zip(options, options.dropFirst()) {
                #expect(b.minutes - a.minutes >= 2)
            }
        }
    }

    /// `count` equal flexible gaps totalling `totalPause` seconds, separated
    /// by 5 s of speech, starting at frame `from` (100 Hz).
    static func runs(totalPause: Double, count: Int, from start: Int64) -> [Range<Int64>] {
        let gap = Int64(totalPause / Double(count) * 100)
        return (0..<Int64(count)).map { index in
            let gapStart = start + index * (gap + 500)
            return gapStart ..< gapStart + gap
        }
    }
}
