import XCTest
@testable import NUPStudio

final class LibraryCollectionTests: XCTestCase {
    private let suite = "NUPCollection-" + UUID().uuidString
    private var defaults: UserDefaults!
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        root = fm.temporaryDirectory.appendingPathComponent(suite, isDirectory: true).resolvingSymlinksInPath()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try fm.removeItem(at: root)
    }

    @discardableResult
    private func make(_ path: String, title: String = "Perfect: Game") throws -> URL {
        let dump = root.appendingPathComponent("Source")
        try fm.createDirectory(at: dump.appendingPathComponent("romfs"), withIntermediateDirectories: true)
        try Data(repeating: 4, count: 1024).write(to: dump.appendingPathComponent("romfs/demo"))
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let options = PackOptions(titleID: "0400123456789000", name: title, codec: .raw)
        try NUPWriter.pack(source: dump, destination: url, options: options, context: JobContext())
        return url
    }

    func testMatchingPathsStayDistinctAndOverlappingRootsDeduplicate() throws {
        let a = try make("Volume1/x/game.nup")
        let b = try make("Volume2/x/game.nup")
        let first = root.appendingPathComponent("Volume1")
        let second = root.appendingPathComponent("Volume2")
        let entries = try LibraryScanner.scanFolders([first, second, first, root.appendingPathComponent("offline")])
        XCTAssertEqual(entries.folders.count, 3)
        XCTAssertEqual(entries.entries.count, 2)
        XCTAssertEqual(entries.warnings.count, 1)
        XCTAssertEqual(Set(entries.entries.map(\.url)), [a, b])
        let overlap = try LibraryScanner.scanFolders([first, root])
        XCTAssertEqual(overlap.entries.count, 2)
        let renamed = entries.renaming([a: first.appendingPathComponent("renamed/game.nup")])
        XCTAssertEqual(renamed.folders, entries.folders)
        XCTAssertEqual(Set(renamed.entries.map(\.relativePath)), ["renamed/game.nup", "x/game.nup"])
        let output = try make("Volume2/y/new.nup")
        let applied = try XCTUnwrap(entries.applying(.init(items: [.init(id: b, output: output, deleted: true)])))
        XCTAssertEqual(applied.folders, entries.folders)
        XCTAssertEqual(Set(applied.entries.map(\.url)), [a, output])
        XCTAssertEqual(LibraryFilter(folder: second).apply(to: entries, search: "", metadata: [:]).map(\.url), [b])
    }

    func testFavoritesAndCategoriesSurviveRenamingAndRelaunch() throws {
        let a = try make("a.nup")
        let b = try make("b.nup")
        let snapshot = try LibraryScanner.scan(root)
        var groups = LibraryCollection()
        groups.add("  Test  ", selecting: [a,b])
        groups.add("TEST", selecting: [])
        XCTAssertEqual(groups.names, ["Test"])
        groups.toggle([b])
        groups.save(to: defaults)
        groups = LibraryCollection.load(defaults)
        let filter = LibraryFilter(favoritesOnly: true, category: "Test")
        XCTAssertEqual(filter.apply(to: snapshot, search: "", metadata: [:], collection: groups).map(\.url), [b])
        groups.toggle([a], in: "Test")
        let renamed = root.appendingPathComponent("new.nup")
        groups.move([b: renamed])
        XCTAssertTrue(groups.containsAll([renamed]))
        XCTAssertEqual(groups.categories["Test"], [renamed.path])
        groups.remove("Test")
        XCTAssertTrue(groups.names.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: b.path))
    }

    func testFolderRenameAndPersistedUndoWithoutCopy() throws {
        let original = try make("old/title.NUP")
        let rev = try FileRevision(at: original)
        let catalog = try LibraryScanner.scan(root)
        let plan = try LibraryNaming.prepareFolders(catalog.entries, catalog: catalog, protected: [], context: JobContext())
        let report = LibraryNaming.apply(plan.rows(template: ""), context: JobContext())
        let target = try XCTUnwrap(report.changes[original])
        XCTAssertEqual(target.deletingLastPathComponent().lastPathComponent, "Perfect Game")
        XCTAssertEqual(try FileRevision(at: target).inode, rev.inode)
        var history = LibraryNaming.History()
        history.update(report, undoID: nil, defaults: defaults)
        let batch = try XCTUnwrap(LibraryNaming.History.load(defaults).batches.first)
        let undo = try LibraryNaming.prepareUndo(batch, catalog: catalog.renaming(report.changes), protected: [], context: JobContext())
        let restored = LibraryNaming.apply(undo.rows(template: ""), context: JobContext())
        XCTAssertEqual(restored.changes[target], original)
        XCTAssertEqual(try FileRevision(at: original).inode, rev.inode)
        history.update(restored, undoID: batch.id, defaults: defaults)
        XCTAssertTrue(LibraryNaming.History.load(defaults).batches.isEmpty)
    }

    func testFolderConflictsActiveReservationsLateFilesAndRootsAreProtected() throws {
        let game = try make("old/game.nup")
        let catalog = try LibraryScanner.scan(root)
        func plan(_ catalog: LibrarySnapshot, reserved: Set<URL> = []) throws -> [LibraryNaming.Row] {
            try LibraryNaming.prepareFolders(catalog.entries, catalog: catalog, protected: reserved,
                                             context: JobContext()).rows(template: "")
        }
        XCTAssertNil(try plan(LibraryScanner.scan(game.deletingLastPathComponent())).first?.destination)
        XCTAssertNil(try plan(catalog, reserved: [game]).first?.destination)
        XCTAssertNil(try plan(catalog, reserved: [root.appendingPathComponent("old/out.nup")]).first?.destination)
        let rows = try plan(catalog)
        XCTAssertNotNil(rows.first?.destination)
        try Data([42]).write(to: root.appendingPathComponent("old/other.txt"))
        XCTAssertTrue(LibraryNaming.apply(rows, context: JobContext()).changes.isEmpty)
        try make("other/game.nup")
        try make("third/game.nup")
        XCTAssertTrue(try plan(LibraryScanner.scan(root)).allSatisfy { $0.destination == nil })
        XCTAssertTrue(fm.fileExists(atPath: game.path))
    }

    func testFileUndoRejectsReplacementsAndCollisions() throws {
        let old = try make("old.NUP")
        let snapshot = try LibraryScanner.scan(root)
        let rows = try LibraryNaming.prepare(snapshot.entries, catalog: snapshot, protected: [],
                                              context: JobContext()).rows(template: "{title}")
        let result = LibraryNaming.apply(rows, context: JobContext())
        let new = try XCTUnwrap(result.changes[old])
        let batch = LibraryNaming.Batch(id: UUID(), date: Date(), records: result.records)
        let catalog = snapshot.renaming(result.changes)
        let undo = try LibraryNaming.prepareUndo(batch, catalog: catalog, protected: [], context: JobContext())
        let proposed = undo.rows(template: "")
        XCTAssertEqual(proposed.first?.destination, old)
        try Data([17]).write(to: old)
        XCTAssertTrue(LibraryNaming.apply(proposed, context: JobContext()).changes.isEmpty)
        XCTAssertEqual(try Data(contentsOf: old), Data([17]))
        try fm.removeItem(at: old)
        try Data([16]).write(to: new, options: .atomic)
        XCTAssertTrue(LibraryNaming.apply(proposed, context: JobContext()).changes.isEmpty)
        XCTAssertEqual(try Data(contentsOf: new), Data([16]))
    }

    @MainActor func testRestoresBothFoldersAndRemovingOnlyForgets() async throws {
        let a = try make("A/first.nup")
        let b = try make("B/second.nup")
        func finish(_ store: WorkspaceStore) async throws {
            let deadline = Date().addingTimeInterval(5)
            while store.busy || store.isRefreshingLibrary, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(store.busy)
            XCTAssertFalse(store.isRefreshingLibrary)
        }
        let store = WorkspaceStore(defaults: defaults)
        store.scanFolders([a.deletingLastPathComponent(), b.deletingLastPathComponent()])
        try await finish(store)
        store.libraryMetadata.cancel()
        let next = WorkspaceStore(defaults: defaults)
        next.restoreLibraryIfNeeded()
        try await finish(next)
        XCTAssertEqual(next.library?.entries.count, 2)
        next.forgetLibraryFolder(a.deletingLastPathComponent())
        try await finish(next)
        XCTAssertEqual(next.library?.entries.map(\.url), [b])
        next.forgetLibraryFolder(b.deletingLastPathComponent())
        XCTAssertNil(next.library)
        XCTAssertTrue(WorkspaceStore(defaults: defaults).libraryFolders.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: a.path))
        XCTAssertTrue(fm.fileExists(atPath: b.path))
    }
}
