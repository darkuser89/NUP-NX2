import XCTest
@testable import NUPStudio

extension NUPCoreTests {
    private func trailingTOCFixture(emptyFiles: Int = 0) throws -> URL {
        var options = PackOptions(); options.name = "Trailing TOC"
        let original: NUPArchive
        if emptyFiles > 0 {
            for index in 0..<emptyFiles { try write("empty-dump/romfs/\(index).bin", Data()) }
            let url = root.appendingPathComponent("game.nup")
            try NUPWriter.pack(source: root.appendingPathComponent("empty-dump"), destination: url, options: options, context: JobContext())
            original = try NUPArchive(url: url)
        } else { original = try packed(options: options) }
        let bytes = try Data(contentsOf: original.url)
        var result = original.header, toc = original.toc
        for package in original.packages where package.metaSize > 0 {
            while result.count % 16 != 0 { result.append(0) }
            toc.put(UInt64(result.count), at: 48 + package.id * 64 + 32, width: 8)
            result.append(try bytes.bytes(Int(package.metaOffset), package.metaSize))
        }
        var moved: [UInt64: UInt64] = [:]
        let files = 48 + original.packages.count * 64 + original.directories.count * 24
        for (index, file) in original.files.enumerated() where file.storedSize > 0 {
            if moved[file.offset] == nil {
                while result.count % 16 != 0 { result.append(0) }
                moved[file.offset] = UInt64(result.count)
                result.append(try bytes.bytes(Int(file.offset), Int(file.storedSize)))
            }
            toc.put(moved[file.offset]!, at: files + index * 80 + 16, width: 8)
        }
        while result.count % 16 != 0 { result.append(0) }
        let tocOffset = result.count
        result.append(toc)
        result.put(UInt64(tocOffset), at: 8, width: 8)
        result.put(toc.sha256, at: 24)
        result.put(UInt64(result.count), at: 56, width: 8)
        result.put(UInt64(result.count + 12345), at: 64, width: 8)
        let url = root.appendingPathComponent("trailing-toc.nup")
        try result.write(to: url)
        return url
    }

