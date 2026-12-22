import Foundation
import IOKit.ps

enum PowerState {
    /// Battery charge 0...1; 1 when on AC power; nil if there is no battery.
    static func batteryFraction() -> Double? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?
                .takeUnretainedValue() as? [String: Any],
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int,
                  maximum > 0
            else { continue }
            if (description[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue { return 1 }
            return Double(current) / Double(maximum)
        }
        return nil
    }

    static var lowPowerMode: Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
    }
}
