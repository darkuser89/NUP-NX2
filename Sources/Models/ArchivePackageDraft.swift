import Foundation

struct LocalizedEntry: Identifiable, Equatable, Sendable {
    let id = UUID()
    var language = ""
    var title = ""
    var icon: Data?
    var tag: String { language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    static func validationError(in entries: [Self], original: [Self] = []) -> String? {
        var tags = Set<String>()
        for entry in entries {
            let tag = entry.tag
            guard let bytes = tag.data(using: .ascii), (1...255).contains(bytes.count), tags.insert(tag).inserted else {
                return L10n.text("Sprachkürzel dürfen nicht leer, doppelt oder ungültig sein.")
            }
            if entry.title.isEmpty && entry.icon == nil && !original.contains(where: { $0.id == entry.id }) {
                return L10n.text("Bitte für jede neue Sprache einen Titel oder ein Cover angeben.")
            }
        }
        return nil
    }
}

struct ArchivePackageDraft: Sendable {
    // Metadata slots only. These do not describe languages supported by the game.
    static let standardLanguageTags = [
        "en-us", "en-gb", "ja", "fr", "de", "es-419", "es",
        "it", "nl", "fr-ca", "ru", "ko", "zh-hant", "zh-hans"
    ]

    let original: NUPPackage
    var name: String
    var publisher: String
    var displayVersion: String
    var source: String
    var buildID: String
    private let originalBuild: String
    private var importedControl: Data?
    var icon: Data?
    var localized: [LocalizedEntry] = []
    private let originalLocalized: [LocalizedEntry]
    let decodingNotice: String?

    init(_ package: NUPPackage) {
        original = package
        name = package.text(5, profile: .specification); publisher = package.text(6, profile: .specification)
        displayVersion = package.text(4, profile: .specification); source = package.text(8, profile: .specification)
        originalBuild = package.metadata[7].flatMap { $0.count == 32 ? $0.hex : nil } ?? ""
        buildID = originalBuild
        icon = package.metadata[3]
        // Titles and covers are independent records. One may be unreadable.
        var unreadable = false
        func read(_ type: UInt16) -> [String: Data] {
            guard let data = package.metadata[type] else { return [:] }
            do { return try MetadataCodec.localized(data) }
            catch { unreadable = true; return [:] }
        }
        let titles = read(9), icons = read(10)
        localized = Set(titles.keys).union(icons.keys).sorted().map { tag in
            let title = titles[tag].flatMap { String(data: $0, encoding: .utf8) }
            if titles[tag] != nil && title == nil { unreadable = true }
            return LocalizedEntry(language: tag, title: title ?? "", icon: icons[tag])
        }
        decodingNotice = unreadable
            ? L10n.text("Vorhandene Sprachdaten sind nicht lesbar. Sie bleiben erhalten, solange du die Sprachliste nicht änderst.") : nil
        originalLocalized = localized
    }

    mutating func importApplicationData(_ control: ApplicationControl, fromPackage: Bool) -> Bool {
        // Never embed a manually selected external control record into a different game.
        let addControl = fromPackage && original.metadata[2] == nil && importedControl == nil && control.rawData != nil
        if addControl { importedControl = control.rawData }
        // A non-empty, undecodable text record is not a missing value.
        func readable(_ tag: UInt16) -> Bool {
            guard let data = original.metadata[tag] else { return true }
            return String(data: data, encoding: .utf8) != nil
        }
        let changed = fillMissing(name: readable(5) ? control.name : "", publisher: readable(6) ? control.publisher : "",
                                  version: readable(4) ? control.displayVersion : "", titles: control.titles,
                                  cover: control.icons.cover(for: control.primaryLanguage),
                                  icons: control.icons.localized, preferGameIcons: fromPackage)
        return addControl || changed
    }

    mutating func fillMissing(name: String, publisher: String, version: String = "", titles: [String: String] = [:],
                              cover: Data? = nil, icons: [String: Data] = [:], preferGameIcons: Bool = false) -> Bool {
        // Only decoded original icons from this package take precedence.
        // Compare bytes rather than dimensions so repeated imports are a no-op.
        func prefers(_ candidate: Data, over current: Data?) -> Bool {
            current == nil || (preferGameIcons && candidate != current)
        }
        var changed = false
        if self.name.isEmpty && !name.isEmpty { self.name = name; changed = true }
        if self.publisher.isEmpty && !publisher.isEmpty { self.publisher = publisher; changed = true }
        if displayVersion.isEmpty && !version.isEmpty { displayVersion = version; changed = true }
        if let cover, prefers(cover, over: icon) { icon = cover; changed = true }
        // An opaque language list must survive importing unrelated text fields.
        if decodingNotice == nil {
            for tag in Set(titles.keys).union(icons.keys).sorted() {
                if let index = localized.firstIndex(where: { $0.tag == tag }) {
                    if localized[index].title.isEmpty, let title = titles[tag] {
                        localized[index].title = title
                        changed = true
                    }
                    if let image = icons[tag], prefers(image, over: localized[index].icon) {
                        localized[index].icon = image
                        changed = true
                    }
                } else {
                    localized.append(LocalizedEntry(language: tag, title: titles[tag] ?? "", icon: icons[tag]))
                    changed = true
                }
            }
        }
        return changed
    }

