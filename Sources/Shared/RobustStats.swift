import Accelerate
import Foundation

/// Robust statistics on top of vDSP. Empty input yields NaN.
enum RobustStats {
    static func sorted(_ values: [Double]) -> [Double] {
        var copy = values
        vDSP.sort(&copy, sortOrder: .ascending)
        return copy
    }

    /// Linear-interpolated quantile of an already sorted array.
    static func quantile(sorted s: [Double], _ q: Double) -> Double {
        guard !s.isEmpty else { return .nan }
        let position = q * Double(s.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = min(lower + 1, s.count - 1)
        let fraction = position - Double(lower)
        return s[lower] + (s[upper] - s[lower]) * fraction
    }

    static func quantile(_ values: [Double], _ q: Double) -> Double {
        quantile(sorted: sorted(values), q)
    }

    static func median(_ values: [Double]) -> Double {
        quantile(values, 0.5)
    }

    /// Median absolute deviation, scaled to match the SD for normal data.
    static func mad(_ values: [Double], median m: Double? = nil) -> Double {
        guard !values.isEmpty else { return .nan }
        let center = m ?? median(values)
        let deviations = vDSP.absolute(vDSP.add(-center, values))
        return 1.4826 * median(deviations)
    }

    /// MAD, or, when more than half of the values are the same (rare events such as
    /// misclicks or undo), the mean absolute deviation on the same scale.
    static func spread(_ values: [Double], median m: Double) -> Double {
        let robust = mad(values, median: m)
        guard robust == 0 else { return robust }
        return 1.2533 * mean(values.map { abs($0 - m) })
    }

    static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? .nan : vDSP.mean(values)
    }

    static func standardDeviation(_ values: [Double]) -> Double {
        guard values.count > 1 else { return .nan }
        let m = vDSP.mean(values)
        let centered = vDSP.add(-m, values)
        return (vDSP.sumOfSquares(centered) / Double(values.count - 1)).squareRoot()
    }

    static func robustZ(_ value: Double, median: Double, mad: Double) -> Double {
        (value - median) / max(mad, 1e-9)
    }

    /// Centered moving average that ignores NaN.
    static func movingAverage(_ values: [Double], radius: Int) -> [Double] {
        guard radius > 0 else { return values }
        return values.indices.map { i in
            let window = values[max(0, i - radius)...min(values.count - 1, i + radius)].filter(\.isFinite)
            return window.isEmpty ? .nan : window.reduce(0, +) / Double(window.count)
        }
    }

    static func pearson(_ x: [Double], _ y: [Double]) -> Double {
        guard x.count == y.count, x.count > 2 else { return .nan }
        let mx = vDSP.mean(x), my = vDSP.mean(y)
        let dx = vDSP.add(-mx, x), dy = vDSP.add(-my, y)
        let denominator = (vDSP.sumOfSquares(dx) * vDSP.sumOfSquares(dy)).squareRoot()
        guard denominator > 0 else { return .nan }
        return vDSP.dot(dx, dy) / denominator
    }
}
