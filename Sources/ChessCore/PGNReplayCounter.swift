import Foundation

/// Counts PGN token replays, so tests can pin how many times one load walks
/// a game's tokens applying moves (Fianchetto-c0bfw). Inert unless a test
/// binds ``current``; a task-local keeps parallel tests from sharing counts.
final class PGNReplayCounter: @unchecked Sendable {
    enum Pass: String, CaseIterable {
        /// One walk of the move tokens, however many readings it carries.
        case load
        /// The 0.17.1 diagnostics reading of parenthesized promotions.
        case legacySnapshot
        /// Imputation's search of the main line from its first unreadable move.
        case imputation
    }

    @TaskLocal static var current: PGNReplayCounter?

    private let lock = NSLock()
    private var counts: [Pass: Int] = [:]

    static func record(_ pass: Pass) {
        guard let counter = current else { return }
        counter.lock.lock()
        counter.counts[pass, default: 0] += 1
        counter.lock.unlock()
    }

    func count(_ pass: Pass) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return counts[pass, default: 0]
    }

    var total: Int {
        lock.lock()
        defer { lock.unlock() }
        return counts.values.reduce(0, +)
    }
}
