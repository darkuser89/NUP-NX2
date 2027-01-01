import XCTest
import CryptoKit
import SwiftUI
import os
@testable import NUPStudio

final class LibraryComparisonTests: XCTestCase {
    private let ssd = URL(fileURLWithPath: "/Volumes/UnitSSD", isDirectory: true)
    private let nas = URL(fileURLWithPath: "/Volumes/UnitNAS", isDirectory: true)

    private func entry(_ root: URL, _ name: String) -> LibraryEntry {
        LibraryEntry(url: root.appendingPathComponent(name, isDirectory: false), relativePath: name,
                     size: 123, modified: nil, searchKey: name)
    }

    private func game(id: UInt64 = 20, version: UInt32 = 1, dlc: UInt64 = 1) -> LibraryItemMetadata {
        let packages = [NUPPackage(id: 0, titleID: id, version: version), NUPPackage(id: 1, titleID: dlc, kind: 2)]
        return LibraryMetadataReader.metadata(from: packages).item
    }

    func testVersionsDLCIDsDLCVersionsAndReverseDirection() throws {
        let a = entry(ssd, "Game.nup"), b = entry(nas, "Folder/GAME.nup")
        let snapshot = LibrarySnapshot(folder: ssd, entries: [a, b], warnings: [], additionalFolders: [nas])
        var items = [a.url: game(version: 2, dlc: 5), b.url: game()]
        func row(_ reverse: Bool = false) throws -> LibraryComparison.Row {
            let comparison = LibraryComparison(snapshot: snapshot, metadata: items,
                                               source: reverse ? nas : ssd, destination: reverse ? ssd : nas)
            XCTAssertEqual(comparison.rows.count, 1)
            return try XCTUnwrap(comparison.rows.first)
        }
        XCTAssertEqual(try row().difference, .newerSource)
        XCTAssertTrue(try row().dlcDiffers)
        XCTAssertEqual(try row(true).difference, .newerDestination)
        XCTAssertNil(try row().copy)
        items[b.url] = game(version: 2, dlc: 2)
        XCTAssertEqual(try row().difference, .packages)
        XCTAssertTrue(try row().dlcDiffers)
        items[b.url] = game(version: 2, dlc: 5)
        items[b.url]?.packages?.reverse()
        XCTAssertEqual(try row().difference, .matching)
        items[b.url]?.packages?[0] = LibraryPackageSummary(NUPPackage(id: 1, titleID: 5, version: 4, kind: 2))
        XCTAssertTrue(try row().dlcDiffers)
        items[b.url]?.packages = nil
        XCTAssertEqual(try row().difference, .unknown)
    }

    func testOverviewAndFiltersAgreeForRepeatedIDsOfflineAndWarnings() {
        let first = entry(ssd, "1.nup"), second = entry(ssd, "2.nup")
        var cached = entry(nas, "offline.nup")
        cached.isOffline = true
        let snapshot = LibrarySnapshot(folder: ssd, entries: [first, second, cached], warnings: [], additionalFolders: [nas])
        let items = [first.url: game(), second.url: game(), cached.url: game(id: 61)]
        let stats = LibraryInsights(entries: snapshot.entries, metadata: items, checks: .init(), overview: true)
        XCTAssertEqual(stats.repeatedIDs, 1)
        XCTAssertEqual(stats.gameCount, 2)
        XCTAssertEqual(stats.totalBytes, 369)
        XCTAssertTrue(stats.largest.isEmpty)
        XCTAssertTrue(stats.comparisons.isEmpty)
        for condition in LibraryCondition.allCases {
            XCTAssertEqual(stats.conditions[condition, default: 0],
                           LibraryFilter(condition: condition).apply(to: snapshot, search: "", metadata: items).count)
        }
        XCTAssertEqual(LibraryFilter(folder: nas).apply(to: snapshot, search: "", metadata: items), [cached])
    }