    func testTrailingTOCOpensReadOnlyVerifiesExtractsAndPreservesSource() throws {
        let url = try trailingTOCFixture(), before = try Data(contentsOf: url)
        XCTAssertThrowsError(try NUPArchive(url: url))
        let archive = try NUPArchive(url: url, validation: .browsing)
        XCTAssertTrue(archive.hasCanonicalUUID); XCTAssertFalse(archive.hasCanonicalLayout)
        XCTAssertFalse(archive.permitsEditing)
        try archive.verify(deep: true, context: JobContext())
        XCTAssertEqual(try LibraryMetadataReader.read(url, context: JobContext()).item.title, "Trailing TOC")
        let output = root.appendingPathComponent("trailing-extracted")
        try archive.extract(package: 0, subtree: nil, destination: output, context: JobContext())
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("romfs/large.bin")),
                       Data(repeating: 65, count: 3 * 1024 * 1024 + 133))
        XCTAssertThrowsError(try archive.saveMetadata(package: 0,
            changes: MetadataEdit(name: "Blocked", publisher: "", displayVersion: "", icon: nil),
            profile: .specification, destination: root.appendingPathComponent("not-written.nup"), context: JobContext()))
        let report = try ArchiveInspection.inspect(url, deep: true)
        XCTAssertEqual(report.fileCheck?.checked, archive.files.count)
        XCTAssertEqual(report.fileCheck?.failed, 0); XCTAssertTrue(report.canRepair)
        XCTAssertEqual(report.repairTargets, [.layout])
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testTrailingTOCConversionCreatesCanonicalCopyWithoutChangingSource() throws {
        let url = try trailingTOCFixture(), before = try Data(contentsOf: url)
        let archive = try NUPArchive(url: url, validation: .browsing)
        let result = try archive.converted(to: root.appendingPathComponent("converted.nup"),
            options: ArchiveConversionOptions(codec: .lz4b), context: JobContext())
        XCTAssertTrue(result.hasCanonicalLayout); XCTAssertTrue(result.permitsEditing)
        XCTAssertEqual(result.files.map(\.hash), archive.files.map(\.hash))
        XCTAssertEqual(result.packages.map(\.metadata), archive.packages.map(\.metadata))
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testTrailingTOCStillRejectsTruncationUnknownLayoutsAndOverlaps() throws {
        let url = try trailingTOCFixture(), before = try Data(contentsOf: url)
        let tocOffset = try integer(before.uint(8, 8))
        let archive = try NUPArchive(url: url, validation: .browsing)
        let files = 48 + archive.packages.count * 64 + archive.directories.count * 24
        func rejects(_ change: (inout Data) throws -> Void) throws {
            var bytes = before; try change(&bytes); try bytes.write(to: url)
            XCTAssertThrowsError(try NUPArchive(url: url, validation: .browsing))
        }
        try rejects { $0.removeLast() }
        try rejects { $0.put(UInt64(before.count - 1), at: 64, width: 8) }
        try rejects { $0.put(UInt64(before.count - 1), at: 56, width: 8) }
        try rejects { $0[tocOffset + 10] ^= 1 }
        let mutations: [(Int, UInt64)] = [
            (files + 16, UInt64(tocOffset)), // file overlaps TOC
            (files + 16, 16),              // file overlaps header
            (48 + 32, UInt64(tocOffset)),  // metadata overlaps TOC
            (files + 16, 128)              // file overlaps metadata
        ]
        for mutation in mutations {
            try rejects { bytes in
                var toc = archive.toc
                toc.put(mutation.1, at: mutation.0, width: 8)
                bytes.put(toc, at: tocOffset); bytes.put(toc.sha256, at: 24)
            }
        }
        // A canonical front-TOC container with a wrong size must still fail.
        var canonical = try Data(contentsOf: root.appendingPathComponent("game.nup"))
        canonical.put(UInt64(canonical.count + 100), at: 64, width: 8)
        try canonical.write(to: url)
        XCTAssertThrowsError(try NUPArchive(url: url, validation: .browsing))
    }

    @MainActor func testWorkspaceOpensTrailingTOCWithoutOfferingUUIDRepairOrEdits() async throws {
        let url = try trailingTOCFixture(), before = try Data(contentsOf: url)
        let suite = "NUPTrailingTOC-\(UUID().uuidString)", preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: preferences)
        store.open(url)
        let deadline = Date().addingTimeInterval(10)
        while store.busy {
            if Date() > deadline { throw NUPError("Trailing TOC did not open") }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(store.archive?.url, url); XCTAssertNil(store.error); XCTAssertNil(store.repairReport)
        XCTAssertNil(store.editDraft); XCTAssertFalse(store.canApplyEdits)
        XCTAssertFalse(try XCTUnwrap(store.archive).hasCanonicalLayout)
        XCTAssertEqual(try Data(contentsOf: url), before)
        store.diagnose(url)
        while store.busy { try await Task.sleep(for: .milliseconds(5)) }
        let report = try XCTUnwrap(store.repairReport)
        XCTAssertEqual(report.repairTargets, [.layout])
        store.repair(report, selection: [.layout])
        while store.busy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(store.repairError); XCTAssertNil(store.repairReport)
        XCTAssertTrue(try XCTUnwrap(store.archive).permitsEditing); XCTAssertNotNil(store.editDraft)
    }

    func testLayoutRepairPreservesEveryStoredExtentAndMetadataThenAllowsEditing() throws {
        let url = try trailingTOCFixture(), before = try Data(contentsOf: url)
        let source = try NUPArchive(url: url, validation: .browsing)
        let report = try ArchiveDiagnosis.inspect(url), plan = try XCTUnwrap(report.layoutPlan)
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertThrowsError(try ArchiveRepair.apply(report, selection: []))
        XCTAssertThrowsError(try ArchiveRepair.apply(report, selection: [.uuid]))
        let updated = try ArchiveRepair.apply(report, selection: [.layout])
        XCTAssertTrue(updated.hasCanonicalLayout); XCTAssertTrue(updated.permitsEditing)
        XCTAssertEqual(updated.revision.inode, source.revision.inode)
        XCTAssertEqual(try updated.header.uint(8, 8), 128)
        XCTAssertEqual(updated.header, plan.header); XCTAssertEqual(updated.toc, plan.toc)
        XCTAssertEqual(updated.packages.map(\.metadata), source.packages.map(\.metadata))
        let after = try Data(contentsOf: url)
        for (a, b) in zip(source.files, updated.files) {
            XCTAssertEqual(a.hash, b.hash); XCTAssertEqual(a.codec, b.codec); XCTAssertEqual(a.size, b.size)
            XCTAssertEqual(try before.bytes(Int(a.offset), Int(a.storedSize)), try after.bytes(Int(b.offset), Int(b.storedSize)))
            if a.storedSize > 0 && a.offset >= updated.blobOffset { XCTAssertEqual(a.offset, b.offset) }
        }
        XCTAssertEqual(updated.files.first { $0.name == "large.bin" }?.offset, updated.files.first { $0.name == "duplicate.bin" }?.offset)
        try updated.verify(deep: true, context: JobContext())
        try updated.saveMetadata(package: 0, changes: MetadataEdit(name: "Editable now", publisher: "", displayVersion: "", icon: nil),
                                 profile: .specification, destination: url, replacingOriginal: true, context: JobContext())
        let edited = try NUPArchive(url: url)
        XCTAssertEqual(edited.packages[0].text(5, profile: .specification), "Editable now")
        let addition = try write("new-file.txt", Data("after layout repair".utf8))
        let final = try edited.editFiles(package: 0, directory: XCTUnwrap(edited.packages[0].romfs), adding: [addition])
        try final.verify(deep: true, context: JobContext())
    }

    func testLayoutRepairCancellationRollsBackBeforeAndAfterHeaderAndRejectsStalePreview() throws {
        let url = try trailingTOCFixture(), before = try Data(contentsOf: url)
        for message in [L10n.text("Schreibe reparierten Containeraufbau …"), L10n.text("Prüfe reparierten Containeraufbau …")] {
            let report = try ArchiveDiagnosis.inspect(url)
            final class Box: @unchecked Sendable { var context: JobContext? }
            let box = Box()
            box.context = JobContext { _, status in if status.text(in: L10n.language) == message { box.context?.cancel() } }
            defer { box.context = nil }
            XCTAssertThrowsError(try ArchiveRepair.apply(report, context: box.context!)) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertEqual(try Data(contentsOf: url), before)
            XCTAssertFalse(fm.fileExists(atPath: ArchiveContentJournal.journals(for: url).pending.path))
            XCTAssertFalse(try NUPArchive(url: url, validation: .browsing).permitsEditing)
        }
        let report = try ArchiveDiagnosis.inspect(url)
        var changed = before; changed.put(Data(repeating: 0x42, count: 16), at: 80); try changed.write(to: url)
        XCTAssertThrowsError(try ArchiveRepair.apply(report))
        XCTAssertEqual(try Data(contentsOf: url), changed)
    }

    private func interruptedLayout(_ url: URL, phase: Int, committed: Bool = false) throws {
        let archive = try NUPArchive(url: url, validation: .browsing)
        let plan = try ArchiveFilePlan(archive: archive, groups: [], stageSize: 0, normalizeLayout: true)
        let input = try regularFile(url), output = try regularFile(url, writable: true)
        defer { try? input.close(); try? output.close() }
        try ArchiveContentJournal(archive: archive, plan: plan).prepare(url: url, file: input)
        if phase > 0 { _ = try plan.appendPayloads(input: input, output: output, stage: input, context: JobContext()) }
        if phase > 1 { try plan.writeTOC(to: output) }
        if phase == 3 { try output.seek(toOffset: 0); try output.write(contentsOf: plan.header.prefix(64)); try output.synchronize() }
        if phase > 3 { try plan.writeHeader(to: output) }
        if committed { try ArchiveContentJournal.markCommitted(url: url) }
    }

    func testLayoutRepairRecoversEveryInterruptedWritePhase() throws {
        let url = try trailingTOCFixture(), before = try Data(contentsOf: url)
        for phase in 0...4 {
            try interruptedLayout(url, phase: phase)
            let recovered = try NUPArchive(url: url, validation: .browsing)
            XCTAssertFalse(recovered.hasCanonicalLayout)
            XCTAssertEqual(try Data(contentsOf: url), before)
            XCTAssertFalse(fm.fileExists(atPath: ArchiveContentJournal.journals(for: url).pending.path))
        }
        try interruptedLayout(url, phase: 4, committed: true)
        let retained = try NUPArchive(url: url)
        XCTAssertTrue(retained.permitsEditing)
        try retained.verify(deep: true, context: JobContext())
        XCTAssertFalse(fm.fileExists(atPath: ArchiveContentJournal.journals(for: url).committed.path))
    }

    func testLayoutRepairRecoversWhenNewPrefixOverlapsOriginalTrailingTOC() throws {
        let url = try trailingTOCFixture(emptyFiles: 200), before = try Data(contentsOf: url)
        let source = try NUPArchive(url: url, validation: .browsing)
        let plan = try ArchiveFilePlan(archive: source, groups: [], stageSize: 0, normalizeLayout: true)
        XCTAssertLessThan(try source.header.uint(8, 8), plan.prefixSize)
        try interruptedLayout(url, phase: 4)
        _ = try NUPArchive(url: url, validation: .browsing)
        XCTAssertEqual(try Data(contentsOf: url), before)
        let repaired = try ArchiveRepair.apply(ArchiveDiagnosis.inspect(url))
        try repaired.verify(deep: true, context: JobContext())
        XCTAssertTrue(repaired.permitsEditing)
    }

    func testLayoutRepairRejectsDamagedJournalAndUnrelatedTailChangesWithoutWriting() throws {
        let url = try trailingTOCFixture()
        try interruptedLayout(url, phase: 4)
        let paths = ArchiveContentJournal.journals(for: url), journal = try Data(contentsOf: paths.pending)
        var damaged = journal; damaged[60] ^= 1; try damaged.write(to: paths.pending)
        let before = try Data(contentsOf: url)
        XCTAssertThrowsError(try NUPArchive(url: url))
        XCTAssertEqual(try Data(contentsOf: url), before)
        // Even a correctly checksummed journal cannot change a file hash.
        var forbidden = journal
        let prefix = try integer(journal.uint(32, 8))
        let oldHeader = try journal.bytes(176, 128), oldCount = try integer(oldHeader.uint(16, 8))
        let newStart = 176 + prefix + oldCount
        let oldTOC = try journal.bytes(176 + prefix, oldCount)
        let fileStart = 48 + Int(try oldTOC.uint(4, 4)) * 64 + Int(try oldTOC.uint(8, 8)) * 24
        forbidden[newStart + fileStart + 32] ^= 1
        let newTOC = try forbidden.bytes(newStart, oldCount)
        forbidden.put(newTOC.sha256, at: 48 + 24)
        forbidden.put(try forbidden.bytes(0, forbidden.count - 32).sha256, at: forbidden.count - 32)
        try forbidden.write(to: paths.pending)
        XCTAssertThrowsError(try NUPArchive(url: url))
        XCTAssertEqual(try Data(contentsOf: url), before)
        try journal.write(to: paths.pending)
        let tail = try integer(oldHeader.uint(8, 8))
        var external = before; external[tail + 24] ^= 1; try external.write(to: url)
        XCTAssertGreaterThan(tail, prefix)
        XCTAssertThrowsError(try NUPArchive(url: url))
        XCTAssertEqual(try Data(contentsOf: url), external)
    }

    func testLayoutRepairBeyondFourGiBRetainsUncoveredExtentAndSparseSentinel() throws {
        // Synthetic sparse payload: verify the layout and sentinel, not a
        // fabricated 4-GiB content hash. No large payload copy is necessary.
        try write("sparse-layout/romfs/data.bin", Data([0x42]))
        let url = root.appendingPathComponent("sparse-layout.nup")
        try NUPWriter.pack(source: root.appendingPathComponent("sparse-layout"), destination: url,
                           options: PackOptions(), context: JobContext())
        let initial = try NUPArchive(url: url), bytes = try Data(contentsOf: url)
        var toc = initial.toc, header = initial.header
        let fileStart = 48 + initial.packages.count * 64 + initial.directories.count * 24
        let payloadOffset: UInt64 = 1 << 20, payloadSize: UInt64 = 1 << 32
        let tail = payloadOffset + payloadSize, physicalSize = tail + UInt64(toc.count)
        toc.put(payloadSize, at: fileStart + 8, width: 8)
        toc.put(payloadOffset, at: fileStart + 16, width: 8)
        toc.put(payloadSize, at: fileStart + 24, width: 8)
        toc.put(128, at: 48 + 32, width: 8)
        header.put(tail, at: 8, width: 8); header.put(toc.sha256, at: 24)
        header.put(physicalSize, at: 56, width: 8); header.put(physicalSize + 1, at: 64, width: 8)
        let metadata = try bytes.bytes(Int(initial.packages[0].metaOffset), initial.packages[0].metaSize)
        let file = try regularFile(url, writable: true); defer { try? file.close() }
        try file.truncate(atOffset: 0)
        try file.write(contentsOf: header); try file.write(contentsOf: metadata)
        try file.seek(toOffset: payloadOffset); try file.write(contentsOf: Data([0x42]))
        try file.seek(toOffset: tail); try file.write(contentsOf: toc); try file.synchronize()
        let source = try NUPArchive(url: url, validation: .browsing), report = try ArchiveDiagnosis.inspect(url)
        let plan = try XCTUnwrap(report.layoutPlan)
        XCTAssertTrue(plan.moves.allSatisfy { $0.source.offset != payloadOffset })
        let updated = try ArchiveRepair.apply(report)
        XCTAssertTrue(updated.permitsEditing); XCTAssertEqual(updated.revision.inode, source.revision.inode)
        XCTAssertEqual(updated.files[0].offset, payloadOffset)
        XCTAssertEqual(try readRange(file, offset: payloadOffset, count: 1), Data([0x42]))
        XCTAssertLessThan(updated.fileSize - source.fileSize, 4096)
    }
}

