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

    func testLibraryBatchAppliesOnlyCheckedNUPAndSelectedField() throws {
        let first = try libraryBatchFile("A")
        let second = try libraryBatchFile("B")
        let before = try Data(contentsOf: second.url)
        let batch = LibraryMetadataBatch.check(try LibraryScanner.scan(root).entries, context: JobContext())
        let item = try XCTUnwrap(batch.items.first)
        let policy = LibraryMetadataBatch.Policy.missing([.version])
        let preview = try LibraryMetadataBatch.validatedReport(item, policy: policy, context: JobContext())
        XCTAssertEqual(preview.metadataRepairs.count, 2)
        for package in first.packages {
            var expected = package.metadata
            expected[4] = Data("2.0".utf8)
            XCTAssertEqual(preview.metadataRepairs[package.id], expected)
        }
        XCTAssertTrue(batch.repair(opened: nil, selected: [], context: JobContext()).updates.isEmpty)
        XCTAssertTrue(batch.repair(opened: nil, policy: .missing([]), context: JobContext()).updates.isEmpty)
        // Rechecking the proposal under the write lock must reject a different field mask.
        XCTAssertThrowsError(try ArchiveRepair.apply(preview, metadataPolicy: .missing([.publisher])))
        try first.revision.requireCurrent(at: first.url)
        let result = batch.repair(opened: first, selected: [item.id], policy: policy, context: JobContext())
        XCTAssertEqual(result.batch.items.map(\.state), [.repaired, .ready])
        XCTAssertEqual(Array(result.updates.keys), [item.id])
        let saved = try NUPArchive(url: first.url)
        for package in saved.packages {
            XCTAssertEqual(package.metadata, preview.metadataRepairs[package.id])
        }
        XCTAssertEqual(try Data(contentsOf: second.url), before)
        let next = result.batch.repair(opened: nil, policy: .missing([.publisher]), context: JobContext())
        XCTAssertEqual(next.batch.repairedCount, 2)
        for package in try NUPArchive(url: second.url).packages {
            var expected = second.packages[package.id].metadata
            expected[6] = Data("Studio".utf8)
            XCTAssertEqual(package.metadata, expected)
        }
    }

    func testLibraryBatchDefaultProtectsCustomArtworkAndFullRepairRequiresOptIn() throws {
        let original = try libraryBatchFile("Custom")
        let custom = try libraryCoverPNG(size: 40, red: 0.9)
        var fields = original.packages[1].metadata
        fields[3] = custom
        fields[10] = try MetadataCodec.localizedData(["en-us": custom])
        let archive = try original.applyEdits(.init(metadata: [1: fields]))
        let batch = LibraryMetadataBatch.check(try LibraryScanner.scan(root).entries, context: JobContext())
        let item = try XCTUnwrap(batch.items.first)
        XCTAssertFalse(item.eligible(for: .missing([.cover])))
        let preview = try LibraryMetadataBatch.validatedReport(item, context: JobContext())
        XCTAssertNil(preview.metadataRepairs[0]?[3])
        XCTAssertEqual(preview.metadataRepairs[1]?[3], custom)
        XCTAssertEqual(preview.metadataRepairs[1]?[10], fields[10])
        let saved = try XCTUnwrap(batch.repair(opened: archive, context: JobContext()).opened)
        XCTAssertEqual(saved.packages[1].metadata[3], custom)
        XCTAssertEqual(saved.packages[1].metadata[10], fields[10])
        XCTAssertEqual(saved.packages[1].metadata[6], Data("Studio".utf8))
        let remaining = LibraryMetadataBatch.check(try LibraryScanner.scan(root).entries, context: JobContext())
        let next = try XCTUnwrap(remaining.items.first)
        XCTAssertFalse(next.eligible(for: .standard))
        XCTAssertTrue(next.eligible(for: .full))
        XCTAssertTrue(remaining.repair(opened: saved, context: JobContext()).updates.isEmpty)
        try saved.revision.requireCurrent(at: saved.url)
        let full = try LibraryMetadataBatch.validatedReport(next, policy: .full, context: JobContext())
        XCTAssertNotEqual(full.metadataRepairs[1]?[3], custom)
        let completed = try XCTUnwrap(remaining.repair(opened: saved, policy: .full, context: JobContext()).opened)
        XCTAssertEqual(completed.packages[1].metadata, full.metadataRepairs[1])
        try completed.verify(deep: true, context: JobContext())
    }

    func testLibraryBatchTitlesPreserveLocalizedOverridesAndRejectStaleSelection() throws {
        let original = try libraryBatchFile("Names")
        let translation = Data("Eigener Titel".utf8)
        var fields = original.packages[0].metadata
        fields[5] = nil
        fields[9] = try MetadataCodec.localizedData(["de": translation])
        let archive = try original.applyEdits(.init(metadata: [0: fields]))
        let batch = LibraryMetadataBatch.check(try LibraryScanner.scan(root).entries, context: JobContext())
        let item = try XCTUnwrap(batch.items.first)
        let policy = LibraryMetadataBatch.Policy.missing([.title])
        let preview = try LibraryMetadataBatch.validatedReport(item, policy: policy, context: JobContext())
        let changed = try XCTUnwrap(preview.metadataRepairs[0])
        XCTAssertEqual(changed[5], Data("Names".utf8))
        XCTAssertEqual(try MetadataCodec.localized(XCTUnwrap(changed[9]))["de"], translation)
        XCTAssertEqual(changed[501], fields[501])
        XCTAssertEqual(preview.metadataRepairs[1]?[5], Data("Manual".utf8))
        XCTAssertNil(changed[2])
        XCTAssertNil(changed[3])
        XCTAssertNil(changed[4])
        XCTAssertNil(changed[6])
        fields[5] = Data("External".utf8)
        let later = try archive.applyEdits(.init(metadata: [0: fields]))
        let result = batch.repair(opened: nil, selected: [item.id], policy: policy, context: JobContext())
        XCTAssertEqual(result.batch.items.first?.state, .failed)
        try later.revision.requireCurrent(at: later.url)
    }

    func testLibraryBatchNeverPartiallyReassignsLegacyFields() throws {
        let npdm = repairNPDM(0x0400BD002562A000)
        var nacp = Data(count: ApplicationControl.size)
        nacp.put(Data("Legacy".utf8), at: 0)
        nacp.put(Data("Studio".utf8), at: 0x200)
        nacp.put(Data("2.0".utf8), at: 0x3060)
        try write("legacy/base/exefs/main.npdm", npdm)
        try write("legacy/base/control.nacp", nacp)
        try write("legacy/base/romfs/sample", Data(repeating: 1, count: 4096))
        let url = root.appendingPathComponent("legacy.nup")
        try NUPWriter.pack(source: root.appendingPathComponent("legacy"), destination: url, options: .init(), context: JobContext())
        let legacy = try MetadataTransaction.update(archive: NUPArchive(url: url), package: 0,
            metadata: [0: npdm, 1: nacp], context: JobContext())
        let batch = LibraryMetadataBatch.check(try LibraryScanner.scan(root).entries, context: JobContext())
        let item = try XCTUnwrap(batch.items.first)
        XCTAssertTrue(item.eligible(for: .full), item.detail)
        XCTAssertFalse(item.eligible(for: .standard))
        XCTAssertTrue(batch.repair(opened: legacy, context: JobContext()).updates.isEmpty)
        try legacy.revision.requireCurrent(at: url)
        let full = try XCTUnwrap(batch.repair(opened: legacy, policy: .full, context: JobContext()).opened)
        XCTAssertNil(full.packages[0].metadata[0])
        XCTAssertEqual(full.packages[0].metadata[1], npdm)
        XCTAssertEqual(full.packages[0].metadata[2], nacp)
    }

    func testLibraryBatchRejectsStalePreviewAndContinuesAfterDisconnection() throws {
        let first = try libraryBatchFile("a")
        let second = try libraryBatchFile("b")
        let third = try libraryBatchFile("c")
        let batch = LibraryMetadataBatch.check(try LibraryScanner.scan(root).entries, context: JobContext())
        let item = try XCTUnwrap(batch.items.first)
        let approved = try LibraryMetadataBatch.validatedReport(item, context: JobContext())
        XCTAssertEqual(approved.metadataRepairs.count, 2)
        var fields = first.packages[0].metadata
        fields[5] = Data("Changed externally".utf8)
        let changed = try first.applyEdits(.init(metadata: [0: fields]))
        XCTAssertThrowsError(try LibraryMetadataBatch.validatedReport(item, context: JobContext()))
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

    @MainActor func testWarningOpensLatestUpdateAndPreservesDraftUntilApply() async throws {
        let first = try libraryBatchFile("First")
        let second = try libraryBatchFile("Second")
        let before = try Data(contentsOf: first.url)
        let other = try Data(contentsOf: second.url)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        store.library = try LibraryScanner.scan(root)
        store.section = .library
        store.requestLibraryMetadata(first.url)
        try await finishLibraryJob(store)
        XCTAssertEqual(store.archive?.url, first.url)
        XCTAssertEqual(store.section, .archive)
        XCTAssertTrue(store.showingArchiveMetadata)
        XCTAssertNil(store.repairReport)
        XCTAssertEqual(store.packageIndex, 1)
        store.editDraft?.packages[1].displayVersion = "2.1"
        store.section = .library
        store.requestLibraryMetadata(first.url)
        XCTAssertFalse(store.busy)
        XCTAssertNil(store.pendingNavigation)
        XCTAssertEqual(store.editDraft?.packages[1].displayVersion, "2.1")
        store.section = .library
        store.requestLibraryMetadata(second.url)
        XCTAssertNotNil(store.pendingNavigation)
        XCTAssertEqual(store.archive?.url, first.url)
        XCTAssertEqual(try Data(contentsOf: first.url), before)
        store.applyAndContinue()
        try await finishLibraryJob(store)
        XCTAssertEqual(store.archive?.url, second.url)
        XCTAssertTrue(store.showingArchiveMetadata)
        XCTAssertEqual(try Data(contentsOf: second.url), other)
        let saved = try NUPArchive(url: first.url)
        XCTAssertEqual(saved.packages[1].metadata[4], Data("2.1".utf8))
        XCTAssertEqual(saved.packages[0].metadata, first.packages[0].metadata)
        XCTAssertEqual(LibraryMetadataReader.editorPackage(in: saved.packages), 0)
        XCTAssertTrue(LibraryMetadataReader.metadata(from: saved.packages).item.hasDisplayVersion)
    }

    @MainActor func testAutoFillFromNUPStagesOnlyMissingFieldsAndSavesOnApply() async throws {
        let game = try libraryBatchFile("Auto")
        let original = try Data(contentsOf: game.url)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        store.library = try LibraryScanner.scan(root)
        store.section = .library
        store.requestLibraryMetadata(game.url, action: .fillFromArchive)
        try await finishLibraryJob(store)
        XCTAssertTrue(store.showingArchiveMetadata)
        XCTAssertEqual(store.packageIndex, 1)
        let draft = try XCTUnwrap(store.editDraft)
        XCTAssertEqual(draft.packages[0].name, "Manual")
        XCTAssertEqual(draft.packages[0].publisher, "Studio")
        XCTAssertNotNil(draft.packages[0].icon)
        XCTAssertTrue(draft.packages[0].displayVersion.isEmpty)
        XCTAssertEqual(draft.packages[1].displayVersion, "2.0")
        XCTAssertTrue(store.canApplyEdits)
        XCTAssertTrue(store.status.text(in: .en).contains("Added to draft"))
        XCTAssertEqual(try Data(contentsOf: game.url), original)
        store.applyEdits()
        try await finishLibraryJob(store)
        let saved = try NUPArchive(url: game.url)
        let info = LibraryMetadataReader.metadata(from: saved.packages).item
        XCTAssertFalse(info.canCorrectMetadata)
        XCTAssertEqual(saved.packages[0].metadata[501], Data([1, 9, 7]))
        XCTAssertEqual(saved.uuid, game.uuid)
        XCTAssertEqual(saved.files.map(\.offset), game.files.map(\.offset))
        var again = ArchiveEditDraft(archive: saved)
        XCTAssertNil(try again.fillMissingLibraryMetadata(context: JobContext()).package)
        XCTAssertFalse(again.hasChanges)
    }

    @MainActor func testAutoFillPreservesSameDraftAndDefersSwitchToOtherGame() async throws {
        let game = try libraryBatchFile("First")
        let other = try libraryBatchFile("Second")
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        store.library = try LibraryScanner.scan(root)
        store.requestLibraryMetadata(game.url)
        try await finishLibraryJob(store)
        store.editDraft?.packages[0].publisher = "Custom"
        let icon = try libraryCoverPNG(size: 32)
        store.editDraft?.packages[0].icon = icon
        store.section = .library
        store.requestLibraryMetadata(game.url, action: .fillFromArchive)
        try await finishLibraryJob(store)
        XCTAssertEqual(store.editDraft?.packages[0].publisher, "Custom")
        XCTAssertEqual(store.editDraft?.packages[0].icon, icon)
        XCTAssertEqual(store.editDraft?.packages[1].displayVersion, "2.0")
        store.section = .library
        store.requestLibraryMetadata(other.url, action: .fillFromArchive)
        XCTAssertNotNil(store.pendingNavigation)
        store.discardAndContinue()
        try await finishLibraryJob(store)
        XCTAssertEqual(store.archive?.url, other.url)
        XCTAssertEqual(store.editDraft?.packages[0].publisher, "Studio")
        try game.revision.requireCurrent(at: game.url)
        try other.revision.requireCurrent(at: other.url)
    }

    func testAutoFillDoesNotGuessWhenSourcesAreMissingOrStale() throws {
        let game = try libraryBatchFile("None", controls: false)
        var draft = ArchiveEditDraft(archive: game)
        XCTAssertNil(try draft.fillMissingLibraryMetadata(context: JobContext()).package)
        XCTAssertFalse(draft.hasChanges)
        let cancelled = JobContext()
        cancelled.cancel()
        XCTAssertThrowsError(try draft.fillMissingLibraryMetadata(context: cancelled))
        try Data([1, 2, 3]).write(to: game.url, options: .atomic)
        XCTAssertThrowsError(try draft.fillMissingLibraryMetadata(context: JobContext()))
        XCTAssertFalse(draft.hasChanges)
    }

    @MainActor func testWarningRejectsOfflineAndUnknownEntries() throws {
        let game = try libraryBatchFile("Offline")
        var entry = LibraryEntry(url: game.url, relativePath: game.url.lastPathComponent, revision: game.revision)
        entry.isOffline = true
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        store.library = LibrarySnapshot(folder: root, entries: [entry], warnings: [])
        store.requestLibraryMetadata(game.url)
        store.requestLibraryMetadata(root.appendingPathComponent("unknown.nup"))
        XCTAssertFalse(store.busy)
        XCTAssertNil(store.archive)
    }

    func testWarningOnlyOffersEditingForEditableFields() {
        var item = LibraryItemMetadata(title: "Game", hasCover: true)
        item.includesGame = true
        item.hasDisplayVersion = true
        item.hasPublisher = true
        XCTAssertTrue(item.missingMetadata)
        XCTAssertFalse(item.canCorrectMetadata)
        item.hasPublisher = false
        XCTAssertTrue(item.canCorrectMetadata)
        item.notice = "Read error"
        XCTAssertFalse(item.canCorrectMetadata)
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

extension NUPCoreTests {
    func testDelayedSMBArchiveAndMetadataOnRequestedSMBFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("NUP_STUDIO_SMB_TEST_FOLDER")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
            .appendingPathComponent(".nup-snapshot-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let local = try libraryBatchFile("Source")
        let bytes = try Data(contentsOf: local.url)
        let url = folder.appendingPathComponent("new.nup")
        try Data().write(to: url, options: .withoutOverwriting)
        _ = try LibraryScanner.scan(folder)
        let output = try regularFile(url, writable: true)
        Thread.sleep(forTimeInterval: 0.25)
        try output.write(contentsOf: bytes)
        try output.synchronize()
        let reader = try regularFile(url)
        XCTAssertEqual(try readExactly(reader, 128), local.header)
        try output.close()
        try reader.close()

        let source = try NUPArchive(url: url)
        let entry = LibraryEntry(url: url, relativePath: url.lastPathComponent, revision: source.revision)
        let batch = LibraryMetadataBatch.check([entry], context: JobContext())
        let approval = try XCTUnwrap(batch.items.first)
        XCTAssertEqual(batch.readyCount, 1)
        XCTAssertNotNil(source.revision.smbContentID)
        XCTAssertEqual(try FileRevision(at: url), source.revision)
        Thread.sleep(forTimeInterval: 4.2)
        let refreshed = try NUPArchive(url: url)
        print("SMB document attributes refreshed:", refreshed.revision != source.revision)
        XCTAssertTrue(refreshed.revision.matchesSMBArchive(source.revision))
        let job = JobContext()
        let (control, _) = try ApplicationControl.read(from: source, package: 0, context: job)
        XCTAssertEqual(control.name, "Source")
        let art = try ArchiveArtwork.preview(archive: source, draft: ArchivePackageDraft(source.packages[0]), donor: nil)
        XCTAssertNil(art.notice)
        _ = try LibraryMetadataBatch.validatedReport(approval, context: job)
        let extracted = root.appendingPathComponent("unpacked")
        try source.extractAll(destination: extracted, context: job)
        XCTAssertEqual(try Data(contentsOf: extracted.appendingPathComponent("base/romfs/data")), Data(repeating: 8, count: 4096))
        let converted = try source.converted(to: root.appendingPathComponent("converted.nup"), options: .init(codec: .raw), context: job)
        try converted.verify(deep: true, context: job)
        var fields = source.packages[0].metadata
        fields[5] = Data("Edited".utf8)
        let saved = try source.saveEditsAs(.init(metadata: [0: fields]), destination: root.appendingPathComponent("saved.nup"), context: job)
        try saved.verify(deep: true, context: job)
        XCTAssertEqual(saved.packages[0].metadata, fields)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        let updated = try source.applyEdits(.init(metadata: [0: fields]))
        XCTAssertEqual(updated.packages[0].metadata, fields)
        try updated.verify(deep: true, context: job)
    }

    func testSMBRefreshRejectsSameLengthChangesOnRequestedSMBFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("NUP_STUDIO_SMB_TEST_FOLDER")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
            .appendingPathComponent(".nup-guard-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let local = try packed(options: .init(name: "Original"))
        let original = try Data(contentsOf: local.url)
        let payload = try XCTUnwrap(local.files.first { $0.name == "raw.bin" })
        let title = try XCTUnwrap(original.range(of: Data("Original".utf8)))
        for (i, offset) in [Int(payload.offset), title.lowerBound].enumerated() {
            let url = folder.appendingPathComponent("guard-\(i).nup")
            try original.write(to: url, options: .withoutOverwriting)
            let archive = try NUPArchive(url: url)
            let stamp = IntegrityHistory.Stamp(date: Date(), revision: archive.revision, header: archive.header, files: archive.files.count)
            var changed = original
            changed[offset] ^= 1
            Thread.sleep(forTimeInterval: 0.1)
            let handle = try regularFile(url, writable: true)
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: Data([changed[offset]]))
            try handle.synchronize()
            try handle.close()
            _ = try LibraryScanner.scan(folder)
            let now = try NUPArchive(url: url)
            XCTAssertEqual(now.header, archive.header)
            XCTAssertEqual(now.revision.size, archive.revision.size)
            XCTAssertEqual(now.revision.inode, archive.revision.inode)
            XCTAssertEqual(now.revision.smbContentID == archive.revision.smbContentID, i == 0)
            XCTAssertNotEqual(now.revision, archive.revision)
            XCTAssertFalse(try stamp.matches(url))
            XCTAssertThrowsError(try archive.revision.revalidated(at: url, context: JobContext()))
            var fields = archive.packages[0].metadata
            fields[5] = Data("Edited".utf8)
            XCTAssertThrowsError(try archive.applyEdits(.init(metadata: [0: fields])))
            XCTAssertEqual(try Data(contentsOf: url), changed)
        }
    }
}
