import Foundation

struct ArchivePendingFile: Identifiable, Sendable {
    let id = UUID()
    let nodeID: Int
    let package: Int
    let directory: Int
    let url: URL
    let revision: FileRevision
    var name: String { url.lastPathComponent.precomposedStringWithCanonicalMapping }
}

struct ArchiveEditDraft: Sendable {
    private(set) var archive: NUPArchive
    var packages: [ArchivePackageDraft]
    private(set) var additions: [ArchivePendingFile] = []
    private(set) var removals: Set<Int> = []
    private(set) var fileRevision = UUID()
    private var nextNodeID = -1

    init(archive: NUPArchive) { self.archive = archive; packages = archive.packages.map(ArchivePackageDraft.init) }
    mutating func rebase(on recovered: NUPArchive) throws {
        try require(recovered.url.standardizedFileURL == archive.url.standardizedFileURL &&
                    recovered.revision.device == archive.revision.device && recovered.revision.inode == archive.revision.inode &&
                    recovered.fileSize == archive.fileSize && recovered.header == archive.header && recovered.toc == archive.toc,
                    L10n.text("Der zurückgenommene Stand entspricht nicht dem Entwurf."))
        archive = recovered; fileRevision = UUID()
    }
    var hasChanges: Bool { packages.contains(where: \.hasChanges) || !additions.isEmpty || !removals.isEmpty }
    var validationError: String? {
        for (index, package) in packages.enumerated() {
            if let error = package.validationError { return L10n.text("Paket \(String(describing: index + 1)): \(String(describing: error))") }
        }
        return nil
    }
    var summary: AppMessage {
        let edited = packages.filter(\.hasChanges).count
        return .localized("\(String(edited)) Paket(e) bearbeitet · \(String(additions.count)) Datei(en) hinzugefügt · \(String(removals.count)) entfernt — noch nicht gespeichert")
    }
    mutating func stageFiles(package: Int, directory: Int, urls: [URL], removing: Set<Int> = []) throws {
        try require(archive.packages.indices.contains(package) && archive.directories.indices.contains(directory) && archive.owns(node: directory, package: package), L10n.text("Zielordner gehört nicht zum Paket."))
        try require(removing.allSatisfy { archive.files.indices.contains($0) && archive.owns(node: archive.directories.count + $0, package: package) }, L10n.text("Datei gehört nicht zum ausgewählten Paket."))
        var candidate = self
        candidate.removals.formUnion(removing)
        for url in urls {
            try require(url.isFileURL, L10n.text("Nur lokale Dateien können hinzugefügt werden."))
            let input = try regularFile(url); defer { try? input.close() }
            let revision = try FileRevision(handle: input)
            try require(revision.device != archive.revision.device || revision.inode != archive.revision.inode, L10n.text("Die NUP kann nicht in sich selbst eingefügt werden."))
            candidate.additions.append(ArchivePendingFile(nodeID: candidate.nextNodeID, package: package, directory: directory, url: url, revision: revision))
            candidate.nextNodeID -= 1
        }
        try candidate.validateFileTargets()
        candidate.fileRevision = UUID(); self = candidate
    }

    private func validateFileTargets() throws {
        let request = try request(includeMetadata: false)
        try ArchiveFilePlan.validateTargets(archive: archive, groups: request.files.map {
            ArchiveFilePlanGroup(package: $0.package, directory: $0.directory,
                additions: $0.additions.map { NUPFile(name: $0.lastPathComponent.precomposedStringWithCanonicalMapping) }, removing: $0.removing)
        }, stageSize: 0)
    }
    mutating func removePending(nodes: Set<Int>) {
        additions.removeAll { nodes.contains($0.nodeID) }; fileRevision = UUID()
    }
    mutating func restoreFiles(_ indices: Set<Int>) throws {
        guard !removals.isDisjoint(with: indices) else { return }
        var candidate = self
        candidate.removals.subtract(indices)
        // A staged replacement can already occupy the restored file's path.
        if !additions.isEmpty { try candidate.validateFileTargets() }
        candidate.fileRevision = UUID()
        self = candidate
    }

    func request(includeMetadata: Bool = true) throws -> ArchiveEditRequest {
        var request = ArchiveEditRequest(), groups: [Int: ArchiveFileMutation] = [:]
        for file in additions {
            if groups[file.directory] == nil { groups[file.directory] = ArchiveFileMutation(package: file.package, directory: file.directory) }
            if let earlier = request.sourceRevisions[file.url] {
                try require(earlier == file.revision, L10n.text("Eine Quelldatei wurde zwischen zwei Auswahlen verändert. Bitte neu auswählen."))
            }
            groups[file.directory]!.additions.append(file.url); request.sourceRevisions[file.url] = file.revision
        }
        for index in removals {
            guard archive.files.indices.contains(index),
                  let owner = archive.packageForNode(archive.directories.count + index)
            else { throw NUPError(L10n.text("Datei gehört nicht zu diesem Archiv.")) }
            let package = archive.packages[owner]
            if groups[package.root] == nil { groups[package.root] = ArchiveFileMutation(package: package.id, directory: package.root) }
            groups[package.root]!.removing.insert(index)
        }
        request.files = groups.keys.sorted().map { groups[$0]! }
        if includeMetadata {
            for (index, draft) in packages.enumerated() where draft.hasChanges {
                let records = try draft.metadata()
                if records != archive.packages[index].metadata { request.metadata[index] = records }
            }
        }
        return request
    }

