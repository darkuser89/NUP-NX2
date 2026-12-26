import SwiftUI
import XCTest
@testable import NUPStudio

extension NUPCoreTests {
    private func libraryBatchFile(_ name: String, missing: Bool = true, controls: Bool = true) throws -> NUPArchive {
        var nacp = Data(count: ApplicationControl.size)
        nacp.put(Data(name.utf8), at: 0)
        nacp.put(Data("Studio".utf8), at: 0x200)
        nacp.put(Data("2.0".utf8), at: 0x3060)
        for package in ["base", "updates/2"] {
            try write("\(name)/\(package)/romfs/data", Data(repeating: 8, count: 4096))
            if controls {
                try write("\(name)/\(package)/control/control.nacp", nacp)
                try write("\(name)/\(package)/control/icon_AmericanEnglish.dat", libraryCoverPNG(size: 64))
            }
        }
        let url = root.appendingPathComponent(name + ".nup")
        try NUPWriter.pack(source: root.appendingPathComponent(name), destination: url, options: .init(), context: JobContext())
        let archive = try NUPArchive(url: url)
        guard missing else { return archive }
        let fields: [UInt16: Data] = [5: Data("Manual".utf8), 501: Data([1, 9, 7])]
        return try archive.applyEdits(.init(metadata: [0: fields, 1: fields]))
    }

    func testLibraryBatchChecksWithoutWritingThenRepairsOnlyMetadata() throws {
        let a = try libraryBatchFile("a"), b = try libraryBatchFile("b")
        let clean = try libraryBatchFile("clean", missing: false)
        let noSource = try libraryBatchFile("none", controls: false)
        let structure = try libraryBatchFile("structure")
        var bytes = try Data(contentsOf: structure.url)
        bytes[80] ^= 1
        try bytes.write(to: structure.url)
        let broken = try write("damaged.nup", Data([255]))
        let entries = try LibraryScanner.scan(root).entries
        let before = try entries.map { try Data(contentsOf: $0.url) }
        let batch = LibraryMetadataBatch.check(entries + [entries[0]], context: JobContext())
        XCTAssertEqual(batch.items.map(\.state), [.ready, .ready, .current, .failed, .unavailable, .unavailable])
        XCTAssertEqual(try entries.map { try Data(contentsOf: $0.url) }, before)
        let result = batch.repair(opened: b, context: JobContext())
        XCTAssertEqual(result.batch.repairedCount, 2)
        XCTAssertEqual(result.updates.count, 2)
        XCTAssertEqual(result.opened?.revision.inode, b.revision.inode)
        for original in [a,b] {
            let after = try NUPArchive(url: original.url)
            XCTAssertEqual(after.files.map(\.offset), original.files.map(\.offset))
            XCTAssertEqual(after.uuid, original.uuid)
            XCTAssertEqual(after.revision.inode, original.revision.inode)
            for package in after.packages {
                XCTAssertEqual(package.metadata[5], Data("Manual".utf8))
                XCTAssertEqual(package.metadata[6], Data("Studio".utf8))
                XCTAssertEqual(package.metadata[501], Data([1, 9, 7]))
                XCTAssertNotNil(package.metadata[3])
                XCTAssertNotNil(package.metadata[10])
            }
            try after.verify(deep: true, context: JobContext())
        }
        try clean.revision.requireCurrent(at: clean.url)
        try noSource.revision.requireCurrent(at: noSource.url)
        XCTAssertEqual(try Data(contentsOf: structure.url), bytes)
        XCTAssertEqual(try Data(contentsOf: broken), Data([255]))
        XCTAssertEqual(LibraryMetadataBatch.check(entries, context: JobContext()).readyCount, 0)
    }

    func testLibraryBatchRejectsStalePreviewAndContinuesAfterDisconnection() throws {
        let first = try libraryBatchFile("a")
        let second = try libraryBatchFile("b")
        let third = try libraryBatchFile("c")
        let batch = LibraryMetadataBatch.check(try LibraryScanner.scan(root).entries, context: JobContext())
        var fields = first.packages[0].metadata
        fields[5] = Data("Changed externally".utf8)
        let changed = try first.applyEdits(.init(metadata: [0: fields]))
        try fm.moveItem(at: second.url, to: root.appendingPathComponent("disconnected"))
        let result = batch.repair(opened: nil, context: JobContext())
        XCTAssertEqual(result.batch.items.map(\.state), [.failed, .failed, .repaired])
        try changed.revision.requireCurrent(at: changed.url)
        XCTAssertFalse(fm.fileExists(atPath: second.url.path))
        XCTAssertTrue(try XCTUnwrap(NUPArchive(url: third.url).packages.first).metadata[3] != nil)
    }