    func testUnknownIDsAndMultipleEditionsAreNotMatchedByFilename() {
        let a = entry(ssd, "Game.nup"), b = entry(nas, "Game.nup"), c = entry(ssd, "Alt.nup")
        let entries = [a, b, c]
        let catalog = LibrarySnapshot(folder: ssd, entries: entries, warnings: [], additionalFolders: [nas])
        let comparison = LibraryComparison(snapshot: catalog, metadata: [a.url: game(), b.url: game(id: 0), c.url: game()],
                                           source: ssd, destination: nas)
        XCTAssertTrue(comparison.incomplete)
        XCTAssertEqual(Set(comparison.rows.map(\.difference)), [.ambiguous, .unknown])
        XCTAssertTrue(comparison.rows.compactMap(\.copy).isEmpty)
        XCTAssertNil(LibraryCopy(comparison, selection: [a.url]))
    }
}

extension NUPCoreTests {
    private func copyFixture(target: URL? = nil) throws -> (LibrarySnapshot, LibraryItemMetadata) {
        let archive = try packed(options: PackOptions(codec: .lz4b))
        let folder = root.appendingPathComponent("From", isDirectory: true)
        let file = folder.appendingPathComponent("Folder/Game.nup")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: archive.url, to: file)
        let destination = target ?? root.appendingPathComponent("To", isDirectory: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let snapshot = try LibraryScanner.scanFolders([folder, destination])
        let item = try LibraryMetadataReader.read(try XCTUnwrap(snapshot.entries.first).url, context: JobContext()).item
        return (snapshot, item)
    }

    private func plan(_ catalog: LibrarySnapshot, _ item: LibraryItemMetadata) throws -> LibraryCopy {
        let url = try XCTUnwrap(catalog.entries.first?.url)
        let destination = try XCTUnwrap(catalog.additionalFolders.first)
        let comparison = LibraryComparison(snapshot: catalog, metadata: [url: item],
                                           source: catalog.folder, destination: destination)
        XCTAssertEqual(comparison.rows.first?.difference, .missing)
        return try XCTUnwrap(LibraryCopy(comparison, selection: [url]))
    }

    func testLibraryCopyRejectsOfflineOverlappingUnknownStaleOrAmbiguousSelection() throws {
        let (catalog, item) = try copyFixture()
        let entry = try XCTUnwrap(catalog.entries.first)
        let destination = try XCTUnwrap(catalog.additionalFolders.first)
        let comparison = LibraryComparison(snapshot: catalog, metadata: [entry.url: item],
                                           source: catalog.folder, destination: destination)
        XCTAssertNil(LibraryCopy(comparison, selection: []))
        XCTAssertNil(LibraryCopy(comparison, selection: [entry.url, destination]))
        var offline = catalog
        offline.offlineFolders.insert(destination)
        let nested = catalog.folder.appendingPathComponent("Folder", isDirectory: true)
        let overlap = LibrarySnapshot(folder: catalog.folder, entries: [entry], warnings: [], additionalFolders: [nested])
        let partial = LibrarySnapshot(folder: catalog.folder, entries: [entry], warnings: [destination.path + " · scan"],
                                      additionalFolders: [destination])
        for snapshot in [offline, overlap, partial] {
            let pair = LibraryComparison(snapshot: snapshot, metadata: [entry.url: item], source: catalog.folder,
                                         destination: try XCTUnwrap(snapshot.additionalFolders.first))
            XCTAssertNil(LibraryCopy(pair, selection: [entry.url]))
        }
    }

