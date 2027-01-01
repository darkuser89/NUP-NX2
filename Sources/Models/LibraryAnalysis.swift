import Foundation

/// A named, persisted predicate over the catalog. Evaluating it performs no I/O.
struct LibraryRule: Codable, Equatable, Identifiable, Sendable {
    enum Relation: String, Codable, CaseIterable, Sendable {
        case equal = "=", minimum = "≥", maximum = "≤"
        func matches(_ result: ComparisonResult) -> Bool {
            switch self {
            case .equal: result == .orderedSame
            case .minimum: result != .orderedAscending
            case .maximum: result != .orderedDescending
            }
        }
    }
    var id = UUID()
    var name = ""
    var sizeGB = ""
    var sizeRule = Relation.minimum
    var version = ""
    var versionRule = Relation.minimum
    var codec: UInt8?
    var missing = false

    private var sizeInBytes: Int64? {
        guard let number = Double(sizeGB.replacingOccurrences(of: ",", with: ".")),
              number.isFinite, number >= 0, number <= 9_000_000_000 else { return nil }
        return Int64((number * 1_000_000_000).rounded())
    }

    func validated(among existing: [Self]) -> Self? {
        var value = self
        value.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        value.version = version.trimmingCharacters(in: .whitespacesAndNewlines)
        value.sizeGB = sizeGB.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...64).contains(value.name.count), value.version.count <= 64,
              value.name.rangeOfCharacter(from: .controlCharacters) == nil,
              !existing.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(value.name) == .orderedSame }),
              value.sizeGB.isEmpty || value.sizeInBytes != nil,
              codec == nil || codec.flatMap(NUPCompressionCodec.init(rawValue:)) != nil,
              !value.sizeGB.isEmpty || !value.version.isEmpty || codec != nil || missing else { return nil }
        return value
    }

    func matches(_ entry: LibraryEntry, item: LibraryItemMetadata?) -> Bool {
        if !sizeGB.isEmpty {
            guard let bytes = entry.size, let limit = sizeInBytes,
                  sizeRule.matches(bytes == limit ? .orderedSame : (bytes > limit ? .orderedDescending : .orderedAscending))
            else { return false }
        }
        if !version.isEmpty {
            guard let current = item?.displayVersion,
                  versionRule.matches(current.compare(version, options: [.numeric, .caseInsensitive]))
            else { return false }
        }
        if let codec {
            guard let compression = item?.compression, let target = NUPCompressionCodec(rawValue: codec),
                  target == .raw ? compression.isRawOnly : compression.count(target) > 0 else { return false }
        }
        return !missing || item?.missingMetadata == true
    }

    static func decode(_ data: Data) -> [Self] {
        guard let values = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        var ids = Set<UUID>()
        return values.filter { ids.insert($0.id).inserted }
    }
}

struct LibraryStorageEstimate: Sendable {
    var savings: [URL: Int64] = [:]
    var failures: [URL: String] = [:]
    var total: Int64 {
        savings.values.reduce(0) { $0 + min(.max - $0, $1) }
    }

    static func measure(_ entries: [LibraryEntry], context: JobContext) throws -> Self {
        try context.check()
        var result = Self()
        for (index, entry) in entries.enumerated() where !entry.isOffline {
            try context.report(Double(index) / Double(entries.count), .verbatim(entry.name))
            do {
                let preview = try autoreleasepool {
                    try ArchiveContentJournal.requireNoPendingChanges(at: entry.url)
                    let source = CompressionPreview.Source.archive(entry.url, ArchiveConversionOptions(codec: .zstandard, level: 3))
                    return try source.estimate(context: context)
                }
                let delta = max(0, preview.original - preview.estimated)
                result.savings[entry.url] = delta >= Double(Int64.max) ? .max : Int64(delta)
            } catch is CancellationError { throw CancellationError() }
            catch { result.failures[entry.url] = error.localizedDescription }
        }
        try context.check()
        return result
    }
}

/// Pair packages by role and title ID, then by descending internal version for
/// repeated packages. UTF-8 bytes preserve distinct paths that Swift considers
/// canonically equivalent strings. No game data is written during comparison.
enum LibraryFileComparison {
    enum Change: String, Sendable, CaseIterable {
        case changed, added, removed, identical
        func title(in language: AppLanguage) -> String {
            switch self {
            case .changed: language.text("Geändert")
            case .added: language.text("Hinzugefügt")
            case .removed: language.text("Entfernt")
            case .identical: language.text("Identisch")
            }
        }
    }
    struct Package: Hashable, Sendable {
        let kind: UInt8
        let titleID: UInt64
        let occurrence: Int
    }
    struct Key: Hashable, Sendable {
        let package: Package
        let bytes: Data
    }
    struct File: Sendable {
        let size: UInt64
        let codec: UInt8
        let hash: Data
    }
    struct Row: Identifiable, Sendable {
        let id: Key
        let before: File?
        let after: File?
        var path: String { String(decoding: id.bytes, as: UTF8.self) }
        var change: Change {
            guard let before else { return .added }
            guard let after else { return .removed }
            return before.hash == after.hash && before.size == after.size ? .identical : .changed
        }
    }
    struct Report: Sendable {
        let id = UUID()
        let left: URL
        let right: URL
        let verified: Bool
        var groups: [Package] = []
        var versionsA: [Package: UInt32] = [:]
        var versionsB: [Package: UInt32] = [:]
        var rows: [Package: [Row]] = [:]
        var counts: [Change: Int] = [:]

