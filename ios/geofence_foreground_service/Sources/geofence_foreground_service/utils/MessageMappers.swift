import CoreLocation
import Foundation

extension Zone {
    /// The same zone the JSON the method channel carried decoded to.
    ///
    /// `nil` when a number is not finite: `JSONSerialization` refused those before, and the call
    /// failed with `GFSError.invalidParameters`.
    convenience init?(message: ZoneMessage) {
        let numbers = [message.radius, message.polygonMarginMeters]
            + message.coordinates.flatMap { [$0.latitude, $0.longitude] }
        guard numbers.allSatisfy({ $0.isFinite }) else {
            return nil
        }

        self.init(
            id: message.id,
            radius: message.radius,
            coordinates: message.coordinates.map {
                CodableCoordinate(latitude: $0.latitude, longitude: $0.longitude)
            },
            notificationResponsivenessMs: message.notificationResponsivenessMs.map { Int($0) },
            triggers: message.triggers.map { Int($0) },
            initialTrigger: Int(message.initialTrigger),
            polygonMarginMeters: message.polygonMarginMeters
        )
    }
}

extension LocationMessage {
    /// `nil` when Core Location marks the coordinate as invalid.
    init?(location: CLLocation) {
        guard location.horizontalAccuracy >= 0 else {
            return nil
        }
        self.init(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            timestampMs: Int64(location.timestamp.timeIntervalSince1970 * 1000),
            accuracyMeters: location.horizontalAccuracy
        )
    }
}
