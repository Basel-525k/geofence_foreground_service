import CoreLocation
import Foundation
import UIKit

extension UIBackgroundFetchResult: CustomDebugStringConvertible {
    public var debugDescription: String {
        switch self {
        case .newData:
            return "newData"
        case .noData:
            return "noData"
        case .failed:
            return "failed"
        @unknown default:
            fatalError("Unknown background fetch result: \(self)")
        }
    }
}

internal extension Date {
    func formatted() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.dateStyle = .short
        formatter.timeStyle = .medium

        return formatter.string(from: self)
    }
}

internal extension TimeInterval {
    func formatToSeconds() -> String {
        return "\(String(format: "%.2f", self)) seconds"
    }
}

extension CLCircularRegion {
    /// Same center and radius. `CLRegion` equality only compares identifiers.
    func isSameArea(as other: CLCircularRegion) -> Bool {
        return abs(center.latitude - other.center.latitude) < 1e-9
            && abs(center.longitude - other.center.longitude) < 1e-9
            && abs(radius - other.radius) < 1e-6
    }
}
