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

    func addingCopies(_ copies: [LibraryEntry]) -> Self {
        let added = Set(copies.map(\.url))
        let updated = entries.filter { !added.contains($0.url) } + copies
        return replacingEntries(updated.sorted {
            let order = $0.relativePath.localizedStandardCompare($1.relativePath)
            return order == .orderedSame ? $0.url.path < $1.url.path : order == .orderedAscending
        })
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
}