extension NUPCoreTests {

    // Before the merge, base/romfs/a and dlc/romfs/a have different payloads.
    // Afterwards both "a" and the new "sub/z" share the DLC's file records.
    private func overlayFixture(title: UInt64 = 0x0200_1234_0000_1000) throws -> URL {
        let payloads = ["original", "patched", "extra"].map { Data($0.utf8) }
        func table(merged: Bool, blob: UInt64) -> Data {
            let names = Data("romfsasubz".utf8)
            let dirs: [(Int, Int, [Int])] = merged
                ? [(0, 0, [1]), (0, 5, [6, 2]), (6, 3, [7]), (0, 0, [4]), (0, 5, [8, 5]), (6, 3, [9])]
                : [(0, 0, [1]), (0, 5, [5]), (0, 0, [3]), (0, 5, [6, 4]), (6, 3, [7])]
            let files = merged ? [1, 2, 1, 2] : [0, 1, 2]
            var toc = Data(count: 48 + 64 * 2)
            toc.put(Data([84, 79, 67, 1]), at: 0)
            toc.put(2, at: 4, width: 4)
            toc.put(UInt64(dirs.count), at: 8, width: 8)
            toc.put(UInt64(files.count), at: 16, width: 8)
            for index in 0...1 {
                var package = NUPPackage(id: index)
                package.titleID = title + UInt64(index)
                package.kind = index == 0 ? 0 : 2
                package.root = index == 0 ? 0 : dirs.count - 3
                package.romfs = package.root + 1
                NUPWriter.putPackage(package, into: &toc, at: 48 + 64 * index)
            }
            var slots = Data()
            for (offset, length, children) in dirs {
                toc.appendLE(UInt64(offset), width: 4)
                toc.appendLE(UInt64(length), width: 4)
                toc.appendLE(UInt64(slots.count / 4), width: 4)
                toc.appendLE(UInt64(children.count), width: 4)
                toc.appendLE(0, width: 8)
                for child in children { slots.appendLE(UInt64(child), width: 4) }
            }
            for index in files {
                let bytes = payloads[index]
                toc.appendLE(index == 2 ? 9 : 5, width: 4)
                toc.appendLE(1, width: 4)
                toc.appendLE(UInt64(bytes.count), width: 8)
                toc.appendLE(blob + UInt64(index * 16), width: 8)
                toc.appendLE(UInt64(bytes.count), width: 8)
                toc.append(bytes.sha256)
                toc.append(Data(count: 16))
            }
            toc.append(slots)
            toc.put(UInt64(toc.count), at: 24, width: 8)
            toc.put(UInt64(names.count), at: 32, width: 8)
            toc.append(names)
            return toc
        }
        let blob = try aligned(128 + UInt64(table(merged: false, blob: 0).count))
        let active = table(merged: true, blob: blob)
        let end = Int(blob) + 16 * payloads.count
        var bytes = Data(count: end)
        bytes.put(Data([78, 85, 80, 1, 128, 0, 1, 0]), at: 0)
        bytes.put(UInt64(end), at: 8, width: 8)
        bytes.put(UInt64(active.count), at: 16, width: 8)
        bytes.put(active.sha256, at: 24)
        bytes.put(blob, at: 56, width: 8)
        bytes.put(UInt64(end + active.count), at: 64, width: 8)
        bytes.put(2, at: 72, width: 4)
        bytes.put(try ArchiveDiagnosis.uuid(toc: active), at: 80)
        bytes.put(table(merged: false, blob: blob), at: 128)
        for (i, payload) in payloads.enumerated() { bytes.put(payload, at: Int(blob) + i * 16) }
        bytes.append(active)
        return try write("overlay-\(title).nup", bytes)
    }

