import Foundation

/// Answers one narrow question: has this iPhone ever paired with a CarPlay
/// device? It reads a single whitelisted preference file through the scoped
/// extension. It does NOT look for wallpaper caches.
///
/// That distinction matters: connecting CarPlay is not the same as opening
/// CarPlay Settings > Wallpaper and picking the six patterned wallpapers. The
/// cache files only appear after the latter, so the UI must never say
/// "no CarPlay device" just because the cache is missing.
enum CarPlayDeviceProbe {
    enum State {
        case paired(count: Int)
        case notPaired
        case unknown(String)
    }

    private enum PairingFormatError: LocalizedError {
        case invalidRoot
        case missingPairings
        case invalidPairings

        var errorDescription: String? {
            switch self {
            case .invalidRoot:
                return "CarPlay pairing preferences have an unsupported root type; pairing status is unknown."
            case .missingPairings:
                return "CarPlay pairing preferences have no pairings field; pairing status is unknown."
            case .invalidPairings:
                return "CarPlay pairing preferences have an unsupported pairings type; pairing status is unknown."
            }
        }
    }

    static func probe() -> State {
        do {
            let count = try WQAccess.shared.withCarPlayPreferences { data -> Int in
                // A malformed/unknown plist is not evidence of zero devices.
                let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
                guard let root = plist as? [String: Any] else {
                    throw PairingFormatError.invalidRoot
                }
                guard let value = root["pairings"] else {
                    throw PairingFormatError.missingPairings
                }
                guard let pairings = value as? [String: Any] else {
                    throw PairingFormatError.invalidPairings
                }
                // Only the recognized dictionary schema can establish emptiness.
                return pairings.count
            }
            return count > 0 ? .paired(count: count) : .notPaired
        } catch {
            CCLog.info("CarPlay pairing probe: \(error.localizedDescription)")
            return .unknown(error.localizedDescription)
        }
    }
}
