import CryptoKit
import Foundation

/// A snapshot of the already loaded catalog. No file access on the UI thread.
struct LibraryInsights: Sendable {
    struct Version: Identifiable, Sendable {
        let entry: LibraryEntry
        let item: LibraryItemMetadata
        var id: URL { entry.url }
    }

    struct Game: Identifiable, Sendable {
        let id: UInt64
        let versions: [Version]
        var title: String { versions.lazy.compactMap { $0.item.title }.first ?? String(format: "%016llX", id) }
    }

    let count: Int
    private(set) var gameCount = 0
    private(set) var dlcs = 0
    private(set) var missingID = 0
    private(set) var totalBytes: Int64? = 0
    private(set) var comparable = 0
    private(set) var unpackedBytes: Int64? = 0
    private var comparableBytes: Int64? = 0
    private(set) var comparisons: [Game] = []
    private(set) var largest: [LibraryEntry] = []
    private(set) var conditions: [LibraryCondition: Int] = [:]
    private(set) var repeatedIDs = 0

    var savedBytes: Int64? {
        guard comparable > 0, let unpackedBytes, let comparableBytes else { return nil }
        return unpackedBytes - comparableBytes
    }

    private static func adding(_ bytes: Int64?, to total: Int64?) -> Int64? {
        guard let bytes, let total, bytes >= 0, bytes <= Int64.max - total else { return nil }
        return total + bytes
    }