    func testLibraryCopyChecksFreeSpaceAndChangedDestinationBeforeStaging() throws {
        let (catalog, item) = try copyFixture()
        let copy = try plan(catalog, item)
        XCTAssertEqual(copy.required, UInt64(try XCTUnwrap(item.revision).size))
        let scarce = JobContext(capacity: .init { _ in copy.required - 1 }, outputOperations: .init(rename: { _, _ in
            XCTFail("Must check total capacity before testing a rename")
        }))
        XCTAssertThrowsError(try copy.run(context: scarce))
        let newFile = copy.destination.appendingPathComponent("Another.nup")
        try Data([1, 2]).write(to: newFile)
        XCTAssertThrowsError(try copy.run(context: JobContext()))
        XCTAssertEqual(try Data(contentsOf: newFile), Data([1, 2]))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: copy.destination.path), ["Another.nup"])
    }

    func testLibraryCopyRejectsChangedSourceOrPendingJournalAndNeverRecoversIt() throws {
        let (catalog, item) = try copyFixture()
        let copy = try plan(catalog, item)
        let url = try XCTUnwrap(copy.items.first?.entry.url)
        let journal = MetadataTransaction.journals(for: url).pending
        try Data([3]).write(to: journal)
        XCTAssertEqual(try copy.run(context: JobContext()).outcome, .failed)
        XCTAssertEqual(try Data(contentsOf: journal), Data([3]))
        try fm.removeItem(at: journal)
        try Data([0]).write(to: url)
        XCTAssertEqual(try copy.run(context: JobContext()).outcome, .failed)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: copy.destination.path), [])
    }

    func testLibraryCopyRehashesOnlyOwnSMBStageAndRejectsTampering() throws {
        let archive = try packed()
        let original = try Data(contentsOf: archive.url)
        let offset = try XCTUnwrap(archive.files.first { $0.size > 0 }?.offset)
        let target = root.appendingPathComponent("new.nup")
        enum Change { case time, mode, payload, twice, local }
        for change in [Change.time, .mode, .payload, .twice, .local] {
            let job = JobContext(outputOperations: .init(isSMB: { _ in change != .local }))
            let stage = try StagedOutput(target: target, prefix: "copy", required: archive.fileSize, context: job)
            try stage.handle.write(contentsOf: original)
            try stage.finishWriting()
            var reads = 0
            func check() throws -> NUPArchive {
                try LibraryCopy.verifyStoredCopy(stage, size: archive.revision.size,
                                                 original: SHA256.hash(data: original), context: job) { handle in
                    let data = try readExactly(handle, original.count)
                    reads += 1
                    if reads == 1 && change == .payload {
                        let writer = try regularFile(stage.url, writable: true)
                        try writer.seek(toOffset: offset)
                        try writer.write(contentsOf: Data([original[Int(offset)] ^ 1]))
                        try writer.close()
                    }
                    if reads == 1 && change == .mode {
                        try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: stage.url.path)
                    } else if reads == 1 || change == .twice {
                        // Backdating before birth also moves the creation time on APFS.
                        // Simulate SMB publishing a later modification time only.
                        let time = Date().addingTimeInterval(Double(reads) * 10)
                        try fm.setAttributes([.modificationDate: time], ofItemAtPath: stage.url.path)
                    }
                    return SHA256.hash(data: data)
                }
            }
            if change == .time || change == .mode {
                let verified = try check()
                XCTAssertEqual(verified.revision, try FileRevision(at: stage.url))
            } else {
                XCTAssertThrowsError(try check())
            }
            XCTAssertEqual(reads, change == .local ? 1 : 2)
            XCTAssertFalse(fm.fileExists(atPath: target.path))
        }
    }

    func testLibraryCopyDoesNotPublishDamagedPayloadEvenWithMatchingBytes() throws {
        let (catalog, _) = try copyFixture()
        let entry = try XCTUnwrap(catalog.entries.first)
        let archive = try NUPArchive(url: entry.url)
        let offset = try XCTUnwrap(archive.files.first { $0.size > 0 }?.offset)
        var data = try Data(contentsOf: entry.url)
        data[Int(offset)] ^= 0x80
        try data.write(to: entry.url)
        let item = try LibraryMetadataReader.read(entry.url, context: JobContext()).item
        let copy = try plan(catalog, item)
        let report = try copy.run(context: JobContext())
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertTrue(report.copied.isEmpty)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: copy.destination.path), [])
        XCTAssertEqual(try Data(contentsOf: entry.url), data)
    }

    func testLibraryCopyLateConflictAndCancellationLeaveOtherFilesAlone() throws {
        let (catalog, item) = try copyFixture()
        let copy = try plan(catalog, item)
        let target = copy.destination.appendingPathComponent("Game.nup")
        let active = OSAllocatedUnfairLock(initialState: JobContext?.none)
        let cancelled = JobContext(outputOperations: .init(rename: { a, b in
            try TransactionJournal.nativeRename(a, b)
            active.withLock { $0?.cancel() }
        }))
        active.withLock { $0 = cancelled }
        defer { active.withLock { $0 = nil } }
        XCTAssertEqual(try copy.run(context: cancelled).outcome, .cancelled)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: copy.destination.path).isEmpty)
        let conflict = JobContext(outputOperations: .init(rename: { a, b in
            if b.path == target.path { try Data([4]).write(to: target, options: .withoutOverwriting) }
            try TransactionJournal.nativeRename(a, b)
        }))
        let report = try copy.run(context: conflict)
        XCTAssertEqual(report.outcome, .failed)
        XCTAssertEqual(try Data(contentsOf: target), Data([4]))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: copy.destination.path), ["Game.nup"])
    }

    private func checkLibraryRoundTrip(_ target: URL?) throws {
        let (catalog, item) = try copyFixture(target: target)
        let copy = try plan(catalog, item)
        let start = try XCTUnwrap(ProcessReading.current()).footprint
        let observed = OSAllocatedUnfairLock(initialState: start)
        let report = try copy.run(context: JobContext(meter: TransferMeter()) { _, _ in
            if let sample = ProcessReading.current() { observed.withLock { $0 = max($0, sample.footprint) } }
        })
        let end = try XCTUnwrap(ProcessReading.current()).footprint
        let largest = observed.withLock { max($0, end) }
        print("MEMORY LibraryCopy start \(start >> 20), max sampled \(largest >> 20), end \(end >> 20) MiB")
        XCTAssertLessThan(largest - start, 80 << 20)
        XCTAssertEqual(report.outcome, .success, report.failures.joined(separator: "\n"))
        let output = try XCTUnwrap(report.copied.first)
        let source = try XCTUnwrap(catalog.entries.first)
        XCTAssertEqual(try Data(contentsOf: output.url), try Data(contentsOf: source.url))
        let updated = catalog.addingCopies(report.copied)
        XCTAssertEqual(updated.entries.count, 2)
        let second = try LibraryMetadataReader.read(output.url, context: JobContext()).item
        let comparison = LibraryComparison(snapshot: updated, metadata: [source.url: item, output.url: second],
                                           source: copy.destination, destination: copy.source)
        XCTAssertEqual(comparison.rows.first?.difference, .matching)
        XCTAssertTrue(comparison.rows.compactMap(\.copy).isEmpty)
        XCTAssertThrowsError(try copy.run(context: JobContext()))
        let empty = root.appendingPathComponent("Back", isDirectory: true)
        try fm.createDirectory(at: empty, withIntermediateDirectories: false)
        let back = try LibraryScanner.scanFolders([copy.destination, empty])
        let verified = try plan(back, second).run(context: JobContext())
        XCTAssertEqual(verified.outcome, .success, verified.failures.joined(separator: "\n"))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(verified.copied.first?.url)), try Data(contentsOf: source.url))
    }

    func testLibraryCopyRoundTrip() throws { try checkLibraryRoundTrip(nil) }

    func testDelayedLibrarySelectionOnRequestedSMBFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("NUP_STUDIO_SMB_TEST_FOLDER")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
            .appendingPathComponent(".nup-library-refresh-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let target = root.appendingPathComponent("empty", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        let local = try packed(options: .init(name: "Refresh", publisher: "Studio", displayVersion: "1.0"))
        let bytes = try Data(contentsOf: local.url)
        let url = folder.appendingPathComponent("game.nup")
        try Data().write(to: url, options: .withoutOverwriting)
        _ = try LibraryScanner.scan(folder)
        // Closing a writer before a second reader on SSD12 can defer both
        // timestamps until after the library selection has already been made.
        let output = try regularFile(url, writable: true)
        Thread.sleep(forTimeInterval: 0.25)
        try output.write(contentsOf: bytes)
        try output.synchronize()
        let reader = try regularFile(url)
        XCTAssertEqual(try readExactly(reader, 128), local.header)
        try output.close()
        try reader.close()
        let archive = try NUPArchive(url: url)
        XCTAssertNotNil(archive.revision.smbContentID)
        let entry = LibraryEntry(url: url, relativePath: url.lastPathComponent, revision: archive.revision)
        var catalog = LibrarySnapshot(folder: folder, entries: [entry], warnings: [])
        catalog.additionalFolders = [target]
        let item = try LibraryMetadataReader.read(url, context: JobContext()).item
        let copy = try plan(catalog, item)
        let queue = ConversionSource(entry, cached: item)
        let naming = try LibraryNaming.prepare([entry], catalog: catalog, protected: [], context: JobContext())
        try archive.verify(deep: true, context: JobContext())
        let db = IntegrityHistory(url: root.appendingPathComponent("checks.sqlite"))
        let stamp = IntegrityHistory.Stamp(date: Date(), revision: archive.revision,
                                           header: archive.header, files: archive.files.count)
        XCTAssertTrue(db.save(stamp, for: url))
        Thread.sleep(forTimeInterval: 4.2)
        let current = try FileRevision(at: url)
        print("SMB library selection refreshed:", current != archive.revision)
        XCTAssertTrue(try stamp.matches(url))
        let checked = LibraryIntegrity.check([entry], history: db, context: JobContext())
        XCTAssertTrue(checked.items.first?.state == .passed || checked.items.first?.state == .skipped)
        XCTAssertEqual(db.last(url)?.revision, current)
        XCTAssertEqual(LibraryIntegrity.check([entry], history: db, context: JobContext()).items.first?.state, .skipped)
        try queue.validate()
        try ConversionSource(entry).validate()
        if current != queue.revision { XCTAssertThrowsError(try queue.validate(deleteOriginals: true)) }
        let converted = root.appendingPathComponent("converted.nup")
        let result = BatchConversion.run([.init(source: queue, destination: converted)], options: .init(codec: .raw),
                                         context: JobContext())
        XCTAssertEqual(result.errorCount, 0, result.items.first?.error ?? "")
        try NUPArchive(url: converted).verify(deep: true, context: JobContext())
        let report = try copy.run(context: JobContext())
        XCTAssertEqual(report.outcome, .success, report.failures.joined(separator: "\n"))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(report.copied.first?.url)), bytes)
        let renamed = LibraryNaming.apply(naming.rows(template: "{title}"), context: JobContext())
        let next = try XCTUnwrap(renamed.changes[url], renamed.rows.first?.reason ?? "")
        XCTAssertNotNil(renamed.records.first?.revision.smbContentID)
        let history = LibraryNaming.Batch(id: UUID(), date: Date(), records: renamed.records)
        let undo = try LibraryNaming.prepareUndo(history, catalog: LibraryScanner.scan(folder),
                                                 protected: [], context: JobContext())
        let restored = LibraryNaming.apply(undo.rows(template: ""), context: JobContext())
        XCTAssertEqual(restored.changes[next], url, restored.rows.first?.reason ?? "")
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testLibraryCopyRoundTripOnRequestedSMBFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("Set NUP_STUDIO_SMB_TEST_FOLDER for the two-way copy test.")
        }
        let target = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(".nup-compare-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: target) }
        try checkLibraryRoundTrip(target)
    }

    func testLibraryCopyPreflightRefreshOnRequestedSMBFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("NUP_STUDIO_SMB_TEST_FOLDER")
        }
        let target = URL(fileURLWithPath: path, isDirectory: true)
            .appendingPathComponent(".nup-inventory-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: target) }
        let (catalog, source) = try copyFixture(target: target)
        let entry = try XCTUnwrap(catalog.entries.first)
        let existing = target.appendingPathComponent("unrelated.nup")
        let local = root.appendingPathComponent("unrelated.nup")
        try write("unrelated/romfs/file", Data(repeating: 4, count: 8192))
        try NUPWriter.pack(source: root.appendingPathComponent("unrelated"), destination: local,
                           options: .init(titleID: "0400123456789000", name: "Unrelated"), context: JobContext())
        let bytes = try Data(contentsOf: local)
        try bytes.write(to: existing, options: .withoutOverwriting)
        // Save the comparison before an SMB enumeration refreshes the mode.
        let other = try LibraryMetadataReader.read(existing, context: JobContext()).item
        let revision = try XCTUnwrap(other.revision)
        XCTAssertNotNil(revision.smbContentID)
        let inventory = catalog.addingCopies([.init(url: existing, relativePath: existing.lastPathComponent, revision: revision)])
        let comparison = LibraryComparison(snapshot: inventory, metadata: [entry.url: source, existing: other],
                                           source: catalog.folder, destination: target)
        let plan = try XCTUnwrap(LibraryCopy(comparison, selection: [entry.url]))
        let report = try plan.run(context: JobContext())
        XCTAssertEqual(report.outcome, .success, report.failures.joined(separator: "\n"))
        XCTAssertEqual(try Data(contentsOf: existing), bytes)
        let output = target.appendingPathComponent(entry.name, isDirectory: false)
        XCTAssertEqual(report.copied.first?.url, output)
        try fm.removeItem(at: output)
        // Change just a metadata byte. The size and TOC hash stay the same.
        var changed = bytes
        let range = try XCTUnwrap(changed.range(of: Data("Unrelated".utf8)))
        changed[range.lowerBound] ^= 1
        try changed.write(to: existing)
        _ = try LibraryScanner.scan(target)
        XCTAssertThrowsError(try plan.run(context: JobContext()))
        XCTAssertFalse(fm.fileExists(atPath: output.path))
        XCTAssertEqual(try Data(contentsOf: existing), changed)
    }
}

