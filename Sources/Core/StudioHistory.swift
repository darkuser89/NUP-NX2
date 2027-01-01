import Foundation
import SQLite3

/// Local, bounded activity log. No open file handles or payloads are retained.
/// An unavailable log must never turn a committed edit into a failed operation.
struct StudioHistory: Sendable {
    static let shared = Self(file: URL.applicationSupportDirectory.appending(path: "de.local.nupstudio/History-v1.sqlite"))
    let file: URL
    var limit = 1000
    var budget = 128 << 20
    private static let maxSnapshot = 32 << 20

    struct Event: Identifiable, Codable, Sendable {
        enum Kind: String, Codable, Sendable {
            case job, conversion, metadata, cover, files, repair, restored, verified
        }
        var id = UUID()
        var date = Date()
        let kind: Kind
        var url: URL?
        var title = ""
        var detail = ""
        var outcome: JobOutcome = .success
        var seconds: Double?
        var bytes: Double?
        var hasSnapshot = false
        var restorable = false
        var rate: Double? {
            guard let seconds, seconds > 0, let bytes, bytes > 0 else { return nil }
            return bytes / seconds
        }
        var isJob: Bool { kind == .job || kind == .conversion }
    }

    private struct Snapshot: Codable {
        let revision: FileRevision
        let header: Data
        let digest: Data
        let metadata: [Int: [UInt16: Data]]

        static func fingerprint(_ archive: NUPArchive) -> Data {
            var hashes = Data()
            for package in archive.packages {
                var fields = Data()
                for (key, data) in package.metadata.sorted(by: { $0.key < $1.key }) {
                    fields.append(UInt8(truncatingIfNeeded: key))
                    fields.append(UInt8(truncatingIfNeeded: key >> 8))
                    fields.append(data.sha256)
                }
                hashes.append(fields.sha256)
            }
            return hashes.sha256
        }

        func matches(_ archive: NUPArchive) -> Bool {
            (archive.revision == revision || archive.revision.differsOnlyInChangeTime(from: revision) ||
                archive.revision.matchesSMBArchive(revision)) &&
            header == archive.header && digest == Self.fingerprint(archive)
        }
    }

