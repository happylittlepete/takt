import Foundation

struct CurveBin: Identifiable, Sendable, Hashable {
    var hours: Double        // bin center, hours since starter
    var mean: Double         // smoothed
    var lower: Double
    var upper: Double
    var count: Int
    var id: Double { hours }
}

struct DailyCurve: Sendable {
    var bins: [CurveBin]
    var normalUpper: Double
    var turningPointHours: Double?
    var days: Int

    static let empty = DailyCurve(bins: [], normalUpper: .nan, turningPointHours: nil, days: 0)
}

/// Drift over "hours since starter", averaged across days, with an uncertainty band.
enum CurveBuilder {
    static let binHours = 0.5
    static let maxHours = 14.0
    static let minimumPerBin = 2
    static let smoothingRadius = 1

    static func build(points: [IndexPoint], starters: [Starter], baseline: Baseline) -> DailyCurve {
        let sortedStarters = starters.sorted { $0.time < $1.time }
        var bins: [Int: [Double]] = [:]
        var days: Set<DateComponents> = []

        for point in points {
            guard let hours = StarterTiming.hoursSinceStarter(at: point.time, starters: sortedStarters, maxHours: maxHours)
            else { continue }
            bins[Int(hours / binHours), default: []].append(point.value)
            if let starter = sortedStarters.last(where: { $0.time <= point.time }) {
                days.insert(Calendar.current.dateComponents([.year, .month, .day], from: starter.time))
            }
        }

        let indices = bins.keys.sorted().filter { bins[$0]!.count >= minimumPerBin }
        let rawMeans = indices.map { RobustStats.mean(bins[$0]!) }
        let smoothed = RobustStats.movingAverage(rawMeans, radius: smoothingRadius)

        let curveBins: [CurveBin] = indices.enumerated().map { offset, index in
            let values = bins[index]!
            let sd = RobustStats.standardDeviation(values)
            let halfWidth = sd.isFinite ? 1.96 * sd / Double(values.count).squareRoot() : 0
            let mean = smoothed[offset]
            return CurveBin(
                hours: (Double(index) + 0.5) * binHours,
                mean: mean,
                lower: max(0, mean - halfWidth),
                upper: mean + halfWidth,
                count: values.count)
        }

        return DailyCurve(
            bins: curveBins,
            normalUpper: baseline.indexUpper,
            turningPointHours: turningPoint(curveBins, threshold: baseline.indexUpper),
            days: days.count)
    }

    /// First time after `after` hours where the curve stays above the on-beat range
    /// for `consecutive` contiguous bins.
    static func turningPoint(_ bins: [CurveBin], threshold: Double,
                             after: Double = 1.0, consecutive: Int = 3) -> Double? {
        guard threshold.isFinite else { return nil }
        var run = 0
        var runStart: Double?
        var previousHours: Double?
        for bin in bins where bin.hours >= after {
            if let previous = previousHours, bin.hours - previous > binHours * 1.5 {
                run = 0
                runStart = nil
            }
            previousHours = bin.hours
            if bin.mean > threshold {
                if run == 0 { runStart = bin.hours - binHours / 2 }
                run += 1
                if run >= consecutive { return runStart }
            } else {
                run = 0
                runStart = nil
            }
        }
        return nil
    }
}