    func testLibraryBatchCancellationRetainsCompletedItemsOnly() throws {
        let first = try libraryBatchFile("a")
        let second = try libraryBatchFile("b")
        let entries = try LibraryScanner.scan(root).entries
        let cancelled = JobContext()
        cancelled.cancel()
        let early = LibraryMetadataBatch.check(entries, context: cancelled)
        XCTAssertTrue(early.cancelled)
        XCTAssertTrue(early.items.isEmpty)
        let batch = LibraryMetadataBatch.check(entries, context: JobContext())
        final class Box: @unchecked Sendable { weak var job: JobContext? }
        let box = Box()
        let job = JobContext { fraction, _ in if fraction >= 0.5 { box.job?.cancel() } }
        box.job = job
        let result = batch.repair(opened: first, context: job)
        XCTAssertTrue(result.batch.cancelled)
        XCTAssertEqual(result.batch.items.map(\.state), [.repaired, .ready])
        XCTAssertEqual(result.updates.count, 1)
        try second.revision.requireCurrent(at: second.url)
        let resumed = result.batch.repair(opened: nil, context: JobContext())
        XCTAssertEqual(resumed.batch.repairedCount, 2)
        try XCTUnwrap(result.opened).revision.requireCurrent(at: first.url)
    }

    @MainActor private func finishLibraryJob(_ store: WorkspaceStore) async throws {
        let deadline = Date().addingTimeInterval(8)
        while store.busy {
            if Date() > deadline { throw NUPError("Timeout") }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(store.error)
    }

    @MainActor func testLibraryBatchScrollPositionSurvivesOpeningArchive() async throws {
        _ = NSApplication.shared
        let game = try libraryBatchFile("Game 42", missing: false)
        let entries = (0..<80).map { number -> LibraryEntry in
            let file = root.appendingPathComponent("Game \(number).nup")
            return LibraryEntry(url: file, relativePath: file.lastPathComponent, revision: game.revision)
        }
        func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView,
               let document = scroll.documentView, document.frame.height > 1300 { return scroll }
            for child in view.subviews {
                if let match = scrollView(in: child) { return match }
            }
            return nil
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for covers in [false, true] {
            defaults.set(covers, forKey: "libraryShowsCovers")
            let store = WorkspaceStore(defaults: defaults)
            store.library = LibrarySnapshot(folder: root, entries: entries, warnings: [])
            store.section = .library
            let host = NSHostingView(rootView: WorkspaceDetail(store: store).defaultAppStorage(defaults))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 938, height: 630),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let scroll = try XCTUnwrap(scrollView(in: host), "covers = \(covers)")
            let table = scroll.documentView as? NSTableView
            XCTAssertEqual(table == nil, covers)
            table?.selectRowIndexes(IndexSet(integer: 42), byExtendingSelection: false)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 2440))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(60))
            let offset = scroll.contentView.bounds.minY
            XCTAssertGreaterThan(offset, 800)
            store.open(game.url)
            try await finishLibraryJob(store)
            XCTAssertEqual(store.section, .archive)
            host.layoutSubtreeIfNeeded()
            // Reproduce a relayout that moves the hidden clip by one grid gap
            // even on macOS releases where the native offset normally survives.
            scroll.contentView.scroll(to: NSPoint(x: 0, y: offset - 14))
            scroll.reflectScrolledClipView(scroll.contentView)
            store.section = .library
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            let restored = try XCTUnwrap(scrollView(in: host))
            XCTAssertTrue(scroll === restored)
            XCTAssertEqual(restored.contentView.bounds.minY, offset, accuracy: 2, "covers = \(covers)")
            if let table { XCTAssertEqual(table.selectedRow, 42) }
        }
    }

    @MainActor func testLibraryBatchSelectionRefreshAndPendingDraft() async throws {
        let current = try libraryBatchFile("open")
        let other = try libraryBatchFile("unselected")
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        let library = try LibraryScanner.scan(root)
        let selected = try XCTUnwrap(library.entries.first)
        store.section = .library
        store.library = library
        store.libraryMetadata.load(library)
        store.archive = current
        store.editDraft = ArchiveEditDraft(archive: current)
        store.editDraft?.packages[0].name = "My draft"
        store.checkLibraryMetadata([selected])
        try await finishLibraryJob(store)
        XCTAssertEqual(store.metadataBatch?.readyCount, 1)
        XCTAssertFalse(store.canReceiveFiles)
        store.repairLibraryMetadata()
        XCTAssertFalse(store.busy)
        XCTAssertEqual(store.editDraft?.packages[0].name, "My draft")
        try current.revision.requireCurrent(at: current.url)
        store.discardEdits()
        store.repairLibraryMetadata()
        try await finishLibraryJob(store)
        XCTAssertEqual(store.metadataBatch?.repairedCount, 1)
        XCTAssertEqual(store.section, .library)
        XCTAssertEqual(store.editDraft?.packages[0].publisher, "Studio")
        XCTAssertEqual(store.libraryMetadata.items[selected.url]?.revision, store.archive?.revision)
        XCTAssertNotNil(store.libraryMetadata.cover(for: selected.url))
        XCTAssertEqual(store.library?.entries.first?.size, store.archive?.revision.size)
        try other.revision.requireCurrent(at: other.url)
        store.libraryMetadata.cancel()
    }
}