extension NUPCoreTests {
    @MainActor func testOverviewAndLibraryComparisonRenderInThreeLanguages() async throws {
        let suite = "CompareView-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults, libraryCacheURL: root.appendingPathComponent("cache.sqlite"))
        let (snapshot, _) = try copyFixture()
        store.section = .library
        store.library = snapshot
        store.libraryMetadata.load(snapshot)
        defer { store.libraryMetadata.cancel() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 610),
                              styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.contentView = nil }
        for locale in [AppLanguage.de, .en, .ro] {
            let dashboard = LibraryOverview(store: store, metadata: store.libraryMetadata, library: snapshot,
                                            checks: .init(), show: { _ in }, compare: {})
            let overview = NSHostingView(rootView: dashboard.environment(\.appLanguage, locale).defaultAppStorage(defaults))
            window.contentView = overview
            try await Task.sleep(for: .milliseconds(80))
            overview.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(overview.fittingSize.width, 850)
            let page = LibraryComparisonView(library: snapshot, metadata: store.libraryMetadata, store: store)
            let comparison = NSHostingView(rootView: page.environment(\.appLanguage, locale).defaultAppStorage(defaults))
            window.contentView = comparison
            try await Task.sleep(for: .milliseconds(80))
            comparison.layoutSubtreeIfNeeded()
            XCTAssertEqual(comparison.fittingSize, NSSize(width: 850, height: 610))
        }
        XCTAssertFalse(window.isVisible)
    }

    @MainActor func testLibraryCopyUpdatesOnlyDestinationRowsAndPreservesSourceMetadata() async throws {
        let suite = "CopyJob-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults, libraryCacheURL: root.appendingPathComponent("cache.sqlite"))
        let (catalog, item) = try copyFixture()
        let copy = try plan(catalog, item)
        store.library = catalog
        store.libraryMetadata.load(catalog)
        let deadline = Date().addingTimeInterval(8)
        while store.libraryMetadata.loading && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let url = try XCTUnwrap(catalog.entries.first?.url)
        let id = try XCTUnwrap(store.libraryMetadata.items[url]?.id)
        store.perform(.localized("Bibliotheken abgleichen"), transfer: true) { context in
            let report = try copy.run(context: context)
            return JobResult(message: report.message, libraryCopy: report)
        }
        try await waitForWorkspaceJob(store)
        XCTAssertEqual(store.outcome, .success)
        XCTAssertEqual(store.copyReport?.copied.count, 1)
        XCTAssertEqual(store.library?.entries.count, 2)
        while store.libraryMetadata.loading && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.libraryMetadata.items.count, 2)
        XCTAssertEqual(store.libraryMetadata.items[url]?.id, id)
    }
}

