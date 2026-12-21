import AVFoundation
import os

/// Hands one buffer to `AVAudioConverter.convert(to:error:withInputFrom:)`, once. Some SDKs mark that input block
/// `@Sendable`, so the block may capture neither the buffer (not Sendable) nor a mutable "consumed" flag; this source
/// keeps the buffer behind a lock and gives it out a single time. The converter calls the block synchronously inside
/// `convert`, while the caller still owns the buffer.
final class OneShotConverterInput: Sendable {
    private let pending: OSAllocatedUnfairLock<AVAudioPCMBuffer?>

    init(_ buffer: AVAudioPCMBuffer) {
        pending = OSAllocatedUnfairLock(uncheckedState: buffer)
    }

    /// The buffer on the first call, then nothing ("no data now", so the converter returns what it has).
    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        let buffer = pending.withLockUnchecked { current -> AVAudioPCMBuffer? in
            defer { current = nil }
            return current
        }
        status.pointee = buffer == nil ? .noDataNow : .haveData
        return buffer
    }
}
