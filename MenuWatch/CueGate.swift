import Foundation

/// Whether the tap is dropping audio while the chirp sounds. Written on the main actor and in the
/// player's callback, read on the audio thread, so it is only touched under its lock. It never stays
/// closed past the limit it was closed for, whether or not anything opens it. Tested by
/// `scripts/test_cue_gate.sh`.
final class CueGate: @unchecked Sendable {
    private let lock = NSLock()
    private let now: () -> TimeInterval
    private var until: TimeInterval?

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.now = now }

    var closed: Bool { lock.withLock { until.map { now() < $0 } ?? false } }
    func close(for limit: TimeInterval) { lock.withLock { until = now() + limit } }
    func open() { lock.withLock { until = nil } }
}
