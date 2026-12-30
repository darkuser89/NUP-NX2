import SQLite3
import XCTest
@testable import NUPStudio

extension NUPCoreTests {
    func testOfflineMetadataRejectsReplacementEvenIfOnlineReadDidNotFinish() async throws {
        let folder = root.appendingPathComponent("Library", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appendingPathComponent("one.nup")
        var options = PackOptions()
        options.name = "First Game"
        options.icon = try libraryCoverPNG()
        try fm.moveItem(at: packed(options: options).url, to: file)
        let db = root.appendingPathComponent("metadata.sqlite")
        let cache = LibraryDiskCache(url: db)
        let loader = LibraryMetadataLoader(cache: LibraryDiskCache(url: db))
        let initial = try LibraryScanner.scanFolders([folder], cache: cache)
        cache.remember(initial)
        let first = try XCTUnwrap(initial.entries.first)
        let original = try await loader.read(first, context: JobContext())
        XCTAssertEqual(original.item.title, "First Game")
        XCTAssertNotNil(original.thumbnail)

        // A listing can finish just before disconnection or a cancelled read.
        try Data("bad".utf8).write(to: file, options: .atomic)
        cache.remember(try LibraryScanner.scanFolders([folder], cache: cache))
        try fm.moveItem(at: folder, to: root.appendingPathComponent("disconnected"))
        let offline = try LibraryScanner.scanFolders([folder], cache: cache)
        let current = try XCTUnwrap(offline.entries.first)
        XCTAssertTrue(current.isOffline)
        XCTAssertEqual(current.size, 3)
        let result = try await loader.read(current, context: JobContext())
        XCTAssertNil(result.item.title)
        XCTAssertNil(result.item.titleID)
        XCTAssertNil(result.thumbnail)
        XCTAssertNotNil(result.item.notice)
        let modified = try XCTUnwrap(first.modified)
        for date in [modified.addingTimeInterval(1), nil] {
            let item = LibraryEntry(url: first.url, relativePath: first.relativePath, size: first.size,
                                    modified: date, searchKey: first.searchKey, isOffline: true)
            let stale = try await loader.read(item, context: JobContext())
            XCTAssertNil(stale.thumbnail)
            XCTAssertNil(stale.item.title)
        }
    }

    func testOfflineCacheSurvivesDisconnectAndOnlyStoresCurrentMembers() async throws {
        let path = root.appendingPathComponent("SSD", isDirectory: true)
        let unplugged = root.appendingPathComponent("unplugged", isDirectory: true)
        try fm.createDirectory(at: path, withIntermediateDirectories: true)
        var options = PackOptions()
        options.icon = try libraryCoverPNG()
        options.name = "Test Game"
        let source = try packed(options: options)
        let game = path.appendingPathComponent("Gäme.nup")
        try fm.moveItem(at: source.url, to: game)
        let database = root.appendingPathComponent("S.sqlite")
        let cache = LibraryDiskCache(url: database)
        let loader = LibraryMetadataLoader(cache: LibraryDiskCache(url: database))
        let initial = try LibraryScanner.scanFolders([path], cache: cache)
        cache.remember(initial)
        let first = try XCTUnwrap(initial.entries.first)
        let metadata = try await loader.read(first, context: JobContext())
        XCTAssertNotNil(metadata.thumbnail)
        try fm.moveItem(at: path, to: unplugged)
        let offline = try LibraryScanner.scanFolders([path], cache: LibraryDiskCache(url: database))
        let entry = try XCTUnwrap(offline.entries.first)
        XCTAssertTrue(entry.isOffline)
        XCTAssertEqual(offline.offlineFolders, [initial.folder])
        XCTAssertEqual(first.url, entry.url)
        XCTAssertNil(cache.lookup(entry.url))
        let result = try await loader.read(entry, context: JobContext())
        XCTAssertEqual(result.thumbnail, metadata.thumbnail)
        XCTAssertEqual(result.item.title, "Test Game")
        XCTAssertNil(result.item.revision)
        XCTAssertNil(result.item.archiveHeader)
        cache.remember(offline)
        XCTAssertEqual(cache.inventory(initial.folder).count, 1)
        try fm.moveItem(at: unplugged, to: path)
        let remounted = try LibraryScanner.scanFolders([path], cache: cache)
        XCTAssertFalse(try XCTUnwrap(remounted.entries.first).isOffline)
        try fm.removeItem(at: game)
        cache.remember(try LibraryScanner.scanFolders([path], cache: cache))
        XCTAssertTrue(cache.inventory(initial.folder).isEmpty)
    }

    func testScopedRefreshKeepsOtherLibraryAndCoalescesRequests() throws {
        let a = try write("a/old.nup").deletingLastPathComponent()
        let b = try write("b/cached.nup").deletingLastPathComponent()
        let before = try LibraryScanner.scanFolders([a,b])
        let signals = LibrarySignals()
        signals.request([before.folders[0]])
        signals.request([before.folders[1]])
        signals.request([before.folders[0]])
        XCTAssertEqual(signals.take(), Set(before.folders))
        XCTAssertTrue(signals.take().isEmpty)
        try fm.removeItem(at: b)
        try write("a/new.nup")
        let local = try LibraryScanner.refresh(before, only: [before.folder], cache: nil, context: JobContext())
        XCTAssertEqual(local.entries.map(\.name), ["cached.nup", "new.nup", "old.nup"])
        XCTAssertTrue(local.warnings.isEmpty)
        let both = try LibraryScanner.refresh(local, only: Set(before.folders), cache: nil, context: JobContext())
        XCTAssertEqual(both.entries.map(\.name), ["new.nup", "old.nup"])
        XCTAssertEqual(both.offlineFolders, [before.folders[1]])
    }

    func testMultipleOfflineRootsAndDisabledCache() throws {
        let suite = "nup-offline-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = LibraryDiskCache(url: root.appendingPathComponent("catalog.sqlite"), defaults: defaults)
        let a = try write("a/abc.nup").deletingLastPathComponent()
        let b = try write("b/abc.nup").deletingLastPathComponent()
        let snapshot = try LibraryScanner.scanFolders([a,b])
        cache.remember(snapshot)
        try fm.removeItem(at: b)
        let mixed = try LibraryScanner.scanFolders([a,b], cache: cache)
        XCTAssertEqual(mixed.entries.count, 2)
        XCTAssertEqual(mixed.entries.filter(\.isOffline).count, 1)
        defaults.set(true, forKey: LibraryDiskCache.disabledKey)
        XCTAssertEqual(try LibraryScanner.scanFolders([a,b], cache: cache).entries.count, 1)
        XCTAssertThrowsError(try LibraryScanner.scanFolders([b], cache: cache))
    }

    @MainActor func testBackgroundChangeDetectsAddedAndRemovedFilesWithoutNavigation() async throws {
        let suite = "nup-auto-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = try write("watch/a.nup")
        let base = a.deletingLastPathComponent().resolvingSymlinksInPath()
        defaults.set([base.path], forKey: "libraryFolderPaths")
        let store = WorkspaceStore(defaults: defaults)
        store.library = try LibraryScanner.scan(base)
        store.section = .pack
        store.options.name = "Draft"
        try fm.removeItem(at: a)
        try write("watch/deep/b.NUP")
        store.showingConversion = true
        let blocked = await store.refreshFromDisk(store.libraryFolders)
        XCTAssertFalse(blocked)
        XCTAssertEqual(store.library?.entries.first?.name, "a.nup")
        store.showingConversion = false
        let refreshed = await store.refreshFromDisk(store.libraryFolders)
        XCTAssertTrue(refreshed)
        XCTAssertEqual(store.library?.entries.map(\.name), ["b.NUP"])
        XCTAssertEqual(store.section, .pack)
        XCTAssertEqual(store.options.name, "Draft")
        store.libraryMetadata.cancel()
    }

    func testRemainingTimeIncludesLaterDropsAcrossGroupBoundaries() {
        let meter = TransferMeter()
        meter.begin(bytes: 1000, verification: true, followingBytes: nil, spaceNotice: nil, now: 0)
        meter.record(500, now: 1)
        XCTAssertNil(meter.snapshot(now: 1).batchSeconds)
        meter.queueAdditional(bytes: 1000)
        let snapshot = meter.snapshot(now: 1)
        XCTAssertGreaterThan(snapshot.batchSeconds ?? 0, (snapshot.itemSeconds ?? 0) + 2)
        meter.startQueuedGroup()
        XCTAssertNil(meter.snapshot(now: 1).batchSeconds)
    }

    func testNetworkBudgetSharedCappedAndIdleCreditBounded() throws {
        XCTAssertNil(NetworkBudget(megabytes: 0))
        XCTAssertNil(NetworkBudget(megabytes: -1))
        let budget = try XCTUnwrap(NetworkBudget(megabytes: 10))
        let parent = JobContext(network: budget)
        let child = JobContext(parent: parent)
        XCTAssertTrue(child.network === budget)
        XCTAssertEqual(budget.reserve(10_000_000, now: 50), 0.9934464, accuracy: 0.00001)
        XCTAssertEqual(budget.reserve(5_000_000, now: 50), 1.4934464, accuracy: 0.00001)
        XCTAssertEqual(budget.reserve(10_000_000, now: 400), 0.9934464, accuracy: 0.00001)
        let file = try FileHandle(forWritingTo: write("local"))
        defer { try? file.close() }
        parent.cancel()
        XCTAssertNoThrow(try budget.charge(file, count: 1_000_000, context: child))
    }

    private func queueFixture() throws -> ([ConversionTask], BatchJournal) {
        try write("tiny/romfs/ok.bin", Data(repeating: 6, count: 10_000))
        for name in ["one", "two"] {
            try NUPWriter.pack(source: root.appendingPathComponent("tiny"), destination: root.appendingPathComponent("\(name).nup"),
                               options: .init(codec: .raw), context: JobContext())
        }
        let tasks = try LibraryScanner.scan(root).entries.map { entry in
            let source = ConversionSource(entry)
            return ConversionTask(source: source, destination: source.destination(options: .init()))
        }
        return (tasks, BatchJournal(file: root.appendingPathComponent("live.plist")))
    }

    func testAppendedInputsNeverInheritDeleteConsentAndVerifySeparately() throws {
        let (tasks, journal) = try queueFixture()
        let live = LiveBatch()
        let first = tasks[0], second = tasks[1]
        let once = DispatchSemaphore(value: 1)
        defer { once.signal() }
        let job = JobContext { _, _ in
            if once.wait(timeout: .now()) == .success {
                do {
                    try live.append([second], options: .init())
                    XCTAssertEqual(journal.load()?.items.map(\.source), [first.source.id, second.source.id])
                } catch { XCTFail(error.localizedDescription) }
            }
        }
        let report = try journal.run([first], options: .init(), deleteOriginals: true, live: live, context: job)
        XCTAssertEqual(report.items.map(\.id), tasks.map(\.source.id))
        XCTAssertEqual(report.errorCount, 0)
        XCTAssertEqual(report.deleted, [first.source.id])
        try second.source.validate()
        for task in tasks { try NUPArchive(url: task.destination).verify(deep: true, context: JobContext()) }
        XCTAssertNil(journal.load())
        XCTAssertThrowsError(try live.append([second], options: .init()))
    }

    func testLiveQueueRejectsConflictingDropsAndKeepsUnfinishedItems() throws {
        let (tasks, journal) = try queueFixture()
        let live = LiveBatch()
        let first = tasks[0], second = tasks[1]
        _ = try live.begin([first], options: .init(), resuming: nil, journal: journal)
        XCTAssertThrowsError(try live.append([first], options: .init()))
        XCTAssertThrowsError(try live.append([second], options: .init(codec: .raw)))
        XCTAssertThrowsError(try live.append([.init(source: second.source, destination: first.destination)], options: .init()))
        XCTAssertEqual(journal.load()?.items.count, 1)
        try live.append([second], options: .init())
        XCTAssertTrue(live.next(after: 1, stopped: true).isEmpty)
        XCTAssertEqual(BatchJournal(file: journal.file).load()?.items.map(\.source), tasks.map(\.source.id))
        XCTAssertThrowsError(try live.append([second], options: .init()))
        for task in tasks { try task.source.validate() }
    }
}

final class NASAccessTests: XCTestCase {
    func testDiagnosticThresholdAndOptIn() {
        XCTAssertFalse(NASDiagnostics.shouldLog(seconds: 1.99, enabled: true))
        XCTAssertFalse(NASDiagnostics.shouldLog(seconds: 54, enabled: false))
        XCTAssertTrue(NASDiagnostics.shouldLog(seconds: 2, enabled: true))
        XCTAssertTrue(NASDiagnostics.shouldLog(seconds: 54, enabled: true))
    }