        func matching(_ query: String, showSame: Bool) -> [Package: [Row]] {
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if showSame && text.isEmpty { return rows }
            var visible = [Package: [Row]]()
            for group in groups {
                for row in rows[group] ?? [] {
                    if Task.isCancelled { return [:] }
                    guard showSame || row.change != .identical else { continue }
                    if text.isEmpty || row.path.localizedCaseInsensitiveContains(text) {
                        visible[group, default: []].append(row)
                    }
                }
            }
            return visible
        }
    }
    private struct Index {
        let revision: FileRevision
        var versions: [Package: UInt32] = [:]
        var files: [Key: File] = [:]
        var keys: [Key] = []
    }

    private static func index(_ entry: LibraryEntry, deep: Bool, start: Double, context: JobContext) throws -> Index {
        try context.report(start, .verbatim(entry.name))
        try ArchiveContentJournal.requireNoPendingChanges(at: entry.url)
        let archive = try NUPArchive(url: entry.url, context: context, recoverPendingMetadata: false, validation: .browsing)
        let limit = L10n.text("Für den Dateivergleich ist das Inhaltsverzeichnis zu groß.")
        try require(archive.files.count <= 400_000 && archive.packages.count <= 20_000, limit)
        var result = Index(revision: archive.revision)
        var owner: [Int: Package] = [:]
        var seen: [UInt8: [UInt64: Int]] = [:]
        for p in archive.packages.sorted(by: { a, b in a.version == b.version ? a.id < b.id : a.version > b.version }) {
            let key = Package(kind: p.kind, titleID: p.titleID, occurrence: seen[p.kind]?[p.titleID] ?? 0)
            seen[p.kind, default: [:]][p.titleID, default: 0] += 1
            result.versions[key] = p.version
            owner[p.id] = key
        }
        var remaining = 64 << 20
        for (i, file) in archive.files.enumerated() {
            try context.check()
            let node = archive.directories.count + i
            guard let p = archive.packageForNode(node), let package = owner[p],
                  let parent = archive.fileLocation(node: node, package: p)?.path else {
                throw NUPError(L10n.text("Paketwurzel außerhalb der Verzeichnistabelle."))
            }
            let path = (parent == "/" ? "" : parent) + "/" + file.name
            remaining -= path.utf8.count
            try require(remaining >= 0, limit)
            let key = Key(package: package, bytes: Data(path.utf8))
            result.keys.append(key)
            result.files[key] = File(size: file.size, codec: file.codec, hash: file.hash)
        }
        if deep {
            try LibraryDuplicateCheck.verifyPayload(archive, context: context) { fraction in
                try context.report(start + 0.45 * fraction, .localized("Prüfe \(entry.name)"))
            }
        }
        try archive.revision.requireCurrent(at: entry.url)
        return result
    }

    static func compare(_ entries: [LibraryEntry], deep: Bool, context: JobContext) throws -> Report {
        try context.check()
        guard entries.count == 2, entries[0].url != entries[1].url, !entries.contains(where: \.isOffline) else {
            throw NUPError(L10n.text("Wähle zwei verfügbare NUP-Dateien aus."))
        }
        let a = try autoreleasepool { try index(entries[0], deep: deep, start: 0, context: context) }
        let b = try autoreleasepool { try index(entries[1], deep: deep, start: 0.45, context: context) }
        var report = Report(left: entries[0].url, right: entries[1].url, verified: deep)
        report.versionsA = a.versions
        report.versionsB = b.versions
        report.groups = Set(a.versions.keys).union(b.versions.keys).sorted {
            ($0.kind, $0.titleID, $0.occurrence) < ($1.kind, $1.titleID, $1.occurrence)
        }
        func add(_ id: Key) throws {
            try context.check()
            let row = Row(id: id, before: a.files[id], after: b.files[id])
            report.rows[id.package, default: []].append(row)
            report.counts[row.change, default: 0] += 1
        }
        for id in a.keys { try add(id) }
        for id in b.keys where a.files[id] == nil { try add(id) }
        _ = try a.revision.revalidated(at: report.left, context: context, verifyPayload: deep)
        _ = try b.revision.revalidated(at: report.right, context: context, verifyPayload: deep)
        try context.check()
        return report
    }
}