    @MainActor private func openFixture(_ url: URL, mode: ArchiveOpenMode) async throws -> WorkspaceStore {
        let suite = "NUPOpen-\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        preferences.set(mode.rawValue, forKey: ArchiveOpenMode.key)
        let store = WorkspaceStore(defaults: preferences, batchJournal: BatchJournal(file: root.appendingPathComponent("jobs.plist")),
                                   libraryCacheURL: root.appendingPathComponent("library.db"),
                                   history: StudioHistory(file: root.appendingPathComponent("history.sqlite")))
        store.open(url)
        try await waitForWorkspaceJob(store)
        XCTAssertNil(store.error)
        return store
    }

    @MainActor func testDLCOverlayRepairsOnOpenForDifferentTitles() async throws {
        for mode in [ArchiveOpenMode.dlcOverlay, .automatic] {
            let title: UInt64 = mode == .automatic ? 0x0400_8888_0000_1000 : 0x0100_1111_0000_0001
            let url = try overlayFixture(title: title)
            let store = try await openFixture(url, mode: mode)
            XCTAssertNil(store.repairReport)
            let saved = try XCTUnwrap(store.archive)
            XCTAssertTrue(saved.hasCanonicalLayout && saved.permitsEditing && !saved.hasDLCOverlay)
            XCTAssertEqual(saved.packages.map(\.titleID), [title, title + 1])
            XCTAssertEqual(saved.files.count, 4)
            let check = try XCTUnwrap(ArchiveInspection.inspect(url, deep: true).fileCheck)
            XCTAssertEqual(check.checked, 4)
            XCTAssertEqual(check.reused, 2)
            XCTAssertEqual(check.failed, 0)
            let again = try await openFixture(url, mode: mode)
            XCTAssertEqual(again.archive?.revision, saved.revision)
            let events = try XCTUnwrap(again.history).events()
            XCTAssertEqual(events.filter { $0.kind == .repair && $0.url == url }.count, 1)
        }
    }