    func testPollingIntervalsAndRecoveryAreIndependentPerFolder() {
        XCTAssertEqual(LibraryPolling.seconds(0), 600)
        XCTAssertEqual(LibraryPolling.seconds(Int.max), 600)
        for minutes in LibraryPolling.choices { XCTAssertEqual(LibraryPolling.seconds(minutes), minutes * 60) }
        var policy = LibraryPolling()
        let a = URL(fileURLWithPath: "/Volumes/One", isDirectory: true)
        let b = URL(fileURLWithPath: "/Volumes/Two", isDirectory: true)
        for delay in [1200, 2400, 4800, 7200, 7200, 7200] {
            policy.record(a, failed: true, interval: 600, now: 10)
            XCTAssertFalse(policy.ready(a, now: Double(delay + 9)))
            XCTAssertTrue(policy.ready(a, now: Double(delay + 10)))
            XCTAssertTrue(policy.ready(b, now: 10))
        }
        policy.record(a, failed: false, interval: 600, now: 10000)
        policy.record(a, failed: true, interval: 600, now: 10100)
        XCTAssertTrue(policy.ready(a, now: 11300))
    }

    func testDisconnectedShareDoesNotRescanUnrelatedRoots() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = ["A", "B"].map { root.appendingPathComponent($0, isDirectory: true) }
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([0]).write(to: folder.appendingPathComponent("game.nup"))
        }
        let initial = try LibraryScanner.scanFolders(folders)
        try FileManager.default.removeItem(at: root)
        let next = try LibraryScanner.refresh(initial, only: [initial.folder], cache: nil, context: JobContext())
        XCTAssertEqual(next.offlineFolders, [initial.folder])
        XCTAssertEqual(next.entries.map(\.url), initial.entries.filter { $0.url.deletingLastPathComponent().path == initial.folders[1].path }.map(\.url))
        XCTAssertEqual(next.entries.count, 1)
    }

    @MainActor func testMetadataWaitsForForegroundWorkAndResumesAfterwards() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data([0]).write(to: folder.appendingPathComponent("bad.nup"))
        let snapshot = try LibraryScanner.scan(folder)
        let suite = "test-coordination-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        store.busy = true
        store.libraryMetadata.load(snapshot)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(store.libraryMetadata.loading)
        XCTAssertEqual(store.libraryMetadata.completed, 0)
        store.showingConversion = true
        store.busy = false
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(store.libraryMetadata.completed, 0)
        store.showingConversion = false
        for _ in 0..<200 where store.libraryMetadata.loading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.libraryMetadata.completed, 1)
        XCTAssertFalse(store.libraryMetadata.loading)
    }

    @MainActor func testSelectionRunsOffMainThreadAndCancellationDiscardsLateResults() async throws {
        let suite = "test-selection-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        let started = expectation(description: "slow read started")
        let latch = DispatchSemaphore(value: 0)
        store.readSelection(.verbatim("Test"), read: {
            XCTAssertFalse(Thread.isMainThread)
            started.fulfill()
            _ = latch.wait(timeout: .now() + 2)
            return 42
        }, apply: { _ in XCTFail("cancelled result applied") })
        await fulfillment(of: [started], timeout: 1)
        XCTAssertTrue(store.busy)
        store.cancel()
        XCTAssertFalse(store.busy)
        latch.signal()
        for _ in 0..<200 where store.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(store.busy)
        XCTAssertNil(store.error)
    }
}

