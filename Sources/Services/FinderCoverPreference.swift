import Foundation

enum FinderCoverStyle: String, Sendable {
    case card
    case icon

    init(storedValue: String?) {
        self = storedValue.flatMap(Self.init(rawValue:)) ?? .card
    }
}

/// The sandboxed thumbnail provider can only read this dedicated domain.
/// Require an explicit opt-in even if macOS rediscovers a disabled extension.
enum FinderCoverPreference {
    // Shared by Settings and the thumbnail provider. Keep the saved choice
    // intact while automatic Finder covers are under development.
    static let isAvailable = false

    static let domain = "de.local.nupstudio.findercovers" as CFString
    static let key = "enabled" as CFString
    static let styleKey = "style" as CFString

    static var enabled: Bool {
        isAvailable && CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Bool == true
    }

    static var style: FinderCoverStyle {
        let value = CFPreferencesCopyValue(styleKey, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return FinderCoverStyle(storedValue: value as? String)
    }
}
