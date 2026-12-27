import Foundation

/// Only invoked from Settings. Quick Look may keep dispatching after an
/// "ignore" election, so lock out reads before unregistering our own plug-in.
actor FinderCoverSettings {
    static let shared = FinderCoverSettings()
    static let identifier = "de.local.nupstudio.thumbnail"

    private let provider: URL?

    init(plugInsURL: URL? = Bundle.main.builtInPlugInsURL) {
        provider = plugInsURL?.appendingPathComponent("NUPThumbnail.appex")
    }

    private func run(_ executable: String, _ operation: [String]) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = operation
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    private func pluginKit(_ operation: [String]) throws -> String {
        try run("/usr/bin/pluginkit", operation)
    }

    // User-confirmed action only. A style change must never clear other previews.
    func clearQuickLookCache() throws {
        _ = try run("/usr/bin/qlmanage", ["-r", "cache"])
    }

    func setStyle(_ style: FinderCoverStyle) throws {
        let domain = FinderCoverPreference.domain
        CFPreferencesSetValue(FinderCoverPreference.styleKey, style.rawValue as CFString, domain,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
              FinderCoverPreference.style == style else { throw CocoaError(.fileWriteUnknown) }
    }

    static func enabled(in output: String) -> Bool? {
        for line in output.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            let entry = text.drop(while: { "+-!=? \t".contains($0) })
            guard entry == identifier || entry.hasPrefix(identifier + "(") || entry.hasPrefix(identifier + " ") else { continue }
            switch text.first {
            case "-": return false
            case "?", "=": continue
            default: return true
            }
        }
        return nil
    }

    private func permitReads(_ allowed: Bool) throws {
        let domain = FinderCoverPreference.domain
        CFPreferencesSetValue(FinderCoverPreference.key, allowed as CFBoolean, domain,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
              FinderCoverPreference.enabled == allowed else { throw CocoaError(.fileWriteUnknown) }
    }

    func update(to desired: Bool? = nil) throws -> Bool {
        guard FinderCoverPreference.isAvailable else { return false }
        guard let provider, Bundle(url: provider)?.bundleIdentifier == Self.identifier else {
            throw CocoaError(.fileNoSuchFile)
        }
        if desired == false {
            try permitReads(false)
            // Unregister even if the election is unavailable. The preference
            // remains authoritative if the system registers this path again.
            _ = try? pluginKit(["-e", "ignore", "-i", Self.identifier])
            try pluginKit(["-r", provider.path])
            return false
        }
        if desired == true {
            try pluginKit(["-a", provider.path])
            try pluginKit(["-e", "use", "-i", Self.identifier])
        } else if !FinderCoverPreference.enabled {
            return false
        }
        // Filtering by protocol additionally hides this provider on some
        // macOS versions, even when Quick Look is already using it.
        let state = try pluginKit(["-m", "-i", Self.identifier])
        let active = Self.enabled(in: state) == true
        if desired == true {
            guard active else { throw CocoaError(.featureUnsupported) }
            try permitReads(true)
        } else if !active {
            // Never report "off" while the file-read permission remains set.
            try permitReads(false)
        }
        return active
    }
}
