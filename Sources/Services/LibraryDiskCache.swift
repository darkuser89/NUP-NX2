import Foundation
import ImageIO
import SQLite3

/// Each worker owns a separate connection. The cache is disposable:
/// failed reads and writes never prevent opening the original.
final class LibraryDiskCache {
    static let disabledKey = "libraryCacheDisabled"
    private static let standardURL = URL.cachesDirectory.appending(path: "de.local.nupstudio/Library-v1.sqlite")

    /// Pass only configuration between actors. UserDefaults is thread-safe;
    /// each worker owns its own SQLite connection. Isolated settings suites
    /// must explicitly supply their database to avoid touching the user's.
    struct Location: @unchecked Sendable {
        let defaults: UserDefaults
        let url: URL?
        var shared: Bool { url == nil && defaults === UserDefaults.standard }

        func connect() -> LibraryDiskCache {
            LibraryDiskCache(url: url ?? (shared ? LibraryDiskCache.standardURL : nil), defaults: defaults)
        }
    }
    private static let limit = 256 * 1024
    private let url: URL?
    private var db: OpaquePointer?
    private let defaults: UserDefaults

    init(url: URL? = LibraryDiskCache.standardURL,
         defaults: UserDefaults = .standard) {
        self.url = url
        self.defaults = defaults
    }

    deinit { sqlite3_close(db) }

    private struct Record: Codable {
        let revision: FileRevision
        let supportsSMBRecheck: Bool?
        let title: String?
        let titleID: UInt64?
        let version: String?
        let internalVersion: UInt32?
        let includesGame: Bool
        let hasPublisher: Bool
        let publisher: String?
        let packages: [LibraryPackageSummary]?
        let hasDisplayVersion: Bool
        let dlcs: Int
        let compression: ArchiveCompressionSummary
        let header: Data
        let thumbnail: Data?
    }

