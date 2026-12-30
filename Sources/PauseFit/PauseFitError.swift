import Foundation

public enum PauseFitError: Error, Equatable, Sendable {
    /// Only files on this device can be read or written.
    case notLocalFile
    /// The file is missing, or AVFAudio can't open or read it.
    case fileUnreadable
    /// The file is empty, or its sample rate or channel count isn't supported.
    /// Export supports mono and stereo.
    case unsupportedFormat
    /// The pause map or the plan was made from a different file.
    case pauseMapMismatch
    /// The output's file extension isn't wav, aiff, caf or m4a.
    case unsupportedOutputType
    /// There is already a file at the output, and overwriting wasn't allowed.
    case outputExists
    /// The output is the recording itself.
    case outputIsInput
    /// The output couldn't be written.
    case writeFailed
}
