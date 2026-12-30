import AVFAudio
import Foundation
import Observation
import PauseFit

/// One recording, the length chosen for it, and playback of both versions.
@MainActor
@Observable
final class DemoModel {
    struct Recording {
        let url: URL
        let name: String
        let map: PauseMap
        let range: LengthRange

        /// Whole seconds the slider can reach.
        var seconds: ClosedRange<Double> {
            let shortest = range.shortest.seconds.rounded(.up), longest = range.longest.seconds.rounded(.down)
            return shortest < longest ? shortest...longest : natural...natural
        }
        var natural: Double { range.natural.seconds.rounded() }
        var isAdjustable: Bool { range.isAdjustable && seconds.lowerBound < seconds.upperBound }
    }

    enum Version: Hashable { case original, new }

    private(set) var recording: Recording?
    private(set) var plan: TimelinePlan?
    /// What is being prepared, when something is.
    private(set) var activity: String?
    var problem: String?
    private(set) var isPlaying = false
    /// The recording as it is, or at the new length.
    private(set) var version = Version.new

    /// The chosen length, in whole seconds.
    var length = 0.0 {
        didSet { if length != oldValue { lengthChanged() } }
    }

    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PauseFitDemo-\(UUID().uuidString)")
    private var player: AVAudioPlayer?
    /// The file made for `plan`; nil when the length changed since.
    private var rendered: URL?
    private var loading: Task<Void, Never>?
    private var playback: Task<Void, Never>?
    /// Where to start next, as a frame of the original recording. Both versions
    /// understand it, so switching between them keeps your place.
    private var place: Int64 = 0

    // MARK: - Recordings

    func loadSample() {
        load(name: "Sample talk", activity: "Making a sample talk…") { url in
            try await SampleTalk.write(to: url)
        }
    }

    func open(_ picked: URL) {
        load(name: picked.deletingPathExtension().lastPathComponent, type: picked.pathExtension, activity: "Finding the pauses…") { url in
            // A copy, so the demo doesn't depend on the picked file staying put.
            let isScoped = picked.startAccessingSecurityScopedResource()
            defer { if isScoped { picked.stopAccessingSecurityScopedResource() } }
            try FileManager.default.copyItem(at: picked, to: url)
        }
    }

    private func load(
        name: String, type: String = "wav", activity: String, fetch: @escaping @Sendable (URL) async throws -> Void
    ) {
        stop()
        loading?.cancel()
        self.activity = activity
        let url = folder.appendingPathComponent("\(UUID().uuidString).\(type)")
        loading = Task {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let map = try await Self.prepare(url, fetch: fetch)
                try Task.checkCancellation()
                discardFiles()
                let new = Recording(url: url, name: name, map: map, range: LengthRange(map))
                recording = new
                place = 0
                version = .new
                length = new.natural
                updatePlan()
                self.activity = nil
            } catch {
                try? FileManager.default.removeItem(at: url)
                guard !Task.isCancelled else { return }
                self.activity = nil
                problem = error is SampleTalk.NoVoice
                    ? "This device has no voice to make a sample with. Choose a recording instead."
                    : "\(name) couldn't be opened. Try a wav, aiff, caf, mp3 or m4a file."
            }
        }
    }

    private nonisolated static func prepare(
        _ url: URL, fetch: @Sendable (URL) async throws -> Void
    ) async throws -> PauseMap {
        try await fetch(url)
        return try SilenceAnalyzer.analyze(fileAt: url)
    }

    private func discardFiles() {
        for url in [recording?.url, rendered].compactMap(\.self) { try? FileManager.default.removeItem(at: url) }
        rendered = nil
    }

    // MARK: - Length

    private func lengthChanged() {
        rememberPlace()
        updatePlan()
        guard isPlaying, version == .new else { return }
        // Keep playing the old length until the slider rests.
        startPlayback(after: .milliseconds(250))
    }

    private func updatePlan() {
        guard let recording else { return }
        plan = Self.plan(for: length, of: recording)
        if let rendered { try? FileManager.default.removeItem(at: rendered) }
        rendered = nil
    }

    private static func plan(for length: Double, of recording: Recording) -> TimelinePlan {
        TimelinePlanner.plan(recording.map, length: length == recording.natural ? .natural : .target(.seconds(length)))
    }

    /// Writes the new length to a file, off the main actor.
    private nonisolated static func render(_ plan: TimelinePlan, of recording: Recording, to url: URL) async throws {
        try PauseFitExporter.export(plan, pauseMap: recording.map, from: recording.url, to: url)
    }

    /// The new length as an m4a, to save.
    func makeFileToSave() async -> URL? {
        guard let recording, let plan else { return nil }
        activity = "Saving…"
        defer { activity = nil }
        let url = folder.appendingPathComponent("\(UUID().uuidString).m4a")
        do {
            try await Self.render(plan, of: recording, to: url)
            return url
        } catch {
            problem = "The new version couldn't be saved."
            return nil
        }
    }

    // MARK: - Playback

    func togglePlayback() {
        if isPlaying {
            rememberPlace()
            stop()
        } else {
            startPlayback()
        }
    }

    func choose(_ newVersion: Version) {
        guard newVersion != version else { return }
        rememberPlace()
        version = newVersion
        if isPlaying { startPlayback() }
    }

    func stop() {
        playback?.cancel()
        player?.stop()
        player = nil
        playingPlan = nil
        isPlaying = false
    }

    /// Where playback is, as a frame of the original recording.
    var currentPlace: Int64 {
        guard let player, let recording else { return place }
        let frame = Int64(player.currentTime * recording.map.sampleRate)
        return playingPlan?.sourceFrame(forOutput: frame) ?? frame
    }

    /// The plan of the file now playing, which can be older than `plan` while
    /// the slider moves. Nil while the original plays.
    private var playingPlan: TimelinePlan?

    private func rememberPlace() { place = currentPlace }

    private func startPlayback(after delay: Duration = .zero) {
        guard let recording, let plan else { return }
        isPlaying = true
        playback?.cancel()
        playback = Task {
            do {
                if delay > .zero { try await Task.sleep(for: delay) }
                var url = recording.url
                if version == .new {
                    if let rendered {
                        url = rendered
                    } else {
                        url = folder.appendingPathComponent("\(UUID().uuidString).wav")
                        try await Self.render(plan, of: recording, to: url)
                        guard !Task.isCancelled else {
                            try? FileManager.default.removeItem(at: url)
                            return
                        }
                        rendered = url
                    }
                }
                try play(url, plan: version == .new ? plan : nil, sampleRate: recording.map.sampleRate)
                // Wait for the end. A new start or a stop cancels this.
                while let player, player.isPlaying { try await Task.sleep(for: .milliseconds(100)) }
                stop()
                place = 0
            } catch is CancellationError {
            } catch {
                stop()
                problem = "\(recording.name) couldn't be played."
            }
        }
    }

    private func play(_ url: URL, plan: TimelinePlan?, sampleRate: Double) throws {
        #if os(iOS)
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
        // The old version may have played on while this one was made.
        rememberPlace()
        player?.stop()
        let next = try AVAudioPlayer(contentsOf: url)
        next.currentTime = Double(plan?.outputFrame(forSource: place) ?? place) / sampleRate
        next.play()
        player = next
        playingPlan = plan
    }
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