    /// Copy only this draft's default title and cover, keeping localized overrides and row IDs.
    mutating func fillStandardLanguages() throws -> Int {
        if let decodingNotice { throw NUPError(decodingNotice) }
        var entries = localized
        var changed = 0
        var copiedCover = false
        for tag in Self.standardLanguageTags {
            let index = entries.firstIndex { $0.tag == tag } ?? entries.endIndex
            if index == entries.endIndex { entries.append(LocalizedEntry(language: tag)) }
            let needsTitle = entries[index].title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let needsCover = entries[index].icon?.isEmpty != false
            guard needsTitle || needsCover else { continue }
            if needsTitle {
                try require(!name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                            L10n.text("Gib zuerst unter „Anwendungsdaten“ den Spieltitel ein."))
                entries[index].title = name
            }
            if needsCover {
                guard let icon, !icon.isEmpty else {
                    throw NUPError(L10n.text("Wähle zuerst unter „Anwendungsdaten“ ein Cover aus."))
                }
                entries[index].icon = icon
                copiedCover = true
            }
            changed += 1
        }
        guard changed > 0 else { return 0 }
        if let error = LocalizedEntry.validationError(in: entries, original: originalLocalized) { throw NUPError(error) }
        // Data copies share storage until encoding. Bound the expanded records before serialization.
        var bytes = 0
        for entry in entries {
            let header = 5 + entry.tag.utf8.count
            if !entry.title.isEmpty { bytes += header + entry.title.utf8.count }
            if let image = entry.icon { bytes += header + image.count }
        }
        try require(bytes <= MetadataTransaction.metadataLimit, L10n.text("Metadaten überschreiten das Paketlimit."))
        if copiedCover, let icon {
            try require(LibraryMetadataReader.makeThumbnail(icon) != nil, L10n.text("Das neue Cover ist kein unterstütztes PNG-/JPEG-Bild."))
        }
        var candidate = self
        candidate.localized = entries
        let total = try candidate.metadata().values.reduce(0) { $0 + 8 + $1.count }
        try require(total <= MetadataTransaction.metadataLimit, L10n.text("Metadaten überschreiten das Paketlimit."))
        localized = entries
        return changed
    }

    var hasChanges: Bool {
        name != original.text(5, profile: .specification) || publisher != original.text(6, profile: .specification) ||
        displayVersion != original.text(4, profile: .specification) || source != original.text(8, profile: .specification) ||
        buildID != originalBuild || importedControl != nil || icon != original.metadata[3] || localized != originalLocalized
    }
    var validationError: String? {
        if buildID != originalBuild && !buildID.isEmpty && (buildID.utf8.count != 64 || !buildID.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        })) { return L10n.text("Build-ID: 64 Hex-Zeichen eingeben oder das Feld leeren.") }
        if localized != originalLocalized {
            return LocalizedEntry.validationError(in: localized, original: originalLocalized)
        }
        return nil
    }
    func metadata() throws -> [UInt16: Data] {
        if let error = validationError { throw NUPError(error) }
        var result = original.metadata
        if let importedControl { result[2] = importedControl }
        for (type, text) in [(UInt16(5), name), (6, publisher), (4, displayVersion), (8, source)] {
            if text != original.text(type, profile: .specification) { result[type] = text.isEmpty ? nil : Data(text.utf8) }
        }
        if icon != original.metadata[3] { result[3] = icon }
        if buildID != originalBuild {
            if buildID.isEmpty { result[7] = nil }
            else {
                let bytes = Array(buildID.utf8)
                result[7] = Data(stride(from: 0, to: bytes.count, by: 2).map { index in
                    UInt8(String(decoding: bytes[index..<(index + 2)], as: UTF8.self), radix: 16)!
                })
            }
        }
        if localized != originalLocalized {
            let oldTitles = try? original.metadata[9].map(MetadataCodec.localized) ?? [:]
            let oldIcons = try? original.metadata[10].map(MetadataCodec.localized) ?? [:]
            let previous = Dictionary(uniqueKeysWithValues: originalLocalized.map { ($0.id, $0) })
            var titles: [String: Data] = [:], icons: [String: Data] = [:]
            for entry in localized {
                let tag = entry.tag
                if let old = previous[entry.id], old.title == entry.title {
                    titles[tag] = oldTitles?[old.language]
                } else if !entry.title.isEmpty { titles[tag] = Data(entry.title.utf8) }
                if let image = entry.icon { icons[tag] = image }
            }
            if titles != (oldTitles ?? [:]) { result[9] = titles.isEmpty ? nil : try MetadataCodec.localizedData(titles) }
            if icons != (oldIcons ?? [:]) { result[10] = icons.isEmpty ? nil : try MetadataCodec.localizedData(icons) }
        }
        return result
    }
}