    private func database<T>(_ operation: (OpaquePointer) throws -> T) throws -> T {
        let parent = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        // Foundation may shorten /private/var back to /var. NOFOLLOW must
        // see the physical parent while still rejecting a symlink at the leaf.
        guard let physical = realpath(parent.path, nil) else { throw failure }
        defer { free(physical) }
        let path = String(cString: physical) + "/" + file.lastPathComponent
        let result = sqlite3_open_v2(path, &handle, flags, nil)
        defer { sqlite3_close(handle) }
        guard result == SQLITE_OK, let db = handle else { throw failure }
        sqlite3_busy_timeout(db, 1800)
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, Int32(Self.maxSnapshot + (1 << 20)))
        try exec(db, """
            PRAGMA trusted_schema=OFF;
            PRAGMA secure_delete=ON;
            CREATE TABLE IF NOT EXISTS events (
                seq INTEGER PRIMARY KEY, id TEXT UNIQUE, record BLOB NOT NULL, snapshot BLOB
            );
            """)
        return try operation(db)
    }

    private var failure: NUPError { NUPError(L10n.text("Lokaler Verlauf ist nicht verfügbar.")) }

    private func exec(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure }
    }

    private func query(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var result: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &result, nil) == SQLITE_OK, let result else { throw failure }
        return result
    }

    func events() throws -> [Event] {
        try database { db in
            let q = try query(db, "SELECT record, snapshot IS NOT NULL FROM events ORDER BY seq DESC LIMIT \(limit)")
            defer { sqlite3_finalize(q) }
            var rows = [Event]()
            var changed = Set<URL>()
            while true {
                let step = sqlite3_step(q)
                if step == SQLITE_DONE { return rows }
                guard step == SQLITE_ROW, let blob = sqlite3_column_blob(q, 0) else { throw failure }
                let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(q, 0)))
                guard var event = try? PropertyListDecoder().decode(Event.self, from: data) else { continue }
                event.hasSnapshot = sqlite3_column_int(q, 1) == 1
                event.restorable = false
                if !event.isJob, event.kind != .verified, let url = event.url,
                   changed.insert(url).inserted, event.hasSnapshot { event.restorable = true }
                rows.append(event)
            }
        }
    }

    func clear() throws {
        try database { db in try exec(db, "DELETE FROM events; VACUUM;") }
    }

    @discardableResult
    func record(_ event: Event, snapshot: Data? = nil) -> Bool {
        do {
            var summary = event
            summary.title = String(event.title.prefix(512))
            summary.detail = String(event.detail.prefix(4096))
            let data = try PropertyListEncoder().encode(summary)
            try database { db in
                try exec(db, "BEGIN IMMEDIATE")
                let insert = try query(db, "INSERT INTO events (id,record,snapshot) VALUES (?,?,?)")
                defer { sqlite3_finalize(insert) }
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                guard sqlite3_bind_text(insert, 1, event.id.uuidString, -1, transient) == SQLITE_OK,
                      data.withUnsafeBytes({ sqlite3_bind_blob(insert, 2, $0.baseAddress, Int32($0.count), transient) }) == SQLITE_OK
                else { throw failure }
                if let snapshot, snapshot.count <= min(budget, Self.maxSnapshot) {
                    guard snapshot.withUnsafeBytes({ sqlite3_bind_blob(insert, 3, $0.baseAddress, Int32($0.count), transient) }) == SQLITE_OK
                    else { throw failure }
                }
                guard sqlite3_step(insert) == SQLITE_DONE else { throw failure }
                try exec(db, """
                    DELETE FROM events WHERE seq <= (SELECT seq FROM events ORDER BY seq DESC LIMIT 1 OFFSET \(limit));
                    UPDATE events SET snapshot=NULL WHERE seq IN (
                        SELECT seq FROM (SELECT seq, sum(length(snapshot)) OVER (ORDER BY seq DESC) AS used
                                         FROM events WHERE snapshot IS NOT NULL) WHERE used > \(budget)
                    );
                    COMMIT;
                    """)
            }
            return true
        } catch { return false }
    }

    private func snapshot(_ event: Event) throws -> Snapshot {
        try database { db in
            let q = try query(db, "SELECT record,snapshot FROM events WHERE id=?")
            defer { sqlite3_finalize(q) }
            guard sqlite3_bind_text(q, 1, event.id.uuidString, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
                  sqlite3_step(q) == SQLITE_ROW, let record = sqlite3_column_blob(q, 0),
                  let blob = sqlite3_column_blob(q, 1) else { throw failure }
            let row = try PropertyListDecoder().decode(Event.self, from: Data(bytes: record, count: Int(sqlite3_column_bytes(q, 0))))
            guard row.url == event.url, row.id == event.id, row.kind == event.kind else { throw failure }
            return try PropertyListDecoder().decode(Snapshot.self, from: Data(bytes: blob, count: Int(sqlite3_column_bytes(q, 1))))
        }
    }

    func previousCover(_ event: Event) -> Data? {
        guard let backup = try? snapshot(event) else { return nil }
        for (_, fields) in backup.metadata.sorted(by: { $0.key < $1.key }) {
            if let cover = fields[3], let thumbnail = LibraryMetadataReader.makeThumbnail(cover) { return thumbnail }
            if let localized = fields[10], let covers = try? MetadataCodec.localized(localized),
               let cover = covers.values.first, let thumbnail = LibraryMetadataReader.makeThumbnail(cover) { return thumbnail }
        }
        return nil
    }

    func edited(_ before: NUPArchive, _ after: NUPArchive, files: Bool, kind: Event.Kind? = nil, detail: String = "") {
        guard before.url == after.url, before.packages.count == after.packages.count else { return }
        var old = [Int: [UInt16: Data]]()
        var keys = Set<UInt16>()
        var size = 0
        for (index, pair) in zip(before.packages, after.packages).enumerated() {
            let a = pair.0.metadata, b = pair.1.metadata
            guard a != b else { continue }
            old[index] = a
            keys.formUnion(Set(a.keys).union(b.keys).filter { a[$0] != b[$0] })
            size += a.values.reduce(0) { $0 + $1.count }
        }
        guard files || !old.isEmpty else { return }
        let cover = keys.contains(3) || keys.contains(10)
        let fields = keys.sorted().map { key -> String in
            switch key {
            case 3: return L10n.text("Cover")
            case 4: return L10n.text("Angezeigte Version")
            case 5: return L10n.text("Spielname")
            case 6: return L10n.text("Publisher")
            case 9: return L10n.text("Sprachtitel")
            case 10: return L10n.text("Sprach-Cover")
            default: return "TLV \(key)"
            }
        }.joined(separator: ", ")
        let event = Event(kind: kind ?? (files ? .files : cover ? .cover : .metadata), url: after.url,
                          detail: [detail, fields].filter { !$0.isEmpty }.joined(separator: " · "))
        var data: Data?
        if !files, size <= min(budget, Self.maxSnapshot) {
            let backup = Snapshot(revision: after.revision, header: after.header,
                                  digest: Snapshot.fingerprint(after), metadata: old)
            data = try? PropertyListEncoder().encode(backup)
        }
        record(event, snapshot: data)
    }

    func restore(_ event: Event, current: NUPArchive, context: JobContext) throws -> NUPArchive {
        let stale = L10n.text("Die Datei oder ihr Verlauf hat sich geändert. Wiederherstellung abgelehnt.")
        try require(event.restorable && event.url == current.url && current.permitsEditing &&
                    !current.openedReadOnly && (try events().contains { $0.id == event.id && $0.restorable }), stale)
        let saved = try snapshot(event)
        try require(saved.matches(current) && !saved.metadata.isEmpty, stale)
        try ArchiveContentJournal.requireNoPendingChanges(at: current.url)
        let updated = try current.applyEdits(.init(metadata: saved.metadata), context: context, recordHistory: false) { revision in
            let fresh = try NUPArchive(url: current.url, context: context, recoverPendingMetadata: false)
            try require(revision == fresh.revision && saved.matches(fresh), stale)
            if current.revision == fresh.revision && saved.revision != revision && fresh.revision.matchesSMBArchive(saved.revision) {
                let verified = try saved.revision.revalidated(at: current.url, context: context)
                try require(verified == revision, stale)
            }
        }
        edited(current, updated, files: false, kind: .restored)
        return updated
    }
}