extension NUPCoreTests {
    func testAddedDatesSurviveRefreshEditsOfflineAndPartialScans() throws {
        let url = try write("collection/first.nup")
        let folder = url.deletingLastPathComponent()
        let cache = LibraryDiskCache(url: root.appendingPathComponent("dates.sqlite"))
        let start = Date(timeIntervalSince1970: 1000)
        let later = start.addingTimeInterval(20)
        let catalog = try LibraryScanner.scan(folder)
        let first = try XCTUnwrap(catalog.entries.first)
        cache.remember(catalog, now: start)
        try Data(count: 80).write(to: url)
        try write("collection/next.nup")
        let changed = try LibraryScanner.scan(folder)
        let second = try XCTUnwrap(changed.entries.last)
        cache.remember(changed, now: later)
        let dates = cache.firstSeen(in: changed)
        XCTAssertEqual(dates[first.url], start)
        XCTAssertEqual(dates[second.url], later)
        XCTAssertEqual(cache.inventory(changed.folder).first { $0.url == first.url }?.size, 80)
        XCTAssertTrue(LibrarySort.added.descendingByDefault)
        XCTAssertEqual(LibrarySort.added.ordered(changed.entries, metadata: [:], descending: true,
                                                added: dates).map(\.url), [second.url, first.url])
        let partial = LibrarySnapshot(folder: changed.folder, entries: [second], warnings: [changed.folder.path + " · denied"])
        cache.remember(partial)
        let offline = try XCTUnwrap(LibraryScanner.cached(changed.folders, cache: cache))
        cache.remember(offline)
        XCTAssertEqual(cache.firstSeen(in: offline), dates)
        cache.remember(changed.replacingEntries([second]))
        XCTAssertEqual(cache.inventory(changed.folder).count, 1)
        let reappeared = later.addingTimeInterval(10)
        cache.remember(changed, now: reappeared)
        XCTAssertEqual(cache.firstSeen(in: changed)[first.url], reappeared)
        XCTAssertEqual(cache.firstSeen(in: changed)[second.url], later)
    }

