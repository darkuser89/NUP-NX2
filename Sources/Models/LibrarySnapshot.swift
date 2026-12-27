import Foundation

struct LibraryEntry: Identifiable, Sendable, Equatable {
    let url: URL
    let relativePath: String
    let size: Int64?
    let modified: Date?
    let searchKey: String
    var isOffline = false
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

extension LibraryEntry {
    init(url: URL, relativePath: String, revision: FileRevision) {
        let modified = Double(revision.modifiedSeconds) + Double(revision.modifiedNanoseconds) / 1_000_000_000
        self.init(url: url, relativePath: relativePath, size: revision.size,
                  modified: Date(timeIntervalSince1970: modified), searchKey: LibrarySnapshot.searchKey(relativePath))
    }
}

struct LibrarySnapshot: Identifiable, Sendable {
    let id = UUID()
    let folder: URL
    let entries: [LibraryEntry]
    let warnings: [String]

    var additionalFolders: [URL] = []
    var offlineFolders = Set<URL>()
    var networkFolders = Set<URL>()
    var folders: [URL] { [folder] + additionalFolders }

    func replacingEntries(_ items: [LibraryEntry]) -> Self {
        Self(folder: folder, entries: items, warnings: warnings, additionalFolders: additionalFolders,
             offlineFolders: offlineFolders, networkFolders: networkFolders)
    }

    static func contains(_ url: URL, in folder: URL) -> Bool {
        let parts = url.pathComponents, root = folder.pathComponents
        return parts.count > root.count && parts.starts(with: root)
    }

    func root(containing url: URL) -> URL? {
        folders.first { Self.contains(url, in: $0) }
    }

    private func entry(for url: URL, revision: FileRevision) -> LibraryEntry? {
        guard url.pathExtension.lowercased() == "nup" else { return nil }
        // Use the same canonical parent as the scanner.
        let file = LibraryScanner.fileURL(url)
        guard let root = root(containing: file) else { return nil }
        let relative = file.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
        return LibraryEntry(url: file, relativePath: relative, revision: revision)
    }

    func applying(_ report: ConversionReport) -> LibrarySnapshot? {
        let removed = Set(report.deleted.map(LibraryScanner.fileURL))
        var updated = entries.filter { !removed.contains($0.url) }
        var indices: [URL: Int] = [:]
        for (index, entry) in updated.enumerated() { indices[entry.url] = index }
        var changed = !removed.isEmpty
        for url in report.items.compactMap(\.output) {
            guard let revision = try? FileRevision(at: url), let item = entry(for: url, revision: revision) else { continue }
            if let index = indices[item.url] {
                updated[index] = item
            } else {
                indices[item.url] = updated.count
                updated.append(item)
            }
            changed = true
        }
        guard changed else { return nil }
        updated.sort { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        return replacingEntries(updated)
    }

    func renaming(_ changes: [URL: URL]) -> LibrarySnapshot {
        var items = entries.map { entry in
            guard let target = changes[entry.url] else { return entry }
            guard let root = root(containing: target) else { return entry }
            let path = target.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            return LibraryEntry(url: target, relativePath: path, size: entry.size, modified: entry.modified,
                                searchKey: Self.searchKey(path))
        }
        items.sort { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        return replacingEntries(items)
    }

    func updatingMetadata(_ changes: [URL: LibraryMetadataResult]) -> LibrarySnapshot {
        let updated = entries.map { entry in
            guard let revision = changes[entry.url]?.item.revision else { return entry }
            return LibraryEntry(url: entry.url, relativePath: entry.relativePath, revision: revision)
        }
        return replacingEntries(updated)
    }

    func updatingFile(_ archive: NUPArchive) -> (snapshot: LibrarySnapshot, url: URL)? {
        var updated = entries
        // Preserve the scanner's original URL as the selection and artwork key.
        // Foundation may spell the same directory as /var or /private/var.
        func refresh(_ index: Int) -> (LibrarySnapshot, URL) {
            let original = entries[index]
            updated[index] = LibraryEntry(url: original.url, relativePath: original.relativePath, revision: archive.revision)
            return (replacingEntries(updated), entries[index].url)
        }
        if let index = entries.firstIndex(where: { $0.url == archive.url }) { return refresh(index) }
        guard let item = entry(for: archive.url, revision: archive.revision) else { return nil }
        if let index = entries.firstIndex(where: { $0.url == item.url }) { return refresh(index) }
        let index = updated.firstIndex { $0.relativePath.localizedStandardCompare(item.relativePath) == .orderedDescending }
        updated.insert(item, at: index ?? updated.endIndex)
        return (replacingEntries(updated), item.url)
    }

    func matching(_ query: String, metadata: [URL: LibraryItemMetadata] = [:]) -> [LibraryEntry] {
        let key = Self.searchKey(query.trimmingCharacters(in: .whitespacesAndNewlines))
        return key.isEmpty ? entries : entries.filter {
            $0.searchKey.contains(key) || metadata[$0.url]?.searchKey?.contains(key) == true
        }
    }

    static func searchKey(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "de_DE"))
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

    func apply(to snapshot: LibrarySnapshot, search: String,
               metadata: [URL: LibraryItemMetadata], collection: LibraryCollection = .init()) -> [LibraryEntry] {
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
            if let smart, !smart.matches(entry, item: item) { return false }
            if duplicatesOnly && counts[item?.titleID ?? 0, default: 0] < 2 { return false }
            guard let codec else { return true }
            guard let compression = item?.compression else { return false }
            return codec == .raw ? compression.isRawOnly : compression.count(codec) > 0
        }
    }
}
