import Foundation

/// Settings → Privacy lock → "Lock with Face ID". On by default; off, Juke never locks (on launch or after time away).
enum JukeLockSetting {
    static let key = "juke.settings.lockWithFaceID"

    static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}
