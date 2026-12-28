import Foundation

extension LibrarySnapshot {
    func matching(_ query: String, metadata: [URL: LibraryItemMetadata] = [:]) -> [LibraryEntry] {
        let terms = Self.searchKey(query).split(whereSeparator: \.isWhitespace).map { LibrarySearchTerm(String($0)) }
        guard !terms.isEmpty else { return entries }
        return entries.filter { entry in
            let item = metadata[entry.url]
            return terms.allSatisfy { $0.matches(entry, item) }
        }
    }

    static func searchKey(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "de_DE"))
    }
}

private struct LibrarySearchTerm {
    let text: String
    let hex: String?
    let packageID: UInt64?

    init(_ text: String) {
        self.text = text
        let digits = text.hasPrefix("0x") ? String(text.dropFirst(2)) : text
        // A lone number in a game name should not match almost every ID.
        hex = (4...16).contains(digits.count) && digits.allSatisfy(\.isHexDigit) ? digits : nil
        packageID = hex?.count == 16 ? UInt64(digits, radix: 16) : nil
    }

    func matches(_ entry: LibraryEntry, _ item: LibraryItemMetadata?) -> Bool {
        if entry.searchKey.contains(text) { return true }
        guard let item else { return false }
        if item.searchKey?.contains(text) == true || item.publisherKey?.contains(text) == true ||
            item.versionKey?.contains(text) == true { return true }
        if let hex, item.idKey?.contains(hex) == true { return true }
        guard let packageID, packageID != 0 else { return false }
        return item.packages?.contains { $0.titleID == packageID } == true
    }
}

enum LibrarySort: String, CaseIterable, Sendable {
    case path, title, size, modified, added, version, dlcs, publisher

    var needsMetadata: Bool { self != .path && self != .size && self != .modified && self != .added }
    var descendingByDefault: Bool { self == .size || self == .modified || self == .added || self == .version || self == .dlcs }

    func label(_ language: AppLanguage) -> String {
        switch self {
        case .path: language.text("Pfad")
        case .title: language.text("Spielname")
        case .size: language.text("Größe")
        case .modified: language.text("Änderungsdatum")
        case .added: language.text("Zuletzt hinzugefügt")
        case .version: language.text("Version")
        case .dlcs: language.text("DLC-Anzahl")
        case .publisher: language.text("Publisher")
        }
    }

    func ordered(_ rows: [LibraryEntry], metadata: [URL: LibraryItemMetadata], descending: Bool,
                 added: [URL: Date] = [:]) -> [LibraryEntry] {
        // Resolve metadata once per entry. Unknown values always sort last,
        // with the scanner's natural path order preserved for ties.
        func sorted<T>(_ key: (LibraryEntry) -> T?, by less: (T, T) -> Bool) -> [LibraryEntry] {
            rows.map { ($0, key($0)) }.sorted { a, b in
                guard let x = a.1 else { return false }
                guard let y = b.1 else { return true }
                return descending ? less(y, x) : less(x, y)
            }.map(\.0)
        }
        func natural(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
        switch self {
        case .path: return descending ? Array(rows.reversed()) : rows
        case .title: return sorted({ metadata[$0.url]?.title ?? $0.url.deletingPathExtension().lastPathComponent }, by: natural)
        case .size: return sorted({ $0.size }, by: <)
        case .modified: return sorted({ $0.modified }, by: <)
        case .added: return sorted({ added[$0.url] }, by: <)
        case .publisher: return sorted({ metadata[$0.url]?.publisher }, by: natural)
        case .version:
            return sorted({ metadata[$0.url]?.displayVersion }) {
                $0.compare($1, options: [.numeric, .caseInsensitive]) == .orderedAscending
            }
        case .dlcs:
            return sorted({ entry -> Int? in
                guard let item = metadata[entry.url], item.notice == nil else { return nil }
                return item.dlcCount
            }, by: <)
        }
    }
}

/// Presentation only. Unlike a new integrity check this never opens a NUP,
/// resolves file links, or authorizes skipping verification.
struct LibraryCheckIndex: Sendable {
    let id = UUID()
    private var stamps: [URL: IntegrityHistory.Stamp] = [:]