    func nodes(package: Int, query: String) -> [BrowserNode] {
        let grouped = Dictionary(grouping: additions.filter { $0.package == package }, by: \.directory)
        func append(_ node: BrowserNode) -> BrowserNode {
            guard let children = node.children else { return node }
            var result = node
            let added = (grouped[node.id] ?? []).map {
                BrowserNode(id: $0.nodeID, name: $0.name, size: UInt64(clamping: $0.revision.size))
            }
            let existing = children.map(append)
            result.children = added.isEmpty ? existing : (existing + added).sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
            return result
        }
        var nodes = archive.browserNodes(package: package)
        if !grouped.isEmpty {
            nodes = nodes.map(append)
            // The package root itself is not displayed as a row.
            nodes += (grouped[archive.packages[package].root] ?? []).map {
                BrowserNode(id: $0.nodeID, name: $0.name, size: UInt64(clamping: $0.revision.size))
            }
            nodes.sort { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
        }
        return BrowserTreeSearch.matching(nodes, query: query)
    }
}

extension ArchiveEditDraft {
    /// Fill only the library's missing display fields. Never copy control data
    /// between packages or replace a custom icon, a translation or an opaque tag.
    mutating func fillMissingLibraryMetadata(context: JobContext) throws -> (package: Int?, message: AppMessage) {
        try context.check()
        let archive = try self.archive.refreshedSMBSource(context: context)
        let input = try regularFile(archive.url)
        defer { try? input.close() }
        try require(FileRevision(handle: input) == archive.revision, L10n.text("Die NUP wurde verändert. Bitte erneut öffnen."))
        let sources = try ArchiveApplicationSource.index(in: archive, context: context)
        var budget = ArchiveApplicationSource.readLimit
        let base = archive.packages.first { $0.kind == 0 }
        let latest = LibraryMetadataReader.latestUpdate(in: archive.packages)
        let versionPackage = (latest ?? base)?.id
        let game = packages.filter { $0.original.kind <= 1 }
        let info = LibraryMetadataReader.metadata(from: archive.packages).item
        var title = info.title == nil && !game.contains { !$0.name.isEmpty }
        var publisher = !info.hasPublisher && !game.contains { !$0.publisher.isEmpty }
        var cover = !info.hasCover && !game.contains { $0.icon != nil }
        var version = !info.hasDisplayVersion && versionPackage.map { packages[$0].displayVersion.isEmpty } == true
        let candidates = [base, latest].compactMap { $0 } + archive.packages.filter { $0.kind == 1 && $0.id != latest?.id }
        var updated = packages
        var total = archive.packages.reduce(0) { $0 + $1.metaSize }
        var fields: [String] = []
        var focus: Int?
        for package in candidates {
            try context.check()
            let id = package.id
            guard title || publisher || cover || (version && id == versionPackage),
                  sources[id] != nil || package.metadata[2] != nil else { continue }
            let source = sources[id] ?? ArchiveApplicationSource()
            let (control, _) = try source.read(archive, package: package, input: input, budget: &budget, context: context)
            let start = fields.count
            func missing(_ tag: UInt16) -> Bool { package.metadata[tag]?.isEmpty != false }
            func text(_ value: String) -> String? { LibraryMetadataReader.readableText(Data(value.utf8)) }
            if title, missing(5), let value = text(control.name) {
                updated[id].name = value; title = false; fields.append(L10n.text("Titel"))
            }
            if publisher, missing(6), let value = text(control.publisher) {
                updated[id].publisher = value; publisher = false; fields.append(L10n.text("Publisher"))
            }
            if version, id == versionPackage, missing(4), let value = text(control.displayVersion) {
                updated[id].displayVersion = value; version = false; fields.append(L10n.text("Angezeigte Version"))
                focus = id
            }
            if cover, missing(3), let image = control.icons.cover(for: control.primaryLanguage) {
                updated[id].icon = image; cover = false; fields.append(L10n.text("Cover"))
            }
            guard fields.count > start else { continue }
            if focus == nil { focus = id }
            let size = try updated[id].metadata().values.reduce(0) { $0 + 8 + $1.count }
            total += size - package.metaSize
            try require(size <= MetadataTransaction.metadataLimit && total <= 256 * 1024 * 1024,
                        L10n.text("Metadaten überschreiten das Speicherlimit."))
        }
        try archive.revision.requireCurrent(at: archive.url)
        try context.check()
        guard !fields.isEmpty else {
            return (nil, .localized("Keine passenden Angaben in der NUP gefunden. Du kannst die fehlenden Felder manuell ergänzen."))
        }
        packages = updated
        let names = fields.joined(separator: ", ")
        return (focus, .localized("Aus NUP vorgemerkt · \(names) · Mit „Übernehmen“ speichern."))
    }
}