    init(entries: [LibraryEntry], metadata: [URL: LibraryItemMetadata], checks: LibraryCheckIndex? = nil,
         overview: Bool = false) {
        count = entries.count
        largest = overview ? [] : entries.filter { ($0.size ?? 0) > 0 }.sorted {
            let a = $0.size ?? 0, b = $1.size ?? 0
            return a == b ? $0.url.path < $1.url.path : a > b
        }
        var titles: [UInt64: [Version]] = [:]
        var games = Set<UInt64>()
        var seen = [UInt64: Int]()
        for entry in entries {
            let item = metadata[entry.url]
            if overview, let id = item?.titleID, id != 0 {
                seen[id, default: 0] += 1
                if seen[id] == 2 { repeatedIDs += 1 }
            }
            if let checks {
                for condition in LibraryCondition.allCases where !condition.needsHistory {
                    if condition.matches(entry, item: item, checks: checks) { conditions[condition, default: 0] += 1 }
                }
                if let status = checks.status(entry, item) { conditions[status, default: 0] += 1 }
            }
            let size = item?.revision?.size ?? entry.size
            totalBytes = Self.adding(size, to: totalBytes)
            guard let item, item.notice == nil else { continue }
            if let size, size >= 0, let unpacked = item.compression?.unpackedBytes {
                comparable += 1
                comparableBytes = Self.adding(size, to: comparableBytes)
                // The parser saturates the logical size at Int64.max.
                unpackedBytes = Self.adding(unpacked == .max ? nil : unpacked, to: unpackedBytes)
            }
            dlcs += item.dlcCount
            guard item.includesGame else { continue }
            guard let id = item.titleID, id != 0 else { missingID += 1; continue }
            if overview { games.insert(id) }
            else { titles[id, default: []].append(Version(entry: entry, item: item)) }
        }
        if overview { gameCount = games.count; return }
        gameCount = titles.count
        for (id, versions) in titles where versions.count > 1 {
            // Use one ordering for the whole group even when a dump lacks an internal version.
            let byInternal = versions.allSatisfy { ($0.item.internalVersion ?? 0) > 0 }
            let ordered = versions.sorted { a, b in
                let va = a.item.internalVersion ?? 0, vb = b.item.internalVersion ?? 0
                if byInternal && va != vb { return va > vb }
                let nameA = a.item.displayVersion ?? "", nameB = b.item.displayVersion ?? ""
                let order = nameA.compare(nameB, options: [.numeric, .caseInsensitive])
                if order != .orderedSame { return order == .orderedDescending }
                if va != vb { return va > vb }
                return a.id.path < b.id.path
            }
            comparisons.append(Game(id: id, versions: ordered))
        }
        comparisons.sort {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

/// Find matching logical file trees first. Only candidate matches require
/// reading and hashing actual payloads. Never recover journals or modify NUPs.
enum LibraryDuplicateCheck {
    struct Failure: Identifiable, Sendable {
        let id: URL
        let message: String
    }

    struct Group: Identifiable, Sendable {
        let id: Data
        let entries: [LibraryEntry]
    }

    struct Report: Sendable {
        var groups: [Group] = []
        var failures: [Failure] = []
        var verified = 0

        var message: AppMessage {
            .localized("Gleiche Inhalte · Gruppen \(String(groups.count)) · Geprüfte NUPs \(String(verified)) · Fehler \(String(failures.count))")
        }
    }

    private struct Candidate {
        let entry: LibraryEntry
        let revision: FileRevision
        let bytes: Double
    }

    // validateGraph guarantees sorted UTF-8 children, strict node ownership and
    // bounded depth. Encode kind, structure and length-delimited names so file
    // boundaries, empty directories and package membership remain significant.
    // Ignore mutable metadata, package order, container offsets and codecs.
    private static func manifest(_ archive: NUPArchive, context: JobContext) throws -> Data {
        guard archive.files.contains(where: { $0.size > 0 }) else {
            throw NUPError(L10n.text("Keine Dateidaten"))
        }
        var packages: [Data] = []
        var hash = SHA256()
        func visit(_ node: Int, root: Bool = false) throws {
            try context.check()
            let isDirectory = node < archive.directories.count
            let name = root ? "" : (isDirectory ? archive.directories[node].name : archive.files[node - archive.directories.count].name)
            var record = Data([isDirectory ? 1 : 2])
            record.appendLE(UInt64(name.utf8.count), width: 8)
            record.append(contentsOf: name.utf8)
            if isDirectory {
                let children = archive.directories[node].children
                record.appendLE(UInt64(children.count), width: 8)
                hash.update(data: record)
                for child in children { try visit(child) }
            } else {
                let file = archive.files[node - archive.directories.count]
                record.appendLE(file.size, width: 8)
                record.append(file.hash)
                hash.update(data: record)
            }
        }
        for package in archive.packages {
            hash = SHA256()
            hash.update(data: Data([package.kind]))
            try visit(package.root, root: true)
            packages.append(Data(hash.finalize()))
        }
        hash = SHA256()
        for digest in packages.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            hash.update(data: digest)
        }
        return Data(hash.finalize())
    }

    private static func read(_ url: URL, context: JobContext) throws -> NUPArchive {
        try ArchiveContentJournal.requireNoPendingChanges(at: url)
        let archive = try NUPArchive(url: url, context: context, recoverPendingMetadata: false, validation: .browsing)
        try archive.revision.requireCurrent(at: url)
        return archive
    }

    private static func verify(_ candidate: Candidate, key: Data, context: JobContext,
                               completed: Double, total: Double) throws {
        let url = candidate.entry.url
        let archive = try read(url, context: context)
        try require(try (archive.revision == candidate.revision || archive.revision.matchesSMBArchive(candidate.revision))
                    && manifest(archive, context: context) == key,
                    L10n.text("Die NUP wurde während der Prüfung verändert. Bitte erneut prüfen."))
        try verifyPayload(archive, context: context) { fraction in
            let progress = completed + fraction * candidate.bytes
            try context.report(0.1 + 0.9 * progress / total, .localized("Prüfe \(candidate.entry.name)"))
        }
    }

    static func verifyPayload(_ archive: NUPArchive, context: JobContext,
                              progress: (Double) throws -> Void) throws {
        let url = archive.url
        let input = try regularFile(url)
        defer { try? input.close() }
        try require(try FileRevision(handle: input) == archive.revision,
                    L10n.text("Die NUP wurde während der Prüfung verändert. Bitte erneut prüfen."))
        // validateRegions requires shared offsets to agree on hash, size and codec.
        var verifiedOffsets = Set<UInt64>()
        var processed = 0.0
        var work = 0.0
        for file in archive.files {
            try context.check()
            if file.size > 0 && verifiedOffsets.insert(file.offset).inserted { work += Double(file.size) }
        }
        verifiedOffsets.removeAll(keepingCapacity: true)
        context.meter?.begin(bytes: work, verification: false, followingBytes: nil, spaceNotice: nil)
        for file in archive.files {
            try context.check()
            if file.size > 0 && !verifiedOffsets.insert(file.offset).inserted { continue }
            try StreamCodec.consume(file, input: input, context: context) { data in
                processed += Double(data.count)
                context.meter?.record(data.count)
                try progress(processed / max(1, work))
            }
        }
        try require(try FileRevision(handle: input) == archive.revision,
                    L10n.text("Die NUP wurde während der Prüfung verändert. Bitte erneut prüfen."))
        try archive.revision.requireCurrent(at: url)
    }

    static func scan(_ entries: [LibraryEntry], context: JobContext) throws -> Report {
        try context.check()
        var seen = Set<URL>()
        var report = Report()
        var candidates: [Data: [Candidate]] = [:]
        var keys: [Data] = []
        for (index, entry) in entries.enumerated() where !entry.isOffline && seen.insert(entry.url).inserted {
            try context.report(0.1 * Double(index) / Double(entries.count),
                               .localized("Vergleiche Dateibäume · \(entry.name)"))
            do {
                let (key, candidate) = try autoreleasepool {
                    let archive = try read(entry.url, context: context)
                    return (try manifest(archive, context: context), Candidate(entry: entry, revision: archive.revision,
                                bytes: Double(archive.compression.unpackedBytes)))
                }
                if candidates[key] == nil { keys.append(key) }
                candidates[key, default: []].append(candidate)
            } catch is CancellationError { throw CancellationError() }
            catch { report.failures.append(Failure(id: entry.url, message: error.localizedDescription)) }
        }
        let matches = keys.filter { (candidates[$0]?.count ?? 0) > 1 }
        let total = matches.reduce(0.0) { count, key in
            (candidates[key] ?? []).reduce(count) { $0 + $1.bytes }
        }
        var completed = 0.0
        for key in matches {
            var verified: [Candidate] = []
            for candidate in candidates[key] ?? [] {
                try context.check()
                do {
                    try autoreleasepool {
                        try verify(candidate, key: key, context: context, completed: completed, total: total)
                    }
                    verified.append(candidate)
                } catch is CancellationError { throw CancellationError() }
                catch { report.failures.append(Failure(id: candidate.entry.url, message: error.localizedDescription)) }
                completed += candidate.bytes
            }
            // A different process may have replaced a file while the rest of
            // this group was being verified, especially on a NAS.
            var current: [LibraryEntry] = []
            for candidate in verified {
                try context.check()
                do {
                    try candidate.revision.requireCurrent(at: candidate.entry.url)
                    current.append(candidate.entry)
                } catch { report.failures.append(Failure(id: candidate.entry.url, message: error.localizedDescription)) }
            }
            report.verified += current.count
            if current.count > 1 { report.groups.append(Group(id: key, entries: current)) }
        }
        try context.report(1, report.message)
        return report
    }
}