    @MainActor func testDLCOverlayOnlyRepairsUnambiguousExplicitOpens() async throws {
        let url = try overlayFixture(), original = try Data(contentsOf: url)
        let report = try ArchiveInspection.inspect(url, deep: true)
        XCTAssertEqual(report.repairTargets, [.layout])
        XCTAssertTrue(report.source?.hasDLCOverlay == true)
        _ = try LibraryMetadataReader.read(url, context: JobContext())
        let read = try await openFixture(url, mode: .readOnly)
        XCTAssertTrue(read.archive?.openedReadOnly == true)
        let ask = try await openFixture(url, mode: .ask)
        XCTAssertTrue(ask.repairReport?.canRepair == true)
        XCTAssertEqual(try Data(contentsOf: url), original)
        var wrongUUID = original
        wrongUUID[80] ^= 1
        try wrongUUID.write(to: url)
        let mixed = try await openFixture(url, mode: .dlcOverlay)
        XCTAssertNotNil(mixed.repairReport)
        XCTAssertEqual(try Data(contentsOf: url), wrongUUID)
        let other = try appendedPackagesFixture(), otherBytes = try Data(contentsOf: other)
        let unrelated = try await openFixture(other, mode: .dlcOverlay)
        XCTAssertNotNil(unrelated.repairReport)
        XCTAssertEqual(try Data(contentsOf: other), otherBytes)
    }

    @MainActor func testDLCOverlayAsksBeforeRecoveringAnInterruptedWrite() async throws {
        let url = try overlayFixture()
        try interruptedLayout(url, phase: 3)
        let torn = try Data(contentsOf: url)
        let store = try await openFixture(url, mode: .dlcOverlay)
        XCTAssertEqual(store.recoveryRequest, url)
        XCTAssertEqual(try Data(contentsOf: url), torn)
        store.confirmRecovery(url)
        try await waitForWorkspaceJob(store)
        XCTAssertTrue(store.archive?.permitsEditing == true)
        try NUPArchive(url: url).verify(deep: true, context: JobContext())
    }

    func testDLCOverlayRecoversAfterInterruptedRepair() throws {
        let url = try overlayFixture(), before = try Data(contentsOf: url)
        for phase in 0...4 {
            try interruptedLayout(url, phase: phase)
            XCTAssertTrue(try NUPArchive(url: url, validation: .browsing).hasDLCOverlay)
            XCTAssertEqual(try Data(contentsOf: url), before)
        }
    }

