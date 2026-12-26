import XCTest
@testable import NUPStudio

final class LibraryToolsTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let suite = "NUPNames-" + UUID().uuidString
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: directory)
    }

    private func make(_ name: String = "before.nup", title: String = "Testspiel") throws -> URL {
        let source = directory.appendingPathComponent("Dump")
        let romfs = source.appendingPathComponent("romfs")
        try FileManager.default.createDirectory(at: romfs, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 4096).write(to: romfs.appendingPathComponent("file.bin"))
        let url = directory.appendingPathComponent(name)
        let options = PackOptions(titleID: "0400123456789000", name: title, publisher: "Studio",
                                  displayVersion: "1.2.3", codec: .raw)
        try NUPWriter.pack(source: source, destination: url, options: options, context: JobContext())
        return url
    }

    func testCacheSurvivesReopeningAndRejectsReplacedFileOfSameLength() throws {
        let source = try make()
        let db = directory.appendingPathComponent("cache.sqlite")
        var result = try LibraryMetadataReader.read(source, context: JobContext())
        result.item.titleID = UInt64.max
        LibraryDiskCache(url: db, defaults: defaults).store(result, at: source)
        let cache = LibraryDiskCache(url: db, defaults: defaults)
        let item = try XCTUnwrap(cache.lookup(source)?.item)
        XCTAssertEqual(item.title, "Testspiel")
        XCTAssertEqual(item.titleID, UInt64.max)
        XCTAssertEqual(item.displayVersion, "1.2.3")
        XCTAssertEqual(item.compression?.filenameCodec, "RAW")
        XCTAssertEqual(item.archiveHeader, result.item.archiveHeader)
        defaults.set(true, forKey: LibraryDiskCache.disabledKey)
        XCTAssertNil(cache.lookup(source))
        defaults.set(false, forKey: LibraryDiskCache.disabledKey)
        let bytes = try Data(contentsOf: source)
        try bytes.write(to: source, options: .atomic)
        XCTAssertNil(cache.lookup(source))
        try cache.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: db.path))
        XCTAssertNil(cache.lookup(source))
    }

    func testBrokenCacheDoesNotBlockReading() async throws {
        _ = try make()
        let db = directory.appendingPathComponent("cache.sqlite")
        try Data(repeating: 0xAF, count: 1024).write(to: db)
        let loader = LibraryMetadataLoader(cache: LibraryDiskCache(url: db, defaults: defaults))
        let entry = try XCTUnwrap(LibraryScanner.scan(directory).entries.first)
        let result = try await loader.read(entry, context: JobContext())
        XCTAssertEqual(result.item.title, "Testspiel")
        try await loader.clearCache()
    }

    func testTemplateSafetyAndOptionalFields() throws {
        let v = LibraryNaming.Values(title: "One: Two / {id}", id: "A1", version: "", dlcs: 4, codec: "ZSTD")
        XCTAssertEqual(try v.filename("{title} [{id}] [{version}] ({dlc})-{codec}.nup"), "One Two {id} [A1] (4)-ZSTD.nup")
        XCTAssertEqual(try v.filename(LibraryNaming.standard), "One Two {id} [A1]-ZSTD.nup")
        for bad in ["../{title}", "{invalid}", "{title}{x}", "{version}", "foo", "{id}" + String(repeating: "ß", count: 126)] {
            XCTAssertThrowsError(try v.filename(bad))
        }
    }

    func testOnlyNameChangesAndSnapshotTracksIt() throws {
        let source = try make()
        let data = try Data(contentsOf: source)
        let snapshot = try LibraryScanner.scan(directory)
        let plan = try LibraryNaming.prepare(snapshot.entries, catalog: snapshot, protected: [], context: JobContext())
        let rows = plan.rows(template: LibraryNaming.standard)
        let dest = try XCTUnwrap(rows.first?.destination)
        XCTAssertEqual(dest.lastPathComponent, "Testspiel [0400123456789000] [1.2.3]-RAW.nup")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
        let report = LibraryNaming.apply(rows, context: JobContext())
        XCTAssertEqual(report.changes.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: dest), data)
        let updated = snapshot.renaming(report.changes)
        XCTAssertEqual(updated.entries.first?.relativePath, dest.lastPathComponent)
        XCTAssertEqual(updated.entries.first?.url, dest)
    }

    func testConflictsReservationsAndLateDestination() throws {
        let a = try make(), b = try make("second.nup")
        let snapshot = try LibraryScanner.scan(directory)
        func rows(_ protected: Set<URL>) throws -> [LibraryNaming.Row] {
            try LibraryNaming.prepare(snapshot.entries, catalog: snapshot, protected: protected,
                                      context: JobContext()).rows(template: "{title}")
        }
        XCTAssertTrue(try rows([]).allSatisfy { $0.destination == nil })
        let candidates = try rows([b]).filter { $0.destination != nil }
        XCTAssertEqual(candidates.count, 1)
        let dest = try XCTUnwrap(candidates.first?.destination)
        try Data([42]).write(to: dest)
        XCTAssertTrue(LibraryNaming.apply(candidates, context: JobContext()).changes.isEmpty)
        XCTAssertEqual(try Data(contentsOf: dest), Data([42]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
    }

    func testChangedInputAndCancellationCannotRename() throws {
        let file = try make()
        let snapshot = try LibraryScanner.scan(directory)
        let rows = try LibraryNaming.prepare(snapshot.entries, catalog: snapshot, protected: [], context: JobContext())
            .rows(template: "{title}")
        let cancelled = JobContext()
        cancelled.cancel()
        XCTAssertTrue(LibraryNaming.apply(rows, context: cancelled).cancelled)
        try Data([123]).write(to: file, options: .atomic)
        XCTAssertTrue(LibraryNaming.apply(rows, context: JobContext()).changes.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), Data([123]))
    }

    func testDetailedPreviewOfRealWriterOutput() throws {
        let file = try make()
        var reader = CartridgeReader()
        let info = try XCTUnwrap(reader.preview(at: file))
        XCTAssertEqual(info.titleID, "0400123456789000")
        XCTAssertEqual(info.title, "Testspiel")
        XCTAssertEqual(info.version, "1.2.3")
        XCTAssertEqual(info.publisher, "Studio")
        XCTAssertEqual(info.compression, "RAW")
        XCTAssertLessThanOrEqual(reader.bytesRead, 5 << 20)
        XCTAssertLessThanOrEqual(reader.readCount, 40)
    }

    @MainActor func testWorkspaceUpdatesPathsAndOnlyAppliesIncludedRows() async throws {
        _ = try make("a.nup", title: "Alpha")
        _ = try make("b.nup", title: "Beta")
        let snapshot = try LibraryScanner.scan(directory)
        let first = snapshot.entries[0].url, second = snapshot.entries[1].url
        defaults.set([first.path, second.path], forKey: "recentNUPFiles")
        let store = WorkspaceStore(defaults: defaults)
        store.library = snapshot
        func waitUntilIdle() async throws {
            let end = Date().addingTimeInterval(5)
            while store.busy && end > Date() { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(store.busy)
        }
        store.prepareNames(snapshot.entries)
        try await waitUntilIdle()
        XCTAssertNotNil(store.namingPlan)
        XCTAssertFalse(store.canReceiveFiles)
        store.applyNames(template: "{title}", excluding: [second])
        try await waitUntilIdle()
        let report = try XCTUnwrap(store.namingReport)
        XCTAssertEqual(report.changes.count, 1)
        let target = try XCTUnwrap(report.changes[first])
        XCTAssertEqual(target.lastPathComponent, "Alpha.nup")
        XCTAssertEqual(store.recent, [target.path, second.path])
        XCTAssertEqual(defaults.string(forKey: LibraryNaming.templateKey), "{title}")
        XCTAssertEqual(Set(store.library?.entries.map(\.url) ?? []), [target, second])
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        store.libraryMetadata.cancel()
    }
}
