import Foundation

struct LibraryEntry: Identifiable, Sendable {
    let url: URL
    let relativePath: String
    let size: Int64?
    let modified: Date?
    let searchKey: String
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

    private func entry(for url: URL, revision: FileRevision) -> LibraryEntry? {
        guard url.pathExtension.lowercased() == "nup" else { return nil }
        // Use the same canonical parent as the scanner, including /private/var.
        let file = url.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(url.lastPathComponent, isDirectory: false)
        let root = folder.resolvingSymlinksInPath().pathComponents
        guard file.pathComponents.starts(with: root), file.pathComponents.count > root.count else { return nil }
        let relative = file.pathComponents.dropFirst(root.count).joined(separator: "/")
        return LibraryEntry(url: file, relativePath: relative, revision: revision)
    }

    func applying(_ report: ConversionReport) -> LibrarySnapshot? {
        let removed = report.deleted
        var updated = entries.filter { !removed.contains($0.url) }
        var indices: [String: Int] = [:]
        for (index, entry) in updated.enumerated() { indices[entry.relativePath] = index }
        var changed = !removed.isEmpty
        for url in report.items.compactMap(\.output) {
            guard let revision = try? FileRevision(at: url), let item = entry(for: url, revision: revision) else { continue }
            if let index = indices[item.relativePath] {
                updated[index] = item
            } else {
                indices[item.relativePath] = updated.count
                updated.append(item)
            }
            changed = true
        }
        guard changed else { return nil }
        updated.sort { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        return LibrarySnapshot(folder: folder, entries: updated, warnings: warnings)
    }

    func renaming(_ changes: [URL: URL]) -> LibrarySnapshot {
        var items = entries.map { entry in
            guard let target = changes[entry.url] else { return entry }
            let prefix = entry.relativePath.prefix(upTo: entry.relativePath.lastIndex(of: "/") ?? entry.relativePath.startIndex)
            let path = prefix.isEmpty ? target.lastPathComponent : String(prefix) + "/" + target.lastPathComponent
            return LibraryEntry(url: target, relativePath: path, size: entry.size, modified: entry.modified,
                                searchKey: Self.searchKey(path))
        }
        items.sort { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        return LibrarySnapshot(folder: folder, entries: items, warnings: warnings)
    }

    func updatingMetadata(_ changes: [URL: LibraryMetadataResult]) -> LibrarySnapshot {
        let updated = entries.map { entry in
            guard let revision = changes[entry.url]?.item.revision else { return entry }
            return LibraryEntry(url: entry.url, relativePath: entry.relativePath, revision: revision)
        }
        return LibrarySnapshot(folder: folder, entries: updated, warnings: warnings)
    }

    func updatingFile(_ archive: NUPArchive) -> (snapshot: LibrarySnapshot, url: URL)? {
        var updated = entries
        // Preserve the scanner's original URL as the selection and artwork key.
        // Foundation may spell the same directory as /var or /private/var.
        func refresh(_ index: Int) -> (LibrarySnapshot, URL) {
            let original = entries[index]
            updated[index] = LibraryEntry(url: original.url, relativePath: original.relativePath, revision: archive.revision)
            return (LibrarySnapshot(folder: folder, entries: updated, warnings: warnings), entries[index].url)
        }
        if let index = entries.firstIndex(where: { $0.url == archive.url }) { return refresh(index) }
        guard let item = entry(for: archive.url, revision: archive.revision) else { return nil }
        if let index = entries.firstIndex(where: { $0.relativePath == item.relativePath }) { return refresh(index) }
        let index = updated.firstIndex { $0.relativePath.localizedStandardCompare(item.relativePath) == .orderedDescending }
        updated.insert(item, at: index ?? updated.endIndex)
        return (LibrarySnapshot(folder: folder, entries: updated, warnings: warnings), item.url)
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

    func apply(to snapshot: LibrarySnapshot, search: String,
               metadata: [URL: LibraryItemMetadata]) -> [LibraryEntry] {
        var counts: [UInt64: Int] = [:]
        if duplicatesOnly {
            for entry in snapshot.entries {
                if let id = metadata[entry.url]?.titleID, id != 0 { counts[id, default: 0] += 1 }
            }
        }
        return snapshot.matching(search, metadata: metadata).filter { entry in
            let item = metadata[entry.url]
            if duplicatesOnly && counts[item?.titleID ?? 0, default: 0] < 2 { return false }
            guard let codec else { return true }
            guard let compression = item?.compression else { return false }
            return codec == .raw ? compression.isRawOnly : compression.count(codec) > 0
        }
    }
}
