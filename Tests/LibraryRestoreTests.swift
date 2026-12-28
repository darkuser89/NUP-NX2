import XCTest
@testable import NUPStudio

final class LibraryRestoreTests: XCTestCase {
    private var root: URL!
    private var preferences: UserDefaults!
    private var suite: String!

    override func setUpWithError() throws {
        suite = "NUPLibraryRestoreTests-\(UUID().uuidString)"
        preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        preferences.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: root)
    }

    @MainActor private func completed(_ store: WorkspaceStore) async throws {
        let deadline = Date().addingTimeInterval(5)
        while store.busy || store.isRefreshingLibrary {
            if Date() > deadline { XCTFail("Bibliotheksvorgang wurde nicht beendet."); return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor func testInsightsAllowOutstandingMetadataToFinish() async throws {
        let store = WorkspaceStore(defaults: preferences, libraryCacheURL: root.appendingPathComponent("test.sqlite"))
        try Data([1]).write(to: root.appendingPathComponent("game.nup"))
        store.showingInsights = true
        store.libraryMetadata.load(try LibraryScanner.scanFolders([root]))
        let deadline = Date().addingTimeInterval(5)
        while store.libraryMetadata.loading && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(store.libraryMetadata.loading)
        XCTAssertEqual(store.libraryMetadata.completed, 1)
        store.showingInsights = false
        store.libraryMetadata.cancel()
    }

    func testCachedInventoryDoesNotAdmitUnconfirmedFiles() throws {
        let cache = LibraryDiskCache(url: root.appendingPathComponent("cache.sqlite"), defaults: preferences)
        let file = root.appendingPathComponent("Old.nup")
        try Data([1]).write(to: file)
        let catalog = try LibraryScanner.scanFolders([root])
        cache.remember(catalog)
        try FileManager.default.removeItem(at: file)
        try Data([2]).write(to: root.appendingPathComponent("New.nup"))
        let snapshot = try XCTUnwrap(LibraryScanner.cached(catalog.folders, cache: cache))
        XCTAssertEqual(snapshot.entries.map(\.name), ["Old.nup"])
        XCTAssertTrue(snapshot.entries.allSatisfy(\.isOffline))
        XCTAssertEqual(snapshot.offlineFolders, [catalog.folder])
        XCTAssertTrue(LibraryFilter(onlineOnly: true).apply(to: snapshot, search: "", metadata: [:]).isEmpty)
        preferences.set(true, forKey: LibraryDiskCache.disabledKey)
        XCTAssertTrue(try XCTUnwrap(LibraryScanner.cached(catalog.folders, cache: cache)).entries.isEmpty)
    }

    @MainActor func testManualRootStaysCachedOnLaunchAndWakeUntilExplicitRefresh() async throws {
        let database = root.appendingPathComponent("test.sqlite")
        let rootA = root.appendingPathComponent("A", isDirectory: true)
        let rootB = root.appendingPathComponent("B", isDirectory: true)
        for dir in [rootA, rootB] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data([1]).write(to: dir.appendingPathComponent("Old.nup"))
        }
        let original = WorkspaceStore(defaults: preferences, libraryCacheURL: database)
        original.scanFolders([rootA, rootB])
        try await completed(original)
        let first = try XCTUnwrap(original.libraryFolders.first)
        let second = try XCTUnwrap(original.libraryFolders.last)
        let previous = try XCTUnwrap(original.lastLibraryScan[first.path])
        // Waiting for metadata also waits for inventory persistence.
        let deadline = Date().addingTimeInterval(5)
        while original.libraryMetadata.loading && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(original.libraryMetadata.loading)
        XCTAssertEqual(original.libraryMetadata.location.connect().inventory(first).map(\.name), ["Old.nup"])
        original.setLibraryManual(true, for: first)
        original.libraryMetadata.cancel()
        for dir in [rootA, rootB] {
            try Data([2]).write(to: dir.appendingPathComponent("New.nup"))
        }
        let next = WorkspaceStore(defaults: preferences, libraryCacheURL: database)
        next.restoreLibraryIfNeeded()
        XCTAssertFalse(next.busy)
        XCTAssertTrue(next.isRefreshingLibrary)
        try await completed(next)
        XCTAssertEqual(next.manualLibraryFolders, [first])
        XCTAssertEqual(next.library?.offlineFolders, [first])
        XCTAssertEqual(next.library?.entries.filter(\.isOffline).map(\.name), ["Old.nup"])
        XCTAssertEqual(next.library?.entries.filter { !$0.isOffline }.count, 2)
        XCTAssertEqual(next.lastLibraryScan[first.path], previous)
        let wake = try XCTUnwrap(next.scheduleRefresh(next.libraryFolders, only: [first, second]))
        XCTAssertEqual(wake.count, 1)
        XCTAssertNil(next.libraryScans[first])
        try await completed(next)
        XCTAssertEqual(next.library?.entries.count, 3)
        next.refreshLibraryFolder(first)
        XCTAssertNotNil(next.libraryScans[first])
        XCTAssertNil(next.libraryScans[second])
        XCTAssertFalse(next.busy)
        try await completed(next)
        XCTAssertEqual(next.library?.entries.count, 4)
        XCTAssertTrue(next.library?.offlineFolders.isEmpty == true)
        XCTAssertEqual(next.manualLibraryFolders, [first])
        next.libraryMetadata.cancel()
    }

    @MainActor func testLateAutomaticScanCannotRestoreManualOrForgottenFolder() async throws {
        let folders = ["One", "Two"].map { root.appendingPathComponent($0, isDirectory: true) }
        for dir in folders {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data([3]).write(to: dir.appendingPathComponent("A.nup"))
        }
        let store = WorkspaceStore(defaults: preferences)
        store.scanFolders(folders)
        try await completed(store)
        let first = try XCTUnwrap(store.libraryFolders.first)
        let second = try XCTUnwrap(store.libraryFolders.last)
        let pending = try XCTUnwrap(store.scheduleRefresh(store.libraryFolders))
        XCTAssertEqual(pending.count, 2)
        XCTAssertTrue(try XCTUnwrap(store.scheduleRefresh(store.libraryFolders)).isEmpty)
        store.setLibraryManual(true, for: first)
        store.forgetLibraryFolder(second)
        for job in pending { await job.value }
        XCTAssertEqual(store.libraryFolders, [first])
        XCTAssertEqual(store.library?.entries.count, 1)
        XCTAssertTrue(store.library?.entries.first?.isOffline == true)
        XCTAssertTrue(store.libraryScans.isEmpty)
        store.libraryMetadata.cancel()
    }

    @MainActor func testInitialScanResumesAfterForegroundWorkButDoesNotNavigate() async throws {
        try Data([1]).write(to: root.appendingPathComponent("One.nup"))
        preferences.set(root.resolvingSymlinksInPath().path, forKey: "libraryFolderPath")
        let store = WorkspaceStore(defaults: preferences)
        store.restoreLibraryIfNeeded()
        store.busy = true
        store.section = .pack
        let deadline = Date().addingTimeInterval(5)
        while store.loadingInventory && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(store.libraryScans.isEmpty)
        XCTAssertTrue(store.isRefreshingLibrary)
        XCTAssertEqual(store.library?.offlineFolders, Set(store.libraryFolders))
        store.busy = false
        try await completed(store)
        XCTAssertEqual(store.section, .pack)
        XCTAssertEqual(store.library?.entries.map(\.name), ["One.nup"])
        XCTAssertTrue(store.library?.offlineFolders.isEmpty == true)
        store.libraryMetadata.cancel()
    }

    @MainActor func testSuccessfulSelectionRestoresFreshListAndOnlyOnce() async throws {
        try Data([1]).write(to: root.appendingPathComponent("A.nup"))
        let first = WorkspaceStore(defaults: preferences)
        first.scanLibrary(root)
        try await completed(first)
        let saved = try XCTUnwrap(preferences.string(forKey: "libraryFolderPath"))
        XCTAssertEqual(saved, first.library?.folder.path)
        try Data([2]).write(to: root.appendingPathComponent("Neu.NUP"))

        // A separate store and defaults instance represent a fresh app session.
        let next = WorkspaceStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        next.restoreLibraryIfNeeded()
        try await completed(next)
        XCTAssertEqual(next.section, .library)
        XCTAssertEqual(next.library?.entries.map(\.name), ["A.nup", "Neu.NUP"])
        XCTAssertNil(next.error)
        let identity = next.library?.id
        next.restoreLibraryIfNeeded()
        XCTAssertFalse(next.busy)
        XCTAssertEqual(next.library?.id, identity)
    }

    @MainActor func testUnavailableDiskIsRememberedWithoutModalAndCanBeRetried() async throws {
        let offline = root.appendingPathComponent("Offline")
        preferences.set(offline.path, forKey: "libraryFolderPath")
        let store = WorkspaceStore(defaults: preferences)
        store.restoreLibraryIfNeeded()
        try await completed(store)
        XCTAssertEqual(store.section, .library)
        XCTAssertNil(store.library)
        XCTAssertNil(store.error)
        XCTAssertNotNil(store.libraryUnavailableMessage)
        XCTAssertEqual(preferences.string(forKey: "libraryFolderPath"), offline.path)
        try FileManager.default.createDirectory(at: offline, withIntermediateDirectories: true)
        try Data([1]).write(to: offline.appendingPathComponent("A.nup"))
        store.refreshLibrary()
        try await completed(store)
        XCTAssertEqual(store.library?.entries.count, 1)
        XCTAssertNil(store.libraryUnavailableMessage)
    }

    @MainActor func testFailedOrCancelledSelectionDoesNotReplaceSavedFolder() async throws {
        preferences.set(root.path, forKey: "libraryFolderPath")
        let store = WorkspaceStore(defaults: preferences)
        store.scanLibrary(root.appendingPathComponent("Nicht vorhanden"))
        try await completed(store)
        XCTAssertNotNil(store.error)
        XCTAssertEqual(preferences.string(forKey: "libraryFolderPath"), root.path)
        store.error = nil
        store.scanLibrary(root)
        store.cancel()
        try await completed(store)
        XCTAssertNil(store.library)
        XCTAssertEqual(preferences.string(forKey: "libraryFolderPath"), root.path)
    }

    @MainActor func testExplicitFileOpenWinsBeforeAndDuringStartupRestore() async throws {
        let dump = root.appendingPathComponent("dump/romfs")
        try FileManager.default.createDirectory(at: dump, withIntermediateDirectories: true)
        try Data([1]).write(to: dump.appendingPathComponent("file"))
        let file = root.appendingPathComponent("Explicit.nup")
        try NUPWriter.pack(source: dump.deletingLastPathComponent(), destination: file, options: PackOptions(), context: JobContext())
        preferences.set(root.path, forKey: "libraryFolderPath")
        let before = WorkspaceStore(defaults: preferences)
        before.open(file)
        before.restoreLibraryIfNeeded()
        try await completed(before)
        XCTAssertEqual(before.archive?.url, file)
        XCTAssertEqual(before.section, .archive)

        let during = WorkspaceStore(defaults: preferences)
        during.restoreLibraryIfNeeded()
        during.open(file)
        try await completed(during)
        XCTAssertEqual(during.archive?.url, file)
        XCTAssertEqual(during.section, .archive)
        XCTAssertNil(during.error)
    }

    @MainActor func testNoSavedOrInvalidFolderLeavesWelcomeUnchanged() {
        for path in [nil, "", "relativer/pfad", "\0"] as [String?] {
            preferences.set(path, forKey: "libraryFolderPath")
            let store = WorkspaceStore(defaults: preferences)
            store.restoreLibraryIfNeeded()
            XCTAssertNil(store.rememberedLibraryFolder)
            XCTAssertFalse(store.busy)
            XCTAssertEqual(store.section, .archive)
        }
    }
}