    func testDLCOverlayRejectsUnrelatedOrCorruptChanges() throws {
        let url = try overlayFixture(), original = try Data(contentsOf: url)
        let end = try integer(original.uint(8, 8)), dirs = end + 48 + 128
        let files = dirs + 6 * 24, slots = files + 4 * 80
        func reject(_ change: (inout Data) -> Void) throws {
            var bytes = original
            change(&bytes)
            bytes.put(Data(bytes[end...]).sha256, at: 24)
            try bytes.write(to: url)
            XCTAssertThrowsError(try NUPArchive(url: url, validation: .browsing))
            XCTAssertFalse(try ArchiveDiagnosis.inspect(url).canRepair)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
        try reject { $0[files + 32] ^= 1 } // Only one alias changed.
        try reject { $0[files + 32] ^= 1; $0[files + 160 + 32] ^= 1 } // Donor changed too.
        try reject { $0[end + 48 + 64 + 20] ^= 1 } // Different DLC version.
        try reject { $0[128 + 48 + 64 + 24] = 1; $0[end + 48 + 64 + 24] = 1 } // Update.
        try reject { $0[dirs + 2 * 24] = 5 } // Different parent path.
        try reject { $0[slots] = 0 } // Cycle.
        try reject { $0.put(UInt64.max, at: end + 8, width: 8) }
        try reject { $0.put(UInt64(UInt32.max), at: 128 + 48 + 128 + 8, width: 4) }
        var badHash = original
        badHash[24] ^= 1
        try badHash.write(to: url)
        XCTAssertThrowsError(try NUPArchive(url: url, validation: .browsing))
    }

    // Keep the old, base-only TOC and all payloads. Append an expanded table
    // with empty DLC roots, parent IDs, and the now outdated UUID in the header.
    private func appendedPackagesFixture(count: Int = 2) throws -> URL {
        try write("base/romfs/data", Data(repeating: 65, count: 65536))
        let url = root.appendingPathComponent("expanded.nup")
        let options = PackOptions(titleID: "0400000000002000", name: "Expanded", codec: .lz4b)
        try NUPWriter.pack(source: root.appendingPathComponent("base"), destination: url,
                           options: options, context: JobContext())
        let base = try NUPArchive(url: url)
        let old = base.toc, pool = try integer(old.uint(24, 8))
        let fileStart = 112 + 24 * base.directories.count
        let childStart = fileStart + 80 * base.files.count
        var toc = Data(old.prefix(112))
        var dirs = try old.bytes(112, fileStart - 112)
        var children = Data()
        for position in stride(from: childStart, to: pool, by: 4) {
            let node = try integer(old.uint(position, 4))
            children.appendLE(UInt64(node < base.directories.count ? node : node + 2 * count), width: 4)
        }
        for index in 0..<count {
            let rootID = base.directories.count + index * 2
            var package = NUPPackage(id: index + 1)
            package.titleID = 0x0400000000003001 + UInt64(index)
            package.kind = 2; package.root = rootID; package.romfs = rootID + 1
            toc.append(Data(count: 64))
            NUPWriter.putPackage(package, into: &toc, at: toc.count - 64)
            var pair = Data(count: 48)
            pair.put(UInt64(children.count / 4), at: 8, width: 4)
            pair.put(1, at: 12, width: 4)
            pair.put(UInt64(UInt32.max), at: 16, width: 8)
            pair.put(try old.bytes(112 + 24, 8), at: 24)
            pair.put(UInt64(rootID), at: 40, width: 8)
            dirs.append(pair)
            children.appendLE(UInt64(rootID + 1), width: 4)
        }
        toc.append(dirs)
        toc.append(try old.bytes(fileStart, childStart - fileStart))
        toc.append(children)
        toc.put(UInt64(toc.count), at: 24, width: 8)
        toc.append(old.suffix(from: pool))
        toc.put(UInt64(count + 1), at: 4, width: 4)
        toc.put(UInt64(base.directories.count + 2 * count), at: 8, width: 8)
        var data = try Data(contentsOf: url)
        while data.count % 16 != 0 { data.append(0) }
        data.put(UInt64(data.count), at: 8, width: 8)
        data.put(UInt64(toc.count), at: 16, width: 8)
        data.put(toc.sha256, at: 24)
        data.append(toc)
        data.put(UInt64(data.count), at: 64, width: 8)
        data.put(UInt64(count + 1), at: 72, width: 4)
        try data.write(to: url)
        return url
    }

    // Re-register the same DLCs with new empty roots. The previous empty
    // pairs remain in the directory table and file node IDs shift again.
    private func repeatedDLCFixture(count: Int = 1) throws -> URL {
        let url = try appendedPackagesFixture(count: count)
        let base = try ArchiveRepair.correctOnOpen(NUPArchive(url: url, validation: .browsing), context: JobContext())
        let old = base.toc, dc = base.directories.count
        let files = 48 + base.packages.count * 64 + dc * 24
        let children = files + 80 * base.files.count
        let pool = try integer(old.uint(24, 8))
        var toc = Data(old.prefix(files)), links = Data(), strings = Data(old.dropFirst(pool))
        for position in stride(from: children, to: pool, by: 4) {
            let id = try integer(old.uint(position, 4))
            links.appendLE(UInt64(id < dc ? id : id + count * 2), width: 4)
        }
        for i in 0..<count {
            let root = dc + i * 2
            toc.put(UInt64(root), at: 112 + i * 64 + 8, width: 4)
            toc.put(UInt64(root + 1), at: 112 + i * 64 + 16, width: 4)
            var pair = Data(count: 48)
            pair.put(UInt64(links.count / 4), at: 8, width: 4)
            pair.put(1, at: 12, width: 4)
            links.appendLE(UInt64(root + 1), width: 4)
            pair.put(UInt64(strings.count), at: 24, width: 4)
            pair.put(5, at: 28, width: 4)
            strings.append(Data("romfs".utf8))
            pair.put(UInt64(links.count / 4), at: 32, width: 4)
            toc.append(pair)
        }
        toc.append(try old.bytes(files, children - files))
        toc.append(links)
        toc.put(UInt64(dc + 2 * count), at: 8, width: 8)
        toc.put(UInt64(toc.count), at: 24, width: 8)
        toc.put(UInt64(strings.count), at: 32, width: 8)
        toc.append(strings)
        var data = try Data(contentsOf: url)
        data[128 + 88] ^= 1 // stale base metadata size
        while data.count % 16 != 0 { data.append(0) }
        data.put(UInt64(data.count), at: 8, width: 8)
        data.put(UInt64(toc.count), at: 16, width: 8)
        data.put(toc.sha256, at: 24)
        data.append(toc)
        data.put(UInt64(data.count), at: 64, width: 8)
        try data.write(to: url)
        return url
    }

    func testRepeatedEmptyDLCRepairAndConversionPreserveContent() throws {
        let url = try repeatedDLCFixture(), before = try Data(contentsOf: url)
        XCTAssertThrowsError(try NUPArchive(url: url))
        let report = try ArchiveInspection.inspect(url, deep: true)
        XCTAssertEqual(report.repairTargets, [.layout])
        XCTAssertEqual(report.fileCheck?.failed, 0)
        let source = try XCTUnwrap(report.source)
        XCTAssertFalse(source.permitsEditing)
        XCTAssertTrue(try XCTUnwrap(report.layoutPlan).moves.isEmpty)
        let copy = try source.converted(to: root.appendingPathComponent("copy.nup"),
                                        options: .init(codec: .raw), context: JobContext())
        try copy.verify(deep: true, context: JobContext())
        XCTAssertEqual(try Data(contentsOf: url), before)
        let fixed = try ArchiveRepair.apply(report)
        XCTAssertTrue(fixed.permitsEditing)
        XCTAssertEqual(fixed.packages.count, 2)
        XCTAssertEqual(fixed.toc.count, source.toc.count - 57)
        XCTAssertEqual(fixed.packages.map(\.titleID), copy.packages.map(\.titleID))
        XCTAssertEqual(fixed.packages.map(\.metadata), source.packages.map(\.metadata))
        XCTAssertEqual(fixed.files.map(\.hash), source.files.map(\.hash))
        XCTAssertEqual(try Data(contentsOf: url).dropFirst(Int(source.blobOffset)), before.dropFirst(Int(source.blobOffset)))
        try fixed.verify(deep: true, context: JobContext())
        XCTAssertNil(try ArchiveDiagnosis.inspect(url).layoutPlan)
    }

    func testRepeatedEmptyDLCRepairRecoversAfterInterruption() throws {
        let url = try repeatedDLCFixture(count: 3), before = try Data(contentsOf: url)
        for phase in 0...4 {
            try interruptedLayout(url, phase: phase)
            let restored = try NUPArchive(url: url, validation: .browsing)
            XCTAssertTrue(restored.hasAppendedPackageTOC)
            XCTAssertEqual(try Data(contentsOf: url), before)
        }
        let fixed = try ArchiveRepair.correctOnOpen(NUPArchive(url: url, validation: .browsing), context: JobContext())
        XCTAssertEqual(fixed.packages.count, 4)
        try fixed.verify(deep: true, context: JobContext())
    }

    func testRepeatedDLCRejectsConflictsAndNonemptyOrphans() throws {
        let url = try repeatedDLCFixture(), before = try Data(contentsOf: url)
        let start = try integer(before.uint(8, 8)), dirs = 48 + 2 * 64
        let dc = try integer(before.uint(128 + 8, 8))
        let added = start + dirs + dc * 24
        func rejects(_ change: (inout Data) -> Void) throws {
            var data = before
            change(&data)
            data.put(Data(data.dropFirst(start)).sha256, at: 24)
            try data.write(to: url)
            XCTAssertFalse(try ArchiveDiagnosis.inspect(url).canRepair)
            XCTAssertThrowsError(try NUPArchive(url: url, validation: .browsing))
            XCTAssertEqual(try Data(contentsOf: url), data)
        }
        try rejects { $0[128 + 112] ^= 1 } // DLC identity differs
        try rejects { $0[added + 48 + 32] ^= 1 } // changed file hash
        try rejects { $0[added + 36] = 1 } // new romfs contains a child
        try rejects { $0[added - 24 + 12] = 1 } // old romfs contains a child
        try rejects { $0[added + 16] = 1 } // unknown reserved field
        try rejects { $0[$0.count - 1] ^= 1 } // duplicated name differs
        try rejects { $0.put(UInt64.max, at: start + 8, width: 8) }
        try rejects { $0.put(UInt64(dc), at: added + 48 + 80, width: 4) } // edge into extra pair
    }

    // The stale front table has 20 empty DLCs. The active table has only
    // nine DLCs, each with a file, and fits in the original prefix.
    private func reducedPackagesFixture() throws -> URL {
        let old = try appendedPackagesFixture(count: 20)
        let previous = try NUPArchive(url: old, validation: .browsing)
        let front = try NUPArchive.normalizedDLCFields(previous.toc)
        try write("latest/base/romfs/data", Data(repeating: 42, count: 1024))
        for id in 1...9 {
            try write("latest/dlc/040000000000300\(id)/0/romfs/addon", Data([UInt8(id)]))
        }
        let url = root.appendingPathComponent("reduced.nup")
        let options = PackOptions(titleID: "0400000000002000", name: "Reduced", codec: .raw)
        let current = try NUPWriter.packVerified(source: root.appendingPathComponent("latest"),
            destination: url, options: options, context: JobContext())
        let blob = try aligned(128 + UInt64(front.count))
        let shift = try XCTUnwrap(blob > current.blobOffset ? blob - current.blobOffset : nil)
        var toc = current.toc
        for package in current.packages where package.metaSize > 0 {
            toc.put(package.metaOffset + shift, at: 48 + package.id * 64 + 32, width: 8)
        }
        let start = 48 + current.packages.count * 64 + current.directories.count * 24
        for (index, file) in current.files.enumerated() {
            toc.put(file.offset + shift, at: start + index * 80 + 16, width: 8)
        }
        var data = current.header + front
        while data.count % 16 != 0 { data.append(0) }
        data.append(try Data(contentsOf: url).dropFirst(Int(current.blobOffset)))
        while data.count % 16 != 0 { data.append(0) }
        data.put(UInt64(data.count), at: 8, width: 8)
        data.put(toc.sha256, at: 24)
        data.put(blob, at: 56, width: 8)
        data.append(toc)
        data.put(UInt64(data.count), at: 64, width: 8)
        try data.write(to: url)
        return url
    }

    func testReducedPackageTablePreservesActiveDLCsAndAllPayloads() throws {
        let url = try reducedPackagesFixture(), before = try Data(contentsOf: url)
        let report = try ArchiveInspection.inspect(url, deep: true)
        XCTAssertEqual(report.repairTargets, [.layout])
        XCTAssertEqual(report.fileCheck?.checked, 10)
        XCTAssertEqual(report.fileCheck?.failed, 0)
        let source = try XCTUnwrap(report.source)
        XCTAssertTrue(source.hasCanonicalUUID && source.hasAppendedPackageTOC)
        XCTAssertTrue(try XCTUnwrap(report.layoutPlan).moves.isEmpty)
        XCTAssertEqual(try LibraryMetadataReader.read(url, context: JobContext()).item.title, "Reduced")
        XCTAssertEqual(try Data(contentsOf: url), before)
        let fixed = try ArchiveRepair.correctOnOpen(source, context: JobContext())
        XCTAssertTrue(fixed.permitsEditing && fixed.hasCanonicalLayout)
        XCTAssertEqual(fixed.packages.count, 10)
        XCTAssertEqual(fixed.packages.map(\.titleID), source.packages.map(\.titleID))
        XCTAssertEqual(fixed.packages.map(\.metadata), source.packages.map(\.metadata))
        XCTAssertEqual(fixed.toc, source.toc)
        let boundary = 128 + source.toc.count
        XCTAssertEqual(try Data(contentsOf: url).dropFirst(boundary), before.dropFirst(boundary))
        try NUPArchive(url: url).verify(deep: true, context: JobContext())
    }

    func testReducedPackageTableRecoversInterruptedPrefixWrite() throws {
        let url = try reducedPackagesFixture(), before = try Data(contentsOf: url)
        try interruptedLayout(url, phase: 3)
        XCTAssertTrue(try NUPArchive(url: url, validation: .browsing).hasAppendedPackageTOC)
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testReducedPackageTableRejectsAmbiguousFrontOrActiveTOC() throws {
        let url = try reducedPackagesFixture(), before = try Data(contentsOf: url)
        let endTable = try integer(before.uint(8, 8))
        func rejects(_ change: (inout Data) -> Void) throws {
            var bytes = before
            change(&bytes)
            bytes.put(Data(bytes.dropFirst(endTable)).sha256, at: 24)
            try bytes.write(to: url)
            XCTAssertThrowsError(try NUPArchive(url: url, validation: .browsing))
            XCTAssertFalse(try ArchiveDiagnosis.inspect(url).canRepair)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
        try rejects { $0[128 + 48 + 20] ^= 1 } // Different base version.
        try rejects { $0[endTable + 48 + 64 + 24] = 1 } // Update, not a DLC.
        try rejects { $0.put(UInt64.max, at: 128 + 32, width: 8) }
        try rejects { $0.put(UInt64(UInt32.max), at: endTable + 4, width: 4) }
        try rejects { $0.put(2, at: 128 + 16, width: 8) } // Stale child count.
    }

    @MainActor func testAppendedPackageTOCOnlyRepairsOnExplicitOpen() async throws {
        let url = try appendedPackagesFixture(count: 51), before = try Data(contentsOf: url)
        let archive = try NUPArchive(url: url, recoverPendingMetadata: false, validation: .browsing)
        XCTAssertTrue(archive.hasAppendedPackageTOC)
        XCTAssertFalse(archive.hasCanonicalUUID)
        XCTAssertEqual(archive.files.first?.codec, 2)
        XCTAssertTrue(try ArchiveDiagnosis.inspect(url).canRepair)
        XCTAssertEqual(try Data(contentsOf: url), before)
        let suite = "NUPAppended-\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(ArchiveOpenMode.automatic.rawValue, forKey: ArchiveOpenMode.key)
        let store = WorkspaceStore(defaults: preferences)
        store.open(url)
        let deadline = Date().addingTimeInterval(10)
        while store.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(store.error); XCTAssertNil(store.repairReport); XCTAssertNotNil(store.editDraft)
        let repaired = try XCTUnwrap(store.archive)
        XCTAssertTrue(repaired.hasCanonicalLayout && repaired.hasCanonicalUUID && repaired.permitsEditing)
        XCTAssertEqual(repaired.packages.count, 52)
        XCTAssertEqual(repaired.packages.map(\.titleID), archive.packages.map(\.titleID))
        XCTAssertEqual(repaired.packages.map(\.metadata), archive.packages.map(\.metadata))
        XCTAssertEqual(repaired.files.map(\.hash), archive.files.map(\.hash))
        try NUPArchive(url: url).verify(deep: true, context: JobContext())
        let finished = try Data(contentsOf: url)
        _ = try ArchiveRepair.correctOnOpen(repaired, context: JobContext())
        XCTAssertEqual(try Data(contentsOf: url), finished)
    }

    func testAppendedPackageTOCConversionPreservesOriginal() throws {
        let url = try appendedPackagesFixture(), before = try Data(contentsOf: url)
        let source = try NUPArchive(url: url, validation: .browsing)
        let converted = try source.converted(to: root.appendingPathComponent("raw.nup"),
                                             options: .init(codec: .raw), context: JobContext())
        XCTAssertTrue(converted.permitsEditing)
        XCTAssertEqual(converted.packages.map(\.titleID), source.packages.map(\.titleID))
        try converted.verify(deep: true, context: JobContext())
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testAppendedPackageTOCRecoversEvenWithOverwrittenFrontTable() throws {
        let url = try appendedPackagesFixture(), before = try Data(contentsOf: url)
        for phase in 0...4 {
            try interruptedLayout(url, phase: phase)
            let restored = try NUPArchive(url: url, validation: .browsing)
            XCTAssertTrue(restored.hasAppendedPackageTOC)
            XCTAssertEqual(try Data(contentsOf: url), before)
        }
        try interruptedLayout(url, phase: 4, committed: true)
        try NUPArchive(url: url).verify(deep: true, context: JobContext())
    }

    func testAppendedPackageTOCRejectsAmbiguousOrDamagedTables() throws {
        let url = try appendedPackagesFixture(), before = try Data(contentsOf: url)
        let start = try integer(before.uint(8, 8))
        let dirs = 48 + 3 * 64, files = dirs + 6 * 24
        func rejects(_ change: (inout Data) -> Void, rehash: Bool = true) throws {
            var bytes = before
            change(&bytes)
            if rehash { bytes.put(Data(bytes.suffix(from: start)).sha256, at: 24) }
            try bytes.write(to: url)
            XCTAssertThrowsError(try NUPArchive(url: url, validation: .browsing))
            XCTAssertFalse(try ArchiveDiagnosis.inspect(url).canRepair)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
        try rejects { $0[128] ^= 1 }
        try rejects { $0[128 + 48] ^= 1 }
        try rejects { $0.put(144, at: 56, width: 8) }
        try rejects { $0.put(128, at: start + files + 16, width: 8) }
        try rejects { $0.put(UInt64(start), at: start + 48 + 32, width: 8) }
        try rejects { $0[start + dirs + 3 * 24 + 16] ^= 1 }
        try rejects { $0[start + dirs + 16] ^= 1 }
        try rejects({ $0[start + 48] ^= 1 }, rehash: false)
    }
}
