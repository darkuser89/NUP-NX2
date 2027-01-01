import Foundation

extension LibraryNaming {
    struct Record: Codable, Sendable {
        let before: URL
        let after: URL
        let folder: Bool
        var revision: FileRevision
    }

    struct Batch: Codable, Sendable, Identifiable {
        let id: UUID
        let date: Date
        var records: [Record]
    }

    struct History: Codable, Sendable {
        private static let key = "libraryRenameHistory.v1"
        private(set) var batches: [Batch] = []

        static func load(_ defaults: UserDefaults) -> Self {
            guard let data = defaults.data(forKey: key),
                  let result = try? PropertyListDecoder().decode(Self.self, from: data) else { return Self() }
            return result
        }

        mutating func update(_ report: Report, undoID: UUID?, defaults: UserDefaults) {
            guard !report.records.isEmpty else { return }
            if let undoID {
                guard let index = batches.firstIndex(where: { $0.id == undoID }) else { return }
                batches[index].records.removeAll { report.changes[$0.after] == $0.before }
                if batches[index].records.isEmpty { batches.remove(at: index) }
                // If a prior rename now points to the same file again, follow
                // the ctime change caused by this undo, never a content change.
                let restored = Dictionary(report.records.map { ($0.after, $0.revision) }, uniquingKeysWith: { a, _ in a })
                for i in batches.indices {
                    for j in batches[i].records.indices {
                        let record = batches[i].records[j]
                        if let revision = restored[record.after], revision.differsOnlyInChangeTime(from: record.revision) {
                            batches[i].records[j].revision = revision
                        }
                    }
                }
            } else {
                batches.insert(Batch(id: UUID(), date: Date(), records: report.records), at: 0)
                batches = Array(batches.prefix(10))
            }
            if let data = try? PropertyListEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
        }
    }

    static func prepareFolders(_ entries: [LibraryEntry], catalog: LibrarySnapshot, protected: Set<URL>,
                               context: JobContext) throws -> Plan {
        let plan = try prepare(entries, catalog: catalog, protected: protected, context: context)
        var targets = [String: Int]()
        let locked = reserved(protected, roots: catalog.folders)
        let rootPaths = Set(catalog.folders.map(\.path))
        var rows = try plan.sources.map { source -> Row in
            try context.check()
            var row = Row(source: source, folder: true)
            guard let values = source.values else { row.reason = source.problem; return row }
            do {
                try require(!rootPaths.contains(row.from.path), L10n.text("Bibliotheksordner bleiben unverändert."))
                let name = String(try values.filename("{title}").dropLast(4))
                let target = row.from.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
                if name == row.from.lastPathComponent { row.reason = L10n.text("Keine Änderung"); return row }
                row.destination = target.appendingPathComponent(row.id.lastPathComponent, isDirectory: false)
                try validate(row, locked: locked)
                targets[target.path.lowercased(), default: 0] += 1
            } catch { row.destination = nil; row.reason = error.localizedDescription }
            return row
        }
        for i in rows.indices {
            if let target = rows[i].to, targets[target.path.lowercased(), default: 0] > 1 {
                rows[i].reason = L10n.text("Mehrere Dateien hätten denselben Namen.")
                rows[i].destination = nil
            }
        }
        return Plan(sources: plan.sources, existing: [], proposed: rows)
    }

    static func prepareUndo(_ batch: Batch, catalog: LibrarySnapshot, protected: Set<URL>,
                            context: JobContext) throws -> Plan {
        let known = Set(catalog.entries.map(\.url))
        let locked = reserved(protected, roots: catalog.folders)
        var rows: [Row] = []
        for (i, change) in batch.records.enumerated() {
            try context.report(Double(i) / Double(batch.records.count), .verbatim(change.after.lastPathComponent))
            let source = Source(url: change.after, revision: change.revision, values: nil, problem: nil)
            var row = Row(source: source, destination: change.before, folder: change.folder)
            do {
                try require(known.contains(change.after) && catalog.root(containing: change.before) != nil,
                            L10n.text("Datei fehlt in der aktuellen Bibliothek."))
                try validate(row, locked: locked)
                let current = try change.revision.revalidated(at: change.after, context: context)
                if current != change.revision {
                    row = Row(source: Source(url: change.after, revision: current, values: nil, problem: nil),
                              destination: change.before, folder: change.folder)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { row.destination = nil; row.reason = error.localizedDescription }
            rows.append(row)
        }
        return Plan(sources: rows.map(\.source), existing: [], proposed: rows, undoID: batch.id)
    }

    private static func reserved(_ protected: Set<URL>, roots: [URL]) -> Set<String> {
        let paths = Array(protected) + roots
        return Set(paths.map { $0.resolvingSymlinksInPath().path.lowercased() })
    }

    static func validate(_ row: Row, locked: Set<String> = []) throws {
        guard let dest = row.destination, let target = row.to,
              row.id.isFileURL, dest.isFileURL, row.id.standardizedFileURL.path == row.id.path,
              dest.standardizedFileURL.path == dest.path,
              row.from.deletingLastPathComponent().path == target.deletingLastPathComponent().path,
              row.id.pathExtension.lowercased() == "nup", dest.pathExtension.lowercased() == "nup",
              row.id.resolvingSymlinksInPath().path == row.id.path else {
            throw NUPError(L10n.text("Ungültiger Zielordner."))
        }
        try safeName(target.lastPathComponent)
        for path in [row.from.path.lowercased(), target.path.lowercased()] {
            if locked.contains(path) || (row.folder && locked.contains(where: { $0.hasPrefix(path + "/") })) {
                throw NUPError(L10n.text("Datei geöffnet oder für einen Auftrag reserviert."))
            }
        }
        try requireNewDestination(target)
        try validateContents(row, destination: dest)
    }

    static func validateContents(_ row: Row, destination dest: URL) throws {
        try ArchiveContentJournal.requireNoPendingChanges(at: row.id)
        if row.folder {
            let files = try FileManager.default.contentsOfDirectory(atPath: row.from.path)
            try require(dest.lastPathComponent == row.id.lastPathComponent &&
                        files.contains(row.id.lastPathComponent) &&
                        files.allSatisfy { $0 == row.id.lastPathComponent || $0 == ".DS_Store" },
                        L10n.text("Nur Spielordner mit genau einer NUP und ohne weitere Inhalte sind geeignet."))
        } else {
            try ArchiveContentJournal.requireNoPendingChanges(at: dest)
        }
    }
}
