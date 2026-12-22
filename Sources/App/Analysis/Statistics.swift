import Foundation

/// Deterministic PRNG (SplitMix64) so bootstrap results are reproducible and testable.
struct SeededGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

struct Interval: Sendable, Hashable {
    var estimate: Double
    var lower: Double
    var upper: Double

    var isFinite: Bool { estimate.isFinite && lower.isFinite && upper.isFinite }
    /// True if the interval does not contain 0.
    var excludesZero: Bool { lower > 0 || upper < 0 }
}

enum Bootstrap {
    static let defaultResamples = 1000

    /// Percentile interval of `statistic` over resampled *units* (usually days).
    static func interval<Unit>(units: [Unit], resamples: Int = defaultResamples, level: Double = 0.9,
                               seed: UInt64 = 42, statistic: ([Unit]) -> Double) -> Interval {
        let estimate = statistic(units)
        guard units.count >= 2 else { return Interval(estimate: estimate, lower: .nan, upper: .nan) }
        var rng = SeededGenerator(seed: seed)
        var values: [Double] = []
        values.reserveCapacity(resamples)
        for _ in 0..<resamples {
            let sample = (0..<units.count).map { _ in units[Int.random(in: 0..<units.count, using: &rng)] }
            let v = statistic(sample)
            if v.isFinite { values.append(v) }
        }
        guard values.count >= resamples / 2 else { return Interval(estimate: estimate, lower: .nan, upper: .nan) }
        let sorted = RobustStats.sorted(values)
        let alpha = (1 - level) / 2
        return Interval(estimate: estimate,
                        lower: RobustStats.quantile(sorted: sorted, alpha),
                        upper: RobustStats.quantile(sorted: sorted, 1 - alpha))
    }

    /// Difference of means between two groups of units, each resampled on its own.
    static func difference(_ a: [Double], _ b: [Double], resamples: Int = defaultResamples,
                           level: Double = 0.9, seed: UInt64 = 7) -> Interval {
        let estimate = RobustStats.mean(a) - RobustStats.mean(b)
        guard a.count >= 2, b.count >= 2 else { return Interval(estimate: estimate, lower: .nan, upper: .nan) }
        var rng = SeededGenerator(seed: seed)
        var values: [Double] = []
        for _ in 0..<resamples {
            let sa = (0..<a.count).map { _ in a[Int.random(in: 0..<a.count, using: &rng)] }
            let sb = (0..<b.count).map { _ in b[Int.random(in: 0..<b.count, using: &rng)] }
            values.append(RobustStats.mean(sa) - RobustStats.mean(sb))
        }
        let sorted = RobustStats.sorted(values)
        let alpha = (1 - level) / 2
        return Interval(estimate: estimate,
                        lower: RobustStats.quantile(sorted: sorted, alpha),
                        upper: RobustStats.quantile(sorted: sorted, 1 - alpha))
    }
}

/// Ordinary least squares via the normal equations (small number of predictors).
enum LinearModel {
    struct Fit: Sendable {
        /// Intercept first, then one coefficient per predictor.
        var coefficients: [Double]
        var standardErrors: [Double]
        var n: Int
        var rSquared: Double
    }

    /// - Parameter x: rows of predictor values (without intercept column).
    static func fit(x: [[Double]], y: [Double]) -> Fit? {
        let n = y.count
        guard n == x.count, let p = x.first?.count else { return nil }
        let k = p + 1
        guard n > k + 2 else { return nil }
        let design = x.map { [1.0] + $0 }

        var xtx = [[Double]](repeating: [Double](repeating: 0, count: k), count: k)
        var xty = [Double](repeating: 0, count: k)
        for (row, target) in zip(design, y) {
            for i in 0..<k {
                xty[i] += row[i] * target
                for j in 0..<k { xtx[i][j] += row[i] * row[j] }
            }
        }
        guard let inverse = invert(xtx) else { return nil }
        let beta = (0..<k).map { i in (0..<k).reduce(0.0) { $0 + inverse[i][$1] * xty[$1] } }

        let predictions = design.map { row in zip(row, beta).reduce(0.0) { $0 + $1.0 * $1.1 } }
        let residuals = zip(y, predictions).map { $0 - $1 }
        let rss = residuals.reduce(0) { $0 + $1 * $1 }
        let meanY = RobustStats.mean(y)
        let tss = y.reduce(0) { $0 + ($1 - meanY) * ($1 - meanY) }
        let sigma2 = rss / Double(n - k)
        let se = (0..<k).map { (sigma2 * max(inverse[$0][$0], 0)).squareRoot() }
        return Fit(coefficients: beta, standardErrors: se, n: n, rSquared: tss > 0 ? 1 - rss / tss : .nan)
    }

    /// Gauss–Jordan with partial pivoting. Nil if singular.
    static func invert(_ matrix: [[Double]]) -> [[Double]]? {
        let n = matrix.count
        var a = matrix
        var inv = (0..<n).map { i in (0..<n).map { $0 == i ? 1.0 : 0.0 } }
        for col in 0..<n {
            guard let pivot = (col..<n).max(by: { abs(a[$0][col]) < abs(a[$1][col]) }),
                  abs(a[pivot][col]) > 1e-12 else { return nil }
            a.swapAt(col, pivot)
            inv.swapAt(col, pivot)
            let factor = a[col][col]
            for j in 0..<n { a[col][j] /= factor; inv[col][j] /= factor }
            for row in 0..<n where row != col {
                let f = a[row][col]
                guard f != 0 else { continue }
                for j in 0..<n {
                    a[row][j] -= f * a[col][j]
                    inv[row][j] -= f * inv[col][j]
                }
            }
        }
        return inv
    }
}
