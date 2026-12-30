import Testing
@testable import PauseFit

@Suite("Room tone")
struct RoomToneTests {
    /// The source frames a set of runs plays, in order.
    private func frames(_ runs: [RoomTone.Run]) -> [Int64] {
        runs.flatMap { run in
            let forward = Array(run.start ..< run.start + run.count)
            return run.isReversed ? forward.reversed() : forward
        }
    }

    @Test("It adds exactly the frames asked for, without a jump, from the tone only",
          arguments: [1, 2, 3, 7, 39, 40, 41, 80, 81, 1_000, 12_345], [100, 101, 110, 119, 120])
    func exactAndContinuous(count: Int, point: Int) {
        let tone: Range<Int64> = 100 ..< 120
        let added = frames(RoomTone.runs(adding: Int64(count), at: Int64(point), tone: tone))

        #expect(added.count == count)
        #expect(added.allSatisfy(tone.contains))
        // Before the added frames plays point − 1, after them plays point.
        let played = [Int64(point) - 1] + added + [Int64(point)]
        for (a, b) in zip(played, played.dropFirst()) { #expect(abs(a - b) <= 1) }
    }

    @Test("Nothing to add, or no tone to add it from, gives nothing")
    func empty() {
        #expect(RoomTone.runs(adding: 0, at: 5, tone: 0 ..< 10).isEmpty)
        #expect(RoomTone.runs(adding: 9, at: 5, tone: 5 ..< 5).isEmpty)
    }
}
