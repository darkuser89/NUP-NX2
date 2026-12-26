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
