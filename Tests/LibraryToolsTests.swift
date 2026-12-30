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
        var offline = LibraryEntry(url: source, relativePath: source.lastPathComponent,
                                   revision: try FileRevision(at: source))
        offline.isOffline = true
        XCTAssertEqual(cache.lookup(source, offlineEntry: offline)?.item.title, "Testspiel")
        try bytes.write(to: source, options: .atomic)
        XCTAssertNil(cache.lookup(source))
        XCTAssertNil(cache.lookup(source, offlineEntry: offline))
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

extension LibraryToolsTests {
    func testRenameReservationProtectsLateAndReplacedTargets() throws {
        let source = try make(), content = try Data(contentsOf: source)
        let target = directory.appendingPathComponent("reserved.nup")
        let other = Data("other file".utf8)
        try other.write(to: target)
        XCTAssertThrowsError(try LibraryNaming.renameWithReservation(source, to: target, folder: false) {
            XCTFail("Must not claim an existing name")
        })
        XCTAssertEqual(try Data(contentsOf: target), other)
        try FileManager.default.removeItem(at: target)
        XCTAssertThrowsError(try LibraryNaming.renameWithReservation(source, to: target, folder: false) {
            throw CancellationError()
        })
        XCTAssertFalse(try destinationExists(target))
        XCTAssertThrowsError(try LibraryNaming.renameWithReservation(source, to: target, folder: false) {
            try other.write(to: target, options: .atomic)
        })
        XCTAssertEqual(try Data(contentsOf: target), other)
        XCTAssertEqual(try Data(contentsOf: source), content)
        try FileManager.default.removeItem(at: target)
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: directory.appendingPathComponent("missing"))
        XCTAssertThrowsError(try LibraryNaming.renameWithReservation(source, to: target, folder: false) {})
        XCTAssertTrue(try destinationExists(target))
        XCTAssertEqual(try Data(contentsOf: source), content)
    }

    func testFolderReservationNeverRemovesForeignContents() throws {
        let source = directory.appendingPathComponent("folder", isDirectory: true)
        let target = directory.appendingPathComponent("renamed", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        let extra = target.appendingPathComponent("extra")
        XCTAssertThrowsError(try LibraryNaming.renameWithReservation(source, to: target, folder: true) {
            try Data([3]).write(to: extra)
        })
        XCTAssertTrue(try destinationExists(source))
        XCTAssertEqual(try Data(contentsOf: extra), Data([3]))
    }

    func testReservationRejectsReplacementEvenWhenBothDirectoriesAreEmpty() throws {
        let fm = FileManager.default
        let source = directory.appendingPathComponent("source", isDirectory: true)
        let target = directory.appendingPathComponent("target", isDirectory: true)
        let previous = directory.appendingPathComponent("previous", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        XCTAssertThrowsError(try LibraryNaming.renameWithReservation(source, to: target, folder: true) {
            try fm.moveItem(at: target, to: previous)
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
        })
        for item in [source, target, previous] { XCTAssertTrue(try destinationExists(item)) }
    }

    func testDelayedSMBFolderReservation() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("Set NUP_STUDIO_SMB_TEST_FOLDER for the network rename test.")
        }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: path, isDirectory: true)
            .appendingPathComponent(".nup-delayed-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("new", isDirectory: true)
        let target = root.appendingPathComponent("old", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        try Data([7]).write(to: source.appendingPathComponent("game.nup"))
        // Hold the reservation past the SMB attribute cache refresh.
        try LibraryNaming.renameWithReservation(source, to: target, folder: true) {
            Thread.sleep(forTimeInterval: 4.2)
        }
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("game.nup")), Data([7]))
        let extra = source.appendingPathComponent(".other")
        XCTAssertThrowsError(try LibraryNaming.renameWithReservation(target, to: source, folder: true) {
            try Data([9]).write(to: extra, options: .withoutOverwriting)
            Thread.sleep(forTimeInterval: 4.2)
        })
        XCTAssertEqual(try Data(contentsOf: extra), Data([9]))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("game.nup")), Data([7]))
    }

    func testLibraryRenameAndUndoOnRequestedSMBFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("Set NUP_STUDIO_SMB_TEST_FOLDER for the network rename test.")
        }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: path, isDirectory: true)
            .appendingPathComponent(".nup-rename-test-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let game = root.appendingPathComponent("old", isDirectory: true)
        try fm.createDirectory(at: game, withIntermediateDirectories: false)
        let file = game.appendingPathComponent("game.nup")
        let data = try Data(contentsOf: make())
        try data.write(to: file, options: .withoutOverwriting)
        for folder in [false, true] {
            let snapshot = try LibraryScanner.scan(root)
            XCTAssertEqual(snapshot.entries.count, 1)
            let plan = try folder
                ? LibraryNaming.prepareFolders(snapshot.entries, catalog: snapshot, protected: [], context: JobContext())
                : LibraryNaming.prepare(snapshot.entries, catalog: snapshot, protected: [], context: JobContext())
            let rows = plan.rows(template: LibraryNaming.standard)
            let row = try XCTUnwrap(rows.first)
            let dest = try XCTUnwrap(row.destination, row.reason ?? "No destination")
            let target = try XCTUnwrap(row.to)
            XCTAssertThrowsError(try LibraryNaming.renameWithReservation(row.from, to: target, folder: folder) {
                throw CancellationError()
            }) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertFalse(try destinationExists(target))
            if folder { try fm.createDirectory(at: target, withIntermediateDirectories: false) }
            else { try Data([42]).write(to: target, options: .withoutOverwriting) }
            XCTAssertTrue(LibraryNaming.apply(rows, context: JobContext()).changes.isEmpty)
            if !folder { XCTAssertEqual(try Data(contentsOf: target), Data([42])) }
            XCTAssertEqual(try Data(contentsOf: file), data)
            try fm.removeItem(at: target)
            let report = LibraryNaming.apply(rows, context: JobContext())
            XCTAssertEqual(report.changes[file], dest, report.rows.first?.reason ?? "Rename failed")
            guard !report.changes.isEmpty else { return }
            XCTAssertEqual(try Data(contentsOf: dest), data)
            XCTAssertFalse(try destinationExists(file))
            var history = LibraryNaming.History()
            history.update(report, undoID: nil, defaults: defaults)
            let batch = try XCTUnwrap(LibraryNaming.History.load(defaults).batches.first)
            let undo = try LibraryNaming.prepareUndo(batch, catalog: LibraryScanner.scan(root),
                                                     protected: [], context: JobContext())
            let restored = LibraryNaming.apply(undo.rows(template: ""), context: JobContext())
            XCTAssertEqual(restored.changes[dest], file, restored.rows.first?.reason ?? "Undo failed")
            XCTAssertEqual(try Data(contentsOf: file), data)
            XCTAssertFalse(try destinationExists(dest))
        }
        let snapshot = try LibraryScanner.scan(root)
        let rows = try LibraryNaming.prepare(snapshot.entries, catalog: snapshot, protected: [], context: JobContext())
            .rows(template: "{title}")
        let destination = try XCTUnwrap(rows.first?.destination)
        try Data([9]).write(to: file)
        XCTAssertTrue(LibraryNaming.apply(rows, context: JobContext()).changes.isEmpty)
        XCTAssertFalse(try destinationExists(destination))
        XCTAssertEqual(try Data(contentsOf: file), Data([9]))
    }
}
