import Foundation

/// Open/closed data gaps. Gaps are recorded, never hidden.
struct GapTracker {
    private var open: [GapReason: Date] = [:]
    private var closed: [Gap] = []

    /// Returns true if the gap was newly opened.
    @discardableResult
    mutating func open(_ reason: GapReason, at date: Date) -> Bool {
        guard open[reason] == nil else { return false }
        open[reason] = date
        return true
    }

    /// Returns true if an open gap was closed.
    @discardableResult
    mutating func close(_ reason: GapReason, at date: Date) -> Bool {
        guard let start = open.removeValue(forKey: reason) else { return false }
        if date.timeIntervalSince(start) >= 1 {
            closed.append(Gap(id: UUID(), start: start, end: date, reason: reason))
        }
        return true
    }

    mutating func append(_ gap: Gap) {
        closed.append(gap)
    }

    mutating func takeClosed() -> [Gap] {
        defer { closed.removeAll() }
        return closed
    }
}
