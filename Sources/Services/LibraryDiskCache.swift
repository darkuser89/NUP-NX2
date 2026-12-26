import Foundation
import ImageIO
import SQLite3

/// Used exclusively by the serial LibraryMetadataLoader. The cache is disposable:
/// failed reads and writes never prevent opening the original.
final class LibraryDiskCache {
    static let disabledKey = "libraryCacheDisabled"
    private static let limit = 256 * 1024
    private let url: URL
    private var db: OpaquePointer?
    private let defaults: UserDefaults

    init(url: URL = URL.cachesDirectory.appending(path: "de.local.nupstudio/Library-v1.sqlite"),
         defaults: UserDefaults = .standard) {
        self.url = url
        self.defaults = defaults
    }

    deinit { sqlite3_close(db) }

    private struct Record: Codable {
        let revision: FileRevision
        let title: String?
        let titleID: UInt64?
        let version: String?
        let dlcs: Int
        let compression: ArchiveCompressionSummary
        let header: Data
        let thumbnail: Data?
    }

    private func open() -> OpaquePointer? {
        guard !defaults.bool(forKey: Self.disabledKey) else { return nil }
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
        let sql = """
        PRAGMA page_size=4096;
        PRAGMA max_page_count=16384;
        PRAGMA cache_size=-2048;
        PRAGMA trusted_schema=OFF;
        CREATE TABLE IF NOT EXISTS items(path TEXT UNIQUE NOT NULL, payload BLOB NOT NULL);
        """
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(connection)
            return nil
        }
        sqlite3_limit(connection, SQLITE_LIMIT_LENGTH, Int32(Self.limit * 2))
        db = connection
        return connection
    }

    func lookup(_ file: URL) -> LibraryMetadataResult? {
        guard let db = open() else { return nil }
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, "SELECT payload FROM items WHERE path = ?", -1, &query, nil) == SQLITE_OK,
              sqlite3_bind_text(query, 1, file.path, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
              sqlite3_step(query) == SQLITE_ROW else { return nil }
        let size = Int(sqlite3_column_bytes(query, 0))
        guard (1...Self.limit).contains(size), let bytes = sqlite3_column_blob(query, 0),
              let record = try? PropertyListDecoder().decode(Record.self, from: Data(bytes: bytes, count: size)),
              record.header.count == 128, record.compression.validForLibrary, record.dlcs >= 0,
              let current = try? FileRevision(at: file), current == record.revision else { return nil }
        if let image = record.thumbnail {
            guard let size = LibraryMetadataReader.imageSize(image), size.width <= 128, size.height <= 128 else { return nil }
        }
        var item = LibraryItemMetadata(title: record.title, hasCover: record.thumbnail != nil)
        item.titleID = record.titleID
        item.displayVersion = record.version
        item.dlcCount = record.dlcs
        item.revision = current
        item.compression = record.compression
        item.archiveHeader = record.header
        return LibraryMetadataResult(item: item, thumbnail: record.thumbnail)
    }

    func store(_ result: LibraryMetadataResult, at file: URL) {
        let item = result.item
        guard item.notice == nil, let revision = item.revision, let header = item.archiveHeader,
              header.count == 128, let compression = item.compression,
              item.hasCover == (result.thumbnail != nil), let db = open() else { return }
        let record = Record(revision: revision, title: item.title, titleID: item.titleID,
                            version: item.displayVersion, dlcs: item.dlcCount, compression: compression,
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

    func clear() throws {
        sqlite3_close(db)
        db = nil
        for suffix in ["", "-journal", "-wal", "-shm"] {
            let path = url.path + suffix
            if unlink(path) != 0 && errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }
}
