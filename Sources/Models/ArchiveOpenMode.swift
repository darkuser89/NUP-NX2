import Foundation

/// Applies to opening an original. Explicit library actions have their own confirmations.
enum ArchiveOpenMode: String, CaseIterable, Sendable {
    static let key = "archiveOpenMode"
    case readOnly, ask, dlcOverlay, automatic

    static func selected(in defaults: UserDefaults) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .ask
    }

    func explanation(_ language: AppLanguage) -> String {
        switch self {
        case .automatic:
            language.text("Beim Öffnen können Aufbau, UUID, Sortierung und Titel-IDs im Original korrigiert werden. Metadaten brauchen eine Bestätigung.")
        case .dlcOverlay:
            language.text("Beim Öffnen wird das Inhaltsverzeichnis im Original korrigiert, wenn alle Änderungen im Basisspiel eindeutig zu einem vorhandenen DLC gehören. Andere Reparaturen brauchen deine Bestätigung.")
        case .readOnly, .ask:
            language.text("Gilt ab dem nächsten Öffnen. Separate Aktionen in der Bibliothek bleiben verfügbar.")
        }
    }

    func title(_ language: AppLanguage) -> String {
        switch self {
        case .readOnly: language.text("Nur lesen")
        case .ask: language.text("Vor Reparaturen nachfragen")
        case .dlcOverlay: language.text("Nur DLC-Verweise automatisch reparieren")
        case .automatic: language.text("Automatisch reparieren")
        }
    }
}