    private func open() -> OpaquePointer? {
        guard let url, !defaults.bool(forKey: Self.disabledKey) else { return nil }
        if let db { return db }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        } catch { return nil }
        // SQLite NOFOLLOW rejects /var -> /private/var. Foundation can
        // shorten it back to /var, so use the physical parent path only.
        guard let parent = realpath(url.deletingLastPathComponent().path, nil) else { return nil }
        defer { free(parent) }
        let path = String(cString: parent) + "/" + url.lastPathComponent
        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        let result = sqlite3_open_v2(path, &connection, flags, nil)
        guard result == SQLITE_OK, let connection else { sqlite3_close(connection); return nil }
        sqlite3_busy_timeout(connection, 250)
        let sql = """
        PRAGMA page_size=4096;
        PRAGMA max_page_count=16384;
        PRAGMA cache_size=-2048;
        PRAGMA trusted_schema=OFF;
        CREATE TABLE IF NOT EXISTS items(path TEXT UNIQUE NOT NULL, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS inventory(
            root TEXT NOT NULL, name TEXT NOT NULL, bytes INTEGER, modified REAL, added REAL,
            PRIMARY KEY(root,name)) WITHOUT ROWID;
        """
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(connection)
            return nil
        }
        // Existing paths have no reliable first-seen date. Leave them NULL.
        if sqlite3_table_column_metadata(connection, nil, "inventory", "added", nil, nil, nil, nil, nil) != SQLITE_OK {
            sqlite3_exec(connection, "ALTER TABLE inventory ADD COLUMN added REAL", nil, nil, nil)
        }
        sqlite3_limit(connection, SQLITE_LIMIT_LENGTH, Int32(Self.limit * 2))
        db = connection
        return connection
    }

    /// Copy the row and release SQLite's read lock before checking the file.
    /// A blocked SMB stat must not stall another library's local cache writes.
    private func payload(_ file: URL) -> Data? {
        guard let db = open() else { return nil }
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, "SELECT payload FROM items WHERE path = ?", -1, &query, nil) == SQLITE_OK,
              sqlite3_bind_text(query, 1, file.path, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
              sqlite3_step(query) == SQLITE_ROW else { return nil }
        let size = Int(sqlite3_column_bytes(query, 0))
        guard (1...Self.limit).contains(size), let bytes = sqlite3_column_blob(query, 0) else { return nil }
        return Data(bytes: bytes, count: size)
    }

    // A second reader can already have replaced this row during the stat.
    // Invalidate only the stale value, never the inventory or first-seen date.
    private func discard(_ bytes: Data, at file: URL) {
        guard let db = open() else { return }
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_prepare_v2(db, "DELETE FROM items WHERE path=? AND payload=?", -1, &query, nil) == SQLITE_OK,
              sqlite3_bind_text(query, 1, file.path, -1, copy) == SQLITE_OK else { return }
        bytes.withUnsafeBytes {
            if sqlite3_bind_blob(query, 2, $0.baseAddress, Int32($0.count), copy) == SQLITE_OK {
                _ = sqlite3_step(query)
            }
        }
    }

    func lookup(_ file: URL, offlineEntry: LibraryEntry? = nil) -> LibraryMetadataResult? {
        guard let bytes = payload(file),
              let record = try? PropertyListDecoder().decode(Record.self, from: bytes),
              record.header.count == 128, record.compression.validForLibrary, (0...4_194_304).contains(record.dlcs) else { return nil }
        if let entry = offlineEntry {
            // The directory listing may be newer than the last successful read.
            // Never stat an offline file. Allow for SQLite/Date round-off.
            let modified = Double(record.revision.modifiedSeconds) + Double(record.revision.modifiedNanoseconds) / 1e9
            guard entry.isOffline, entry.url == file, entry.size == record.revision.size,
                  let date = entry.modified, abs(date.timeIntervalSince1970 - modified) < 0.000_001 else { return nil }
        } else {
            guard let current = try? FileRevision(at: file) else { return nil }
            // Pre-68 network rows lack the metadata proof. Rebuild them on
            // their next online read, keeping the offline cache available.
            if record.supportsSMBRecheck != true,
               (try? file.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false { return nil }
            guard current == record.revision else {
                // Even a same-size replacement can preserve the original timestamp.
                discard(bytes, at: file)
                return nil
            }
        }
        if let image = record.thumbnail {
            guard let size = LibraryMetadataReader.imageSize(image), size.width <= 128, size.height <= 128 else { return nil }
        }
        var item = LibraryItemMetadata(title: record.title, hasCover: record.thumbnail != nil)
        item.titleID = record.titleID
        item.displayVersion = record.version
        item.internalVersion = record.internalVersion
        item.includesGame = record.includesGame
        item.hasPublisher = record.hasPublisher
        item.publisher = record.publisher
        if let packages = record.packages {
            guard packages.count <= LibraryPackageSummary.limit,
                  packages.allSatisfy({ $0.kind < 5 }) else { return nil }
            item.packages = packages
        }
        item.hasDisplayVersion = record.hasDisplayVersion
        item.dlcCount = record.dlcs
        item.revision = offlineEntry == nil ? record.revision : nil
        item.compression = record.compression
        item.archiveHeader = offlineEntry == nil ? record.header : nil
        return LibraryMetadataResult(item: item, thumbnail: record.thumbnail)
    }

    func store(_ result: LibraryMetadataResult, at file: URL) {
        let item = result.item
        guard item.notice == nil, let revision = item.revision, let header = item.archiveHeader,
              header.count == 128, let compression = item.compression,
              item.hasCover == (result.thumbnail != nil), let db = open() else { return }
        let record = Record(revision: revision, supportsSMBRecheck: true, title: item.title, titleID: item.titleID,
                            version: item.displayVersion, internalVersion: item.internalVersion,
                            includesGame: item.includesGame, hasPublisher: item.hasPublisher,
                            publisher: item.publisher, packages: item.packages,
                            hasDisplayVersion: item.hasDisplayVersion, dlcs: item.dlcCount, compression: compression,
                            header: header, thumbnail: result.thumbnail)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(record), data.count <= Self.limit else { return }
        func insert() -> Int32 {
            var query: OpaquePointer?
            defer { sqlite3_finalize(query) }
            let sql = "INSERT OR REPLACE INTO items(path,payload) VALUES(?,?)"
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK,
                  sqlite3_bind_text(query, 1, file.path, -1, copy) == SQLITE_OK else { return SQLITE_ERROR }
            return data.withUnsafeBytes { buffer in
                guard sqlite3_bind_blob(query, 2, buffer.baseAddress, Int32(buffer.count), copy) == SQLITE_OK
                else { return SQLITE_ERROR }
                return sqlite3_step(query)
            }
        }
        // Reuse pages rather than vacuuming on each scan. Hits perform no writes.
        if insert() == SQLITE_FULL {
            let evict = "DELETE FROM items WHERE rowid IN (SELECT rowid FROM items ORDER BY rowid LIMIT 128)"
            if sqlite3_exec(db, evict, nil, nil, nil) == SQLITE_OK { _ = insert() }
        }
    }

    /// Membership belongs to the last successful listing, not to the
    /// thumbnail eviction order. A missing mount must never erase that listing.
    func inventory(_ root: URL) -> [LibraryEntry] {
        guard let db = open() else { return [] }
        let sql = "SELECT name,bytes,modified FROM inventory WHERE root=?"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              sqlite3_bind_text(statement, 1, root.path, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
        else { return [] }
        var entries = [LibraryEntry]()
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let raw = sqlite3_column_text(statement, 0) else { continue }
            let name = String(cString: raw)
            guard name.lowercased().hasSuffix(".nup"), !name.hasPrefix("/"),
                  !name.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
                      $0.isEmpty || $0 == "." || $0 == ".."
                  }) else { continue }
            let file = root.appendingPathComponent(name, isDirectory: false)
            let size = sqlite3_column_type(statement, 1) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, 1)
            let modified = sqlite3_column_type(statement, 2) == SQLITE_NULL ? nil :
                Date(timeIntervalSince1970: sqlite3_column_double(statement, 2))
            entries.append(.init(url: file, relativePath: name, size: size, modified: modified,
                                 searchKey: LibrarySnapshot.searchKey(name), isOffline: true))
        }
        return entries
    }

    /// Load dates only for a visible column or an active sort. No stat calls,
    /// including for saved paths on disconnected volumes.
    func firstSeen(in snapshot: LibrarySnapshot) -> [URL: Date] {
        guard let db = open() else { return [:] }
        let sql = "SELECT name,added FROM inventory WHERE root=? AND added IS NOT NULL"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [:] }
        let paths = Set(snapshot.entries.map(\.url))
        var result = [URL: Date]()
        for root in snapshot.folders {
            sqlite3_reset(statement)
            guard sqlite3_bind_text(statement, 1, root.path, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
            else { continue }
            while sqlite3_step(statement) == SQLITE_ROW {
                if Task.isCancelled { return [:] }
                guard let raw = sqlite3_column_text(statement, 0) else { continue }
                let seconds = sqlite3_column_double(statement, 1)
                guard seconds.isFinite, (0...253402300799).contains(seconds) else { continue }
                let url = root.appendingPathComponent(String(cString: raw), isDirectory: false)
                guard paths.contains(url) else { continue }
                let date = Date(timeIntervalSince1970: seconds)
                result[url] = min(result[url] ?? date, date)
            }
        }
        return result
    }

    func remember(_ snapshot: LibrarySnapshot, now: Date = Date()) {
        guard let db = open() else { return }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let create = "CREATE TEMP TABLE IF NOT EXISTS scanned(name TEXT PRIMARY KEY, bytes INTEGER, modified REAL) WITHOUT ROWID"
        guard sqlite3_exec(db, create, nil, nil, nil) == SQLITE_OK else { return }
        for root in snapshot.folders where !snapshot.offlineFolders.contains(root) {
            let complete = !snapshot.warnings.contains(where: { $0.hasPrefix(root.path + " · ") })
            var statement: OpaquePointer?
            guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return }
            var committed = false
            defer {
                sqlite3_finalize(statement)
                if !committed { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
            }
            let sql = "INSERT INTO scanned(name,bytes,modified) VALUES(?,?,?)"
            guard sqlite3_exec(db, "DELETE FROM scanned", nil, nil, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
            let depth = root.pathComponents.count
            for entry in snapshot.entries where !entry.isOffline && LibrarySnapshot.contains(entry.url, in: root) {
                let name = entry.url.pathComponents.dropFirst(depth).joined(separator: "/")
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                guard sqlite3_bind_text(statement, 1, name, -1, copy) == SQLITE_OK else { return }
                if let size = entry.size { sqlite3_bind_int64(statement, 2, size) }
                if let date = entry.modified { sqlite3_bind_double(statement, 3, date.timeIntervalSince1970) }
                guard sqlite3_step(statement) == SQLITE_DONE else { return }
            }
            sqlite3_finalize(statement)
            statement = nil
            // Preserve dates and avoid rewriting all unchanged persistent rows.
            if complete {
                let prune = "DELETE FROM inventory WHERE root=? AND name NOT IN (SELECT name FROM scanned)"
                guard sqlite3_prepare_v2(db, prune, -1, &statement, nil) == SQLITE_OK,
                      sqlite3_bind_text(statement, 1, root.path, -1, copy) == SQLITE_OK,
                      sqlite3_step(statement) == SQLITE_DONE else { return }
                sqlite3_finalize(statement)
                statement = nil
            }
            let merge = """
            INSERT INTO inventory(root,name,bytes,modified,added)
            SELECT ?,name,bytes,modified,? FROM scanned WHERE true
            ON CONFLICT(root,name) DO UPDATE SET bytes=excluded.bytes, modified=excluded.modified
            WHERE inventory.bytes IS NOT excluded.bytes OR inventory.modified IS NOT excluded.modified
            """
            guard sqlite3_prepare_v2(db, merge, -1, &statement, nil) == SQLITE_OK,
                  sqlite3_bind_text(statement, 1, root.path, -1, copy) == SQLITE_OK,
                  sqlite3_bind_double(statement, 2, now.timeIntervalSince1970) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_DONE,
                  sqlite3_exec(db, "DELETE FROM scanned", nil, nil, nil) == SQLITE_OK else { return }
            committed = sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK
            if !committed { return }
        }
    }

    func clear() throws {
        guard let url else { return }
        sqlite3_close(db)
        db = nil
        for suffix in ["", "-journal", "-wal", "-shm"] {
            let path = url.path + suffix
            if unlink(path) != 0 && errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }
}
