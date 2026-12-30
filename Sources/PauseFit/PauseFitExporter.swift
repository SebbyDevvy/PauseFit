import AVFAudio
import Foundation

/// Writes a recording at a new length.
public enum PauseFitExporter {
    /// The crossfade where part of a pause was removed.
    static let crossfade: Duration = .milliseconds(20)
    private static let chunk: Int64 = 1 << 16

    /// The file extensions `export` can write.
    public static let supportedExtensions = ["wav", "aiff", "aif", "caf", "m4a"]

    /// Writes the recording at `source` to `destination`, following `plan`.
    ///
    /// Speech is copied as it is. Longer pauses are filled with room tone from
    /// the same pause. The format follows the destination's extension: 24-bit
    /// PCM for wav, aiff and caf, or AAC for m4a.
    ///
    /// The file is written next to the destination first and moved into place at
    /// the end, so a failed or canceled export never leaves half a file. It
    /// decodes the whole recording, so call it off the main actor.
    ///
    /// - Parameter pauseMap: the map the plan was made from.
    /// - Throws: `PauseFitError`, or `CancellationError` when the task is canceled.
    public static func export(
        _ plan: TimelinePlan,
        pauseMap: PauseMap,
        from source: URL,
        to destination: URL,
        overwrite: Bool = false
    ) throws {
        guard source.isFileURL, destination.isFileURL else { throw PauseFitError.notLocalFile }
        let type = destination.pathExtension.lowercased()
        guard supportedExtensions.contains(type) else { throw PauseFitError.unsupportedOutputType }
        guard !isSameFile(source, destination) else { throw PauseFitError.outputIsInput }
        let files = FileManager.default
        guard overwrite || !files.fileExists(atPath: destination.path) else { throw PauseFitError.outputExists }

        let reader = try Reader(source)
        guard reader.length == pauseMap.totalFrames,
              reader.format.sampleRate == pauseMap.sampleRate,
              plan.sampleRate == pauseMap.sampleRate
        else { throw PauseFitError.pauseMapMismatch }

        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".pausefit-\(UUID().uuidString).\(type)")
        defer { try? files.removeItem(at: temporary) }
        // The file is finished when its AVAudioFile goes away, so it has to be
        // gone before the move.
        try write(plan, pauseMap: pauseMap, reader: reader, to: temporary, type: type)