    func testOldInventoryDoesNotInventDatesOrRewriteUnchangedEntries() throws {
        let file = try write("old/existing.nup")
        let snapshot = try LibraryScanner.scan(file.deletingLastPathComponent())
        let database = root.appendingPathComponent("old.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let oldSchema = """
        CREATE TABLE inventory(root TEXT NOT NULL, name TEXT NOT NULL, bytes INTEGER, modified REAL,
                               PRIMARY KEY(root,name)) WITHOUT ROWID;
        INSERT INTO inventory VALUES('\(snapshot.folder.path.replacingOccurrences(of: "'", with: "''"))','existing.nup',1,NULL);
        """
        XCTAssertEqual(sqlite3_exec(db, oldSchema, nil, nil, nil), SQLITE_OK)
        let cache = LibraryDiskCache(url: database)
        cache.remember(snapshot)
        XCTAssertEqual(cache.inventory(snapshot.folder).count, 1)
        XCTAssertTrue(cache.firstSeen(in: snapshot).isEmpty)
        let guardRows = """
        CREATE TRIGGER failOldUpdate BEFORE UPDATE ON inventory BEGIN SELECT RAISE(ABORT,'unexpected update'); END;
        CREATE TRIGGER failOldDelete BEFORE DELETE ON inventory BEGIN SELECT RAISE(ABORT,'unexpected deletion'); END;
        """
        XCTAssertEqual(sqlite3_exec(db, guardRows, nil, nil, nil), SQLITE_OK)
        try write("old/second.nup")
        let both = try LibraryScanner.scan(snapshot.folder)
        cache.remember(both)
        XCTAssertEqual(cache.inventory(snapshot.folder).count, 2)
        let times = cache.firstSeen(in: both)
        XCTAssertEqual(times.count, 1)
        XCTAssertEqual(times.keys.first?.lastPathComponent, "second.nup")
        XCTAssertEqual(LibrarySort.added.ordered(both.entries, metadata: [:], descending: false,
                                                added: times).last?.name, "existing.nup")
    }
}
