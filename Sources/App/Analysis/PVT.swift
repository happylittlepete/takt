import Foundation

/// Psychomotor Vigilance Task scoring (Basner & Dinges): lapses > 500 ms, slowest 10 %,
/// mean reciprocal response time. Responses < 100 ms count as false starts.
enum PVTScoring {
    static let lapseMs = 500.0
    static let falseStartMs = 100.0

    static func score(reactionTimesMs: [Double], falseStarts: Int, durationSec: Double, at time: Date = Date()) -> ReactionTestResult? {
        let valid = reactionTimesMs.filter { $0 >= falseStartMs }
        let anticipations = reactionTimesMs.count - valid.count
        guard !valid.isEmpty else { return nil }
        let sorted = RobustStats.sorted(valid)
        let median = RobustStats.quantile(sorted: sorted, 0.5)
        let mad = RobustStats.mad(sorted, median: median)
        let slowCount = max(1, Int((Double(sorted.count) * 0.1).rounded(.up)))
        let slowest = Array(sorted.suffix(slowCount))
        let lapses = valid.filter { $0 > lapseMs }.count
        let starts = falseStarts + anticipations
        let outliers = valid.filter { $0 > median + 3 * mad }.count
        return ReactionTestResult(
            id: UUID(), time: time, trials: valid.count,
            medianMs: median, spreadMs: mad,
            outlierShare: Double(outliers + starts) / Double(valid.count + starts),
            lapses: lapses,
            slowest10Ms: RobustStats.mean(slowest),
            falseStarts: starts,
            durationSec: durationSec,
            meanReciprocal: RobustStats.mean(valid.map { 1000 / $0 }))
    }
}