        do {
            if files.fileExists(atPath: destination.path) {
                guard overwrite else { throw PauseFitError.outputExists }
                _ = try files.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try files.moveItem(at: temporary, to: destination)
            }
        } catch let error as PauseFitError {
            throw error
        } catch {
            throw PauseFitError.writeFailed
        }
    }

    private static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        if a.standardizedFileURL.resolvingSymlinksInPath() == b.standardizedFileURL.resolvingSymlinksInPath() { return true }
        // Also true on a disk that ignores case, or for a hard link.
        let id = { (url: URL) in try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier }
        guard let first = id(a), let second = id(b) else { return false }
        return first.isEqual(second)
    }

    // MARK: - Writing

    private static func write(
        _ plan: TimelinePlan, pauseMap: PauseMap, reader: Reader, to url: URL, type: String
    ) throws {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(
                forWriting: url,
                settings: settings(type: type, format: reader.format),
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        } catch {
            throw PauseFitError.writeFailed
        }
        func append(_ buffer: AVAudioPCMBuffer) throws {
            do { try file.write(from: buffer) } catch { throw PauseFitError.writeFailed }
        }

        var previous: TimelinePlan.Segment?
        for segment in plan.segments {
            var start = segment.sourceStart
            var remaining = segment.length
            if let previous {
                let added = segment.outputStart - previous.outputEnd
                if added > 0 {
                    try addTone(added, at: segment.sourceStart, pauseMap: pauseMap, reader: reader, append: append)
                }
                if segment.sourceStart > previous.sourceEnd {
                    // Part of the pause is gone: fade from what would have
                    // played next to what plays now.
                    let frames = min(
                        PauseMap.frames(crossfade, at: plan.sampleRate), remaining, reader.length - previous.sourceEnd
                    )
                    if frames > 0 {
                        let incoming = try reader.read(from: start, count: frames)
                        let outgoing = try reader.read(from: previous.sourceEnd, count: frames)
                        mix(outgoing, into: incoming)
                        try append(incoming)
                        start += frames
                        remaining -= frames
                    }
                }
            }
            while remaining > 0 {
                try Task.checkCancellation()
                let count = min(chunk, remaining)
                try append(reader.read(from: start, count: count))
                start += count
                remaining -= count
            }
            previous = segment
        }
    }

    private static func addTone(
        _ added: Int64, at point: Int64, pauseMap: PauseMap, reader: Reader, append: (AVAudioPCMBuffer) throws -> Void
    ) throws {
        guard let gap = pauseMap.gaps.first(where: { $0.start <= point && point < $0.end }) else {
            throw PauseFitError.pauseMapMismatch
        }
        let reach = PauseMap.frames(RoomTone.reach, at: pauseMap.sampleRate)
        let quiet = pauseMap.safeInterior(of: gap)
        let tone = max(quiet.lowerBound, point - reach) ..< min(quiet.upperBound, point + reach)
        guard !tone.isEmpty else { throw PauseFitError.pauseMapMismatch }
        let sound = try reader.read(from: tone.lowerBound, count: Int64(tone.count))
        for run in RoomTone.runs(adding: added, at: point, tone: tone) {
            try Task.checkCancellation()
            try append(copy(run, of: sound, startingAt: tone.lowerBound))
        }
    }

    private static func copy(_ run: RoomTone.Run, of sound: AVAudioPCMBuffer, startingAt origin: Int64) throws -> AVAudioPCMBuffer {
        let result = try makeBuffer(sound.format, frames: run.count)
        guard let from = sound.floatChannelData, let to = result.floatChannelData else { throw PauseFitError.unsupportedFormat }
        let start = Int(run.start - origin)
        let count = Int(run.count)
        for channel in 0..<Int(sound.format.channelCount) {
            for i in 0..<count {
                to[channel][i] = from[channel][run.isReversed ? start + count - 1 - i : start + i]
            }
        }
        result.frameLength = AVAudioFrameCount(count)
        return result
    }

    /// An equal-power crossfade, which keeps room tone at a steady level.
    private static func mix(_ outgoing: AVAudioPCMBuffer, into incoming: AVAudioPCMBuffer) {
        guard let out = outgoing.floatChannelData, let into = incoming.floatChannelData else { return }
        let count = Int(incoming.frameLength)
        for i in 0..<count {
            let angle = (Float(i) + 0.5) / Float(count) * .pi / 2
            for channel in 0..<Int(incoming.format.channelCount) {
                into[channel][i] = into[channel][i] * sin(angle) + out[channel][i] * cos(angle)
            }
        }
    }

    private static func settings(type: String, format: AVAudioFormat) -> [String: Any] {
        var settings: [String: Any] = [
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount)
        ]
        if type == "m4a" {
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderAudioQualityKey] = AVAudioQuality.high.rawValue
        } else {
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 24
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = type == "aiff" || type == "aif"
        }
        return settings
    }

    fileprivate static func makeBuffer(_ format: AVAudioFormat, frames: Int64) throws -> AVAudioPCMBuffer {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            throw PauseFitError.unsupportedFormat
        }
        return buffer
    }

    // MARK: - Reading

    /// Reads any stretch of a file, always in full.
    private final class Reader {
        private let file: AVAudioFile
        var format: AVAudioFormat { file.processingFormat }
        let length: Int64

        init(_ url: URL) throws {
            do { file = try AVAudioFile(forReading: url) } catch { throw PauseFitError.fileUnreadable }
            length = file.length
            let format = file.processingFormat
            guard length > 0, format.sampleRate > 0, (1...2).contains(format.channelCount),
                  format.commonFormat == .pcmFormatFloat32, !format.isInterleaved
            else { throw PauseFitError.unsupportedFormat }
        }

        func read(from start: Int64, count: Int64) throws -> AVAudioPCMBuffer {
            let result = try PauseFitExporter.makeBuffer(format, frames: count)
            guard start >= 0, start + count <= length, let to = result.floatChannelData else {
                throw PauseFitError.pauseMapMismatch
            }
            if file.framePosition != start { file.framePosition = start }
            // One read can return fewer frames than asked for.
            while Int64(result.frameLength) < count {
                let part = try PauseFitExporter.makeBuffer(format, frames: count - Int64(result.frameLength))
                do { try file.read(into: part) } catch { throw PauseFitError.fileUnreadable }
                guard part.frameLength > 0, let from = part.floatChannelData else { throw PauseFitError.fileUnreadable }
                for channel in 0..<Int(format.channelCount) {
                    (to[channel] + Int(result.frameLength)).update(from: from[channel], count: Int(part.frameLength))
                }
                result.frameLength += part.frameLength
            }
            return result
        }
    }
}