    init() {}

    init(entries: [LibraryEntry], history: IntegrityHistory = IntegrityHistory()) {
        for entry in entries where !entry.isOffline {
            if Task.isCancelled { break }
            stamps[entry.url] = history.last(entry.url)
        }
    }

    func status(_ entry: LibraryEntry, _ item: LibraryItemMetadata?) -> LibraryCondition? {
        guard !entry.isOffline, let item, item.notice == nil, let revision = item.revision,
              let header = item.archiveHeader else { return nil }
        guard let stamp = stamps[entry.url], stamp.revision == revision, stamp.header == header,
              header.count == 128, stamp.files >= 0 else { return .unchecked }
        if stamp.valid, stamp.date != nil, stamp.failedFiles == nil, stamp.repairable != true { return .verified }
        if !stamp.valid, stamp.repairable == true, stamp.failedFiles == nil { return .repairable }
        if !stamp.valid, let count = stamp.failedFiles, count > 0 && count <= stamp.files { return .fileErrors }
        return .unchecked
    }
}

enum LibraryCondition: String, CaseIterable, Sendable {
    case missingMetadata, missingCover, missingVersion, unreadable, offline, verified, unchecked, fileErrors, repairable

    var needsHistory: Bool { self == .verified || self == .unchecked || self == .fileErrors || self == .repairable }

    func label(_ language: AppLanguage) -> String {
        switch self {
        case .missingMetadata: language.text("Fehlende Metadaten")
        case .missingCover: language.text("Ohne Cover")
        case .missingVersion: language.text("Ohne Versionsangabe")
        case .unreadable: language.text("Nicht lesbar")
        case .offline: language.text("Offline")
        case .verified: language.text("Vollständig geprüft")
        case .unchecked: language.text("Prüfung ausstehend")
        case .fileErrors: language.text("Mit Dateifehlern")
        case .repairable: language.text("Reparatur möglich")
        }
    }

    func matches(_ entry: LibraryEntry, item: LibraryItemMetadata?, checks: LibraryCheckIndex) -> Bool {
        switch self {
        case .offline: return entry.isOffline
        case .unreadable: return !entry.isOffline && item?.notice != nil
        case .verified, .unchecked, .fileErrors, .repairable: return checks.status(entry, item) == self
        case .missingMetadata: return item?.notice == nil && item?.missingMetadata == true
        case .missingCover: return item?.notice == nil && item?.includesGame == true && item?.hasCover == false
        case .missingVersion: return item?.notice == nil && item?.includesGame == true && item?.hasDisplayVersion == false
        }
    }
}

struct LibraryFilter: Equatable, Sendable {
    var codec: NUPCompressionCodec?
    var duplicatesOnly = false
    var folder: URL?
    var favoritesOnly = false
    var category: String?
    var smart: LibraryRule?
    var onlineOnly = false
    var condition: LibraryCondition?

    func apply(to snapshot: LibrarySnapshot, search: String,
               metadata: [URL: LibraryItemMetadata], collection: LibraryCollection = .init(),
               checks: LibraryCheckIndex = .init()) -> [LibraryEntry] {
        var counts: [UInt64: Int] = [:]
        if duplicatesOnly {
            for entry in snapshot.entries {
                if let id = metadata[entry.url]?.titleID, id != 0 { counts[id, default: 0] += 1 }
            }
        }
        return snapshot.matching(search, metadata: metadata).filter { entry in
            if onlineOnly && entry.isOffline { return false }
            if let folder, !LibrarySnapshot.contains(entry.url, in: folder) { return false }
            if favoritesOnly && !collection.favorites.contains(entry.url.path) { return false }
            if let category, collection.categories[category]?.contains(entry.url.path) != true { return false }
            let item = metadata[entry.url]
            if let condition, !condition.matches(entry, item: item, checks: checks) { return false }
            if let smart, !smart.matches(entry, item: item) { return false }
            if duplicatesOnly && counts[item?.titleID ?? 0, default: 0] < 2 { return false }
            guard let codec else { return true }
            guard let compression = item?.compression else { return false }
            return codec == .raw ? compression.isRawOnly : compression.count(codec) > 0
        }
    }
}