extension NUPCoreTests {
    func testLibraryCopyBatchInsufficientSpaceAndStaleItemAreHandledIndependently() throws {
        let (old, _) = try copyFixture()
        let destination = try XCTUnwrap(old.additionalFolders.first)
        let next = old.folder.appendingPathComponent("New.nup")
        try NUPWriter.pack(source: root.appendingPathComponent("dump"), destination: next,
                           options: PackOptions(titleID: "0100123456789000", codec: .raw), context: JobContext())
        let catalog = try LibraryScanner.scanFolders(old.folders)
        var items = [URL: LibraryItemMetadata]()
        for entry in catalog.entries { items[entry.url] = try LibraryMetadataReader.read(entry.url, context: JobContext()).item }
        let selection = Set(items.keys)
        let comparison = LibraryComparison(snapshot: catalog, metadata: items, source: old.folder, destination: destination)
        let plan = try XCTUnwrap(LibraryCopy(comparison, selection: selection))
        XCTAssertEqual(plan.items.count, 2)
        let total = plan.items.reduce(UInt64(0)) { $0 + UInt64($1.revision.size) }
        XCTAssertEqual(plan.required, total)
        XCTAssertThrowsError(try plan.run(context: JobContext(capacity: .init { _ in total - 1 })))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: destination.path).isEmpty)
        let stale = plan.items[0].entry.url
        try Data([1]).write(to: stale)
        let report = try plan.run(context: JobContext())
        XCTAssertEqual(report.outcome, .warning)
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertEqual(report.copied.map(\.name), [plan.items[1].entry.name])
        XCTAssertEqual(try Data(contentsOf: stale), Data([1]))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: destination.path), [plan.items[1].entry.name])
    }

    func testLibraryCopyRejectsNameClashesAndLocalMountPointForMissingNAS() throws {
        let (snapshot, item) = try copyFixture()
        let source = try XCTUnwrap(snapshot.entries.first)
        let target = try XCTUnwrap(snapshot.additionalFolders.first)
        var missing = snapshot
        missing.networkFolders = [target]
        let expectedNAS = try plan(missing, item)
        XCTAssertThrowsError(try expectedNAS.run(context: JobContext()))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: target.path).isEmpty)
        let existing = target.appendingPathComponent("game.NUP")
        try fm.copyItem(at: source.url, to: existing)
        let updated = try LibraryScanner.scanFolders(snapshot.folders)
        let current = try XCTUnwrap(updated.entries.first { $0.url != source.url })
        var another = try LibraryMetadataReader.read(current.url, context: JobContext()).item
        another.titleID = 100
        let comparison = LibraryComparison(snapshot: updated, metadata: [source.url: item, current.url: another],
                                           source: snapshot.folder, destination: target)
        XCTAssertTrue(comparison.rows.contains { $0.nameConflict })
        XCTAssertNil(LibraryCopy(comparison, selection: [source.url]))
    }
}
