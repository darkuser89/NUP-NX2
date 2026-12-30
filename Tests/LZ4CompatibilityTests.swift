import XCTest
@testable import NUPStudio

extension NUPCoreTests {
    // Independent raw LZ4 fixture: one literal A, a 4090-byte overlapping
    // match (distance 1), then the required five final literals BCDEF.
    private var lz4PlainBlock: Data { Data(repeating: 65, count: 4091) + Data("BCDEF".utf8) }
    private var lz4CompressedBlock: Data {
        Data([0x1f, 65, 1, 0] + [UInt8](repeating: 255, count: 15) + [246, 0x50, 66, 67, 68, 69, 70])
    }

    private func lz4Extent(_ blocks: [Data], shift: UInt64 = 12) -> Data {
        var data = Data("LZ4B".utf8)
        data.appendLE(shift, width: 4)
        data.appendLE(UInt64(blocks.count), width: 4)
        data.appendLE(0, width: 4)
        var offset = UInt64(16 + (blocks.count + 1) * 8)
        data.appendLE(offset, width: 8)
        for block in blocks { offset += UInt64(block.count); data.appendLE(offset, width: 8) }
        for block in blocks { data.append(block) }
        return data
    }

    private func consumeLZ4(_ extent: Data, plain: Data, hash: Data? = nil,
                            context: JobContext = JobContext(), sink: (Data) throws -> Void = { _ in }) throws {
        let url = try write(UUID().uuidString + ".bin", extent)
        let input = try regularFile(url); defer { try? input.close() }
        let file = NUPFile(name: "lz4.bin", size: UInt64(plain.count), offset: 0,
                           storedSize: UInt64(extent.count), hash: hash ?? plain.sha256, codec: 2)
        try StreamCodec.consume(file, input: input, context: context, sink: sink)
    }

    func testLZ4BOpenVerifyExtractAndMetadataPreserveExtents() throws {
        let plain = lz4PlainBlock + Data("tail".utf8)
        let extent = lz4Extent([lz4CompressedBlock, Data("tail".utf8)])
        try write("lz4-dump/romfs/lz4.bin", plain)
        try write("lz4-dump/romfs/raw.txt", Data([7, 8, 9]))
        try write("lz4-dump/romfs/zstd.bin", Data(repeating: 68, count: 8192))
        try write("lz4-dump/romfs/zz-empty.bin", Data())
        let url = root.appendingPathComponent("lz4.nup")
        try NUPWriter.pack(source: root.appendingPathComponent("lz4-dump"), destination: url,
                           options: PackOptions(), context: JobContext())
        let initial = try NUPArchive(url: url)
        var bytes = try Data(contentsOf: url), toc = initial.toc
        while bytes.count % 16 != 0 { bytes.append(0) }
        let offset = bytes.count
        bytes.append(extent)
        let position = 48 + initial.packages.count * 64 + initial.directories.count * 24
        toc.put(UInt64(offset), at: position + 16, width: 8)
        toc.put(UInt64(extent.count), at: position + 24, width: 8)
        toc.put(2, at: position + 64, width: 1)
        bytes.put(toc, at: 128); bytes.put(toc.sha256, at: 24)
        bytes.put(UInt64(bytes.count), at: 64, width: 8)
        try bytes.write(to: url)

        let archive = try NUPArchive(url: url)
        XCTAssertEqual(archive.files[0].codec, 2)
        XCTAssertEqual(archive.compression.title(in: .de), "Gemischt: RAW + Zstandard + LZ4B")
        XCTAssertEqual(archive.compression.count(.raw), 1)
        XCTAssertEqual(archive.compression.count(.zstandard), 1)
        XCTAssertEqual(archive.compression.count(.lz4b), 1)
        XCTAssertEqual(try LibraryMetadataReader.read(url, context: JobContext()).item.compression, archive.compression)
        try archive.verify(deep: true, context: JobContext())
        let destination = root.appendingPathComponent("lz4-extracted")
        try archive.extract(package: 0, subtree: nil, destination: destination, context: JobContext())
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("romfs/lz4.bin")), plain)
        let edited = root.appendingPathComponent("lz4-edited.nup")
        try archive.saveMetadata(package: 0, changes: MetadataEdit(name: "LZ4", publisher: "", displayVersion: "", icon: nil),
                                 profile: .specification, destination: edited, context: JobContext())
        let updated = try NUPArchive(url: edited)
        XCTAssertEqual(updated.files[0].codec, 2)
        XCTAssertEqual(updated.files[0].offset, archive.files[0].offset)
        try updated.verify(deep: true, context: JobContext())
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testLZ4BRejectsMalformedHeadersTablesAndBlocks() throws {
        let plain = lz4PlainBlock + Data("tail".utf8)
        let valid = lz4Extent([lz4CompressedBlock, Data("tail".utf8)])
        // Header, shift bounds, count, flags, first offset, monotonicity,
        // extent bounds, oversized block and extra trailing bytes.
        let mutations: [(Int, UInt64, Int)] = [
            (0, 0, 1), (4, 11, 4), (4, 17, 4), (8, 1, 4), (8, UInt64(UInt32.max), 4),
            (12, 1, 4), (16, 39, 8), (24, 40, 8), (24, UInt64(valid.count + 1), 8),
            (32, UInt64(valid.count - 1), 8), (40, 0, 4)
        ]
        for (offset, value, width) in mutations {
            var damaged = valid; damaged.put(value, at: offset, width: width)
            XCTAssertThrowsError(try consumeLZ4(damaged, plain: plain), "offset \(offset), value \(value)")
        }
        XCTAssertThrowsError(try consumeLZ4(valid + Data([0]), plain: plain))
        XCTAssertThrowsError(try consumeLZ4(Data(valid.prefix(15)), plain: plain))
        XCTAssertThrowsError(try consumeLZ4(Data(valid.dropLast()), plain: plain))
        XCTAssertThrowsError(try consumeLZ4(valid, plain: plain, hash: Data(count: 32)))
        // Apple's buffer API returns capacity for truncated output: the decoder
        // must reserve a sentinel byte to detect this oversized expansion.
        XCTAssertThrowsError(try consumeLZ4(lz4Extent([lz4CompressedBlock]), plain: Data(lz4PlainBlock.dropLast())))
        XCTAssertThrowsError(try consumeLZ4(lz4Extent([]), plain: Data()))
    }

    func testLZ4BChecksRawBlocksAndCancellation() throws {
        let plain = lz4PlainBlock + Data("tail".utf8)
        let extent = lz4Extent([lz4PlainBlock, Data("tail".utf8)])
        var decoded = Data()
        try consumeLZ4(extent, plain: plain) { decoded.append($0) }
        XCTAssertEqual(decoded, plain)
        let context = JobContext()
        XCTAssertThrowsError(try consumeLZ4(extent, plain: plain, context: context) { _ in context.cancel() }) {
            XCTAssertTrue($0 is CancellationError)
        }
    }

    func testLZ4BPagesLargeOffsetTables() throws {
        let blocks = [Data](repeating: lz4CompressedBlock, count: 8193)
        var plain = Data()
        for _ in blocks { plain.append(lz4PlainBlock) }
        var sizes: [Int] = []
        try consumeLZ4(lz4Extent(blocks), plain: plain) { sizes.append($0.count) }
        XCTAssertEqual(sizes, Array(repeating: StreamCodec.chunkSize, count: 32) + [4096])
        var damaged = lz4Extent(blocks)
        damaged.put(0, at: 16 + 8192 * 8, width: 8)
        XCTAssertThrowsError(try consumeLZ4(damaged, plain: plain))
    }

    func testLZ4BMixedBatchesPreserveTailAndValidateEveryBlock() throws {
        let raw = Data(repeating: 12, count: 4096)
        var blocks: [Data] = []
        var plain = Data()
        for index in 0..<512 {
            let compressed = index >= 256 && index.isMultiple(of: 2)
            blocks.append(compressed ? lz4CompressedBlock : raw)
            plain.append(compressed ? lz4PlainBlock : raw)
        }
        blocks.append(Data("end".utf8))
        plain.append(blocks.last!)
        var chunks = [Data]()
        try consumeLZ4(lz4Extent(blocks), plain: plain) { chunks.append($0) }
        XCTAssertEqual(chunks.map(\.count), [1 << 20, 1 << 20, 3])
        XCTAssertEqual(chunks.reduce(Data(), +), plain)
        // Total stored size is unchanged, but one block now exceeds 4 KiB.
        var bad = lz4Extent(blocks)
        let edge = 16 + 14 * 8
        bad.put(try bad.uint(edge, 8) + 1, at: edge, width: 8)
        XCTAssertThrowsError(try consumeLZ4(bad, plain: plain) { _ in XCTFail("Invalid batch escaped") })
        let job = JobContext()
        var delivered = 0
        XCTAssertThrowsError(try consumeLZ4(lz4Extent(blocks), plain: plain, context: job) { _ in
            delivered += 1
            job.cancel()
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(delivered, 1)
    }

    private func noncanonicalUUIDFixture() throws -> URL {
        var options = PackOptions(); options.name = "UUID compatibility"
        let source = try fixture()
        var npdm = Data(count: 192)
        npdm.put(Data("META".utf8), at: 0)
        npdm.put(128, at: 0x70, width: 4); npdm.put(64, at: 0x74, width: 4)
        npdm.put(Data("ACI0".utf8), at: 128); npdm.put(0x040074A01BF12000, at: 144, width: 8)
        try write("dump/base/exefs/main.npdm", npdm)
        let url = root.appendingPathComponent("uuid.nup")
        try NUPWriter.pack(source: source, destination: url, options: options, context: JobContext())
        let archive = try NUPArchive(url: url)
        let handle = try regularFile(archive.url, writable: true)
        defer { try? handle.close() }
        try handle.seek(toOffset: 80)
        try handle.write(contentsOf: Data(repeating: 0x42, count: 16))
        return archive.url
    }

    func testBrowsingNoncanonicalUUIDAllowsVerifiedReadsButRejectsWrites() throws {
        let url = try noncanonicalUUIDFixture(), before = try Data(contentsOf: url)
        XCTAssertThrowsError(try NUPArchive(url: url))
        let archive = try NUPArchive(url: url, validation: .browsing)
        XCTAssertFalse(archive.hasCanonicalUUID); XCTAssertFalse(archive.permitsEditing)
        try archive.verify(deep: true, context: JobContext())
        let metadata = try LibraryMetadataReader.read(url, context: JobContext())
        XCTAssertEqual(metadata.item.title, "UUID compatibility")
        let target = root.appendingPathComponent("uuid-extracted")
        try archive.extract(package: 0, subtree: nil, destination: target, context: JobContext())
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("romfs/large.bin")),
                       Data(repeating: 65, count: 3 * 1024 * 1024 + 133))
        let copy = root.appendingPathComponent("uuid-edit.nup")
        XCTAssertThrowsError(try archive.saveMetadata(package: 0,
            changes: MetadataEdit(name: "Blocked", publisher: "", displayVersion: "", icon: nil),
            profile: .specification, destination: copy, context: JobContext()))
        XCTAssertFalse(fm.fileExists(atPath: copy.path))
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testBrowsingKeepsCodecAndPackageStructureValidation() throws {
        let archive = try packed()
        let fileStart = 48 + archive.packages.count * 64 + archive.directories.count * 24
        let unknownCodec = try mutate(archive) { $0.put(99, at: fileStart + 64, width: 1) }
        XCTAssertThrowsError(try NUPArchive(url: unknownCodec, validation: .browsing))
        let duplicateBase = try mutate(archive) { $0.put(0, at: 48 + 64 + 24, width: 1) }
        XCTAssertThrowsError(try NUPArchive(url: duplicateBase, validation: .browsing))
        let missingStandalone = try mutate(archive) { $0.put(2, at: 48 + 24, width: 1) }
        XCTAssertThrowsError(try NUPArchive(url: missingStandalone, validation: .browsing))
        let valid = try NUPArchive(url: archive.url, validation: .browsing)
        XCTAssertTrue(valid.hasCanonicalUUID); XCTAssertTrue(valid.permitsEditing)
    }

    @MainActor func testOpenModesRequireConsentAndKeepReadOnlySnapshotsLocked() async throws {
        let url = try noncanonicalUUIDFixture(), before = try Data(contentsOf: url)
        let suite = "OpenMode-\(UUID())", preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: preferences)
        XCTAssertEqual(ArchiveOpenMode.selected(in: preferences), .ask)
        preferences.set(ArchiveOpenMode.readOnly.rawValue, forKey: ArchiveOpenMode.key)
        store.open(url)
        try await waitForWorkspaceJob(store)
        XCTAssertTrue(store.isProtected(url))
        XCTAssertNil(store.repairReport)
        XCTAssertEqual(try Data(contentsOf: url), before)

        preferences.removeObject(forKey: ArchiveOpenMode.key)
        store.open(url)
        try await waitForWorkspaceJob(store)
        let report = try XCTUnwrap(store.repairReport)
        XCTAssertTrue(report.uuidOnly && report.canRepair)
        XCTAssertEqual(try Data(contentsOf: url), before)
        store.repair(report)
        try await waitForWorkspaceJob(store)
        XCTAssertTrue(try XCTUnwrap(store.archive).permitsEditing)
        XCTAssertNil(store.repairReport)
        let repaired = try Data(contentsOf: url)
        XCTAssertNotEqual(repaired, before)

        preferences.set(ArchiveOpenMode.readOnly.rawValue, forKey: ArchiveOpenMode.key)
        store.open(url)
        try await waitForWorkspaceJob(store)
        let snapshot = try XCTUnwrap(store.archive)
        XCTAssertTrue(snapshot.hasCanonicalUUID && snapshot.openedReadOnly)
        XCTAssertFalse(snapshot.permitsEditing)
        XCTAssertNil(store.editDraft)
        try snapshot.verify(deep: true, context: JobContext())
        let target = root.appendingPathComponent("locked-extraction")
        try snapshot.extract(package: 0, subtree: nil, destination: target, context: JobContext())
        XCTAssertTrue(fm.fileExists(atPath: target.appendingPathComponent("romfs/large.bin").path))
        XCTAssertEqual(try Data(contentsOf: url), repaired)
    }

    @MainActor func testWorkspaceOpensLockedUUIDReadOnlyAndRepairsWhenWritable() async throws {
        let url = try noncanonicalUUIDFixture(), before = try Data(contentsOf: url)
        let suite = "NUPUUIDBrowsing-\(UUID().uuidString)", preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(ArchiveOpenMode.automatic.rawValue, forKey: ArchiveOpenMode.key)
        let store = WorkspaceStore(defaults: preferences)
        func finish() async throws {
            let deadline = Date().addingTimeInterval(10)
            while store.busy {
                if Date() > deadline { throw NUPError("UUID browsing did not finish") }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        store.open(url); try await finish()
        XCTAssertEqual(store.archive?.url, url); XCTAssertNil(store.error); XCTAssertNil(store.repairReport)
        XCTAssertFalse(try XCTUnwrap(store.archive).permitsEditing)
        XCTAssertNil(store.editDraft); XCTAssertFalse(store.canApplyEdits)
        store.discardEdits()
        store.editFiles(directory: 0, removing: [0])
        store.save(changes: MetadataEdit(name: "Blocked", publisher: "", displayVersion: "", icon: nil))
        XCTAssertNil(store.editDraft); XCTAssertEqual(try Data(contentsOf: url), before)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        let report = try ArchiveDiagnosis.inspectUUID(url)
        XCTAssertTrue(report.uuidOnly); XCTAssertEqual(report.repairTargets, [.uuid])
        XCTAssertTrue(report.canRepair); XCTAssertTrue(report.uuidChanged)
        store.open(url); try await finish()
        XCTAssertNil(store.error); XCTAssertNil(store.repairReport)
        XCTAssertTrue(try XCTUnwrap(store.archive).permitsEditing)
        XCTAssertNotNil(store.editDraft)
        var expected = before
        expected.put(try ArchiveDiagnosis.uuid(toc: XCTUnwrap(store.archive).toc), at: 80)
        XCTAssertEqual(try Data(contentsOf: url), expected)
        try store.archive?.verify(deep: true, context: JobContext())
    }

    func foldersFirstFixture(badUUID: Bool = true) throws -> (URL, Data) {
        let source = try fixture()
        try write("dump/base/control.nacp")
        try write("dump/base/icon.dat")
        try write("dump/base/romfs/zzDir/leaf")
        try write("dump/base/romfs/zzDir/ZFolder/object")
        try write("dump/base/romfs/zzDir/A.bin")
        let packed = root.appendingPathComponent("packed.nup")
        try NUPWriter.pack(source: source, destination: packed, options: PackOptions(), context: JobContext())
        let url = root.appendingPathComponent("folders-first.nup")
        let archive = try NUPArchive(url: packed).converted(to: url, options: .init(codec: .lz4b), context: JobContext())
        XCTAssertGreaterThan(archive.compression.count(.lz4b), 0)
        let original = try Data(contentsOf: url)
        var bytes = original, toc = archive.toc
        let dirs = archive.directories.count, dirStart = 48 + archive.packages.count * 64
        let slots = dirStart + dirs * 24 + archive.files.count * 80
        for (index, directory) in archive.directories.enumerated() {
            let first = try integer(toc.uint(dirStart + index * 24 + 8, 4))
            let grouped = directory.children.filter { $0 < dirs } + directory.children.filter { $0 >= dirs }
            for (slot, node) in grouped.enumerated() { toc.put(UInt64(node), at: slots + (first + slot) * 4, width: 4) }
        }
        bytes.put(toc, at: 128); bytes.put(toc.sha256, at: 24)
        if badUUID { bytes[80] ^= 0xff }
        try bytes.write(to: url)
        return (url, original)
    }

    @MainActor func testFoldersFirstAutomaticRepairOnlyOnExplicitOpen() async throws {
        let (url, expected) = try foldersFirstFixture()
        let before = try Data(contentsOf: url)
        XCTAssertThrowsError(try NUPArchive(url: url))
        let source = try NUPArchive(url: url, validation: .browsing)
        XCTAssertEqual(source.orderRepairs.count, 3)
        XCTAssertFalse(source.permitsEditing)
        _ = try LibraryMetadataReader.read(url, context: JobContext())
        let report = try ArchiveInspection.inspect(url, deep: true)
        XCTAssertTrue(report.repairsOrder && report.uuidChanged && report.canRepair)
        XCTAssertEqual(report.fileCheck?.failed, 0)
        XCTAssertEqual(try Data(contentsOf: url), before)
        let suite = "Order-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(ArchiveOpenMode.automatic.rawValue, forKey: ArchiveOpenMode.key)
        let history = StudioHistory(file: root.appendingPathComponent("order-history.sqlite"))
        let store = WorkspaceStore(defaults: preferences, history: history)
        func open() async throws {
            store.open(url)
            let deadline = Date().addingTimeInterval(10)
            while store.busy {
                if Date() > deadline { throw NUPError("Open timed out") }
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertNil(store.error); XCTAssertNil(store.repairReport)
        }
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        try await open()
        XCTAssertNotNil(store.archive); XCTAssertNil(store.editDraft)
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertFalse(try history.events().contains { $0.kind == .repair })
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try await open()
        let updated = try XCTUnwrap(store.archive)
        XCTAssertTrue(updated.permitsEditing && updated.hasCanonicalUUID && updated.orderRepairs.isEmpty)
        XCTAssertNotNil(store.editDraft)
        XCTAssertEqual(updated.revision.inode, source.revision.inode)
        XCTAssertEqual(try Data(contentsOf: url), expected)
        let repairs = try history.events().filter { $0.kind == .repair }
        XCTAssertEqual(repairs.count, 1)
        XCTAssertEqual(repairs.first?.url, updated.url)
        XCTAssertEqual(repairs.first?.detail, L10n.text("Sortierung und UUID automatisch korrigiert · Bearbeitung möglich."))
        try updated.verify(deep: true, context: JobContext())
        try await open()
        XCTAssertEqual(store.archive?.revision, updated.revision)
        XCTAssertEqual(try history.events().filter { $0.kind == .repair }.count, 1)
    }

    func testAutomaticRepairRetriesAttributeChangeOnly() throws {
        let (url, expected) = try foldersFirstFixture()
        let before = try Data(contentsOf: url)
        let report = try ArchiveDiagnosis.inspect(url)
        let source = try XCTUnwrap(report.source)
        let mode = source.revision.permissions
        try fm.setAttributes([.posixPermissions: NSNumber(value: mode ^ 0o040)], ofItemAtPath: url.path)
        XCTAssertThrowsError(try ArchiveRepair.correctOnOpen(source, context: JobContext()))
        XCTAssertEqual(try Data(contentsOf: url), before)
        try fm.setAttributes([.posixPermissions: NSNumber(value: mode)], ofItemAtPath: url.path)
        let fresh = try NUPArchive(url: url, validation: .browsing)
        XCTAssertTrue(fresh.revision.differsOnlyInChangeTime(from: source.revision))
        XCTAssertThrowsError(try ArchiveRepair.apply(report))
        let repaired = try ArchiveRepair.correctOnOpen(source, context: JobContext())
        XCTAssertTrue(repaired.permitsEditing)
        XCTAssertEqual(try Data(contentsOf: url), expected)
    }

    func testAutomaticRepairRejectsChangedModificationTime() throws {
        let (url, _) = try foldersFirstFixture()
        let source = try NUPArchive(url: url, validation: .browsing)
        let before = try Data(contentsOf: url)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1234567890)], ofItemAtPath: url.path)
        XCTAssertThrowsError(try ArchiveRepair.correctOnOpen(source, context: JobContext()))
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testFoldersFirstManualRepairAndConversionPreserveValidUUID() throws {
        let (url, original) = try foldersFirstFixture(badUUID: false)
        let before = try Data(contentsOf: url)
        let report = try ArchiveDiagnosis.inspect(url)
        XCTAssertTrue(report.repairsOrder); XCTAssertFalse(report.uuidChanged)
        let source = try XCTUnwrap(report.source)
        let copy = try source.converted(to: root.appendingPathComponent("converted.nup"), options: .init(), context: JobContext())
        XCTAssertTrue(copy.orderRepairs.isEmpty && copy.permitsEditing)
        XCTAssertEqual(try Data(contentsOf: url), before)
        let repaired = try ArchiveRepair.apply(report)
        XCTAssertEqual(source.uuid, repaired.uuid)
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertThrowsError(try ArchiveRepair.apply(report))
    }

    func testFoldersFirstRollbackAndRecovery() throws {
        final class Box: @unchecked Sendable { weak var job: JobContext? }
        let (url, original) = try foldersFirstFixture()
        let before = try Data(contentsOf: url)
        for step in [0.8, 0.9] {
            let box = Box()
            let job = JobContext { progress, _ in if progress == step { box.job?.cancel() } }
            box.job = job
            let source = try NUPArchive(url: url, validation: .browsing)
            XCTAssertThrowsError(try ArchiveRepair.correctOnOpen(source, context: job)) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertEqual(try Data(contentsOf: url), before)
            try ArchiveContentJournal.requireNoPendingChanges(at: url)
        }
        for step in 0...3 {
            let source = try NUPArchive(url: url, validation: .browsing)
            let plan = try ArchiveFilePlan.repair(source, context: JobContext())
            let file = try regularFile(url, writable: true)
            try ArchiveContentJournal(archive: source, plan: plan).prepare(url: url, file: file)
            if step >= 1 { try plan.writeTOC(to: file) }
            if step >= 2 { try plan.writeHeader(to: file) }
            if step == 3 { try ArchiveContentJournal.markCommitted(url: url) }
            try file.close()
            _ = try NUPArchive(url: url, validation: .browsing)
            XCTAssertEqual(try Data(contentsOf: url), step == 3 ? original : before)
            try ArchiveContentJournal.requireNoPendingChanges(at: url)
        }
    }

    func testFoldersFirstRejectsReversedFilesDuplicateNamesAndBadChecksum() throws {
        let (url, _) = try foldersFirstFixture()
        let source = try NUPArchive(url: url, validation: .browsing)
        let dc = source.directories.count, ds = 48 + source.packages.count * 64
        let files = ds + dc * 24, slots = files + source.files.count * 80
        let first = try integer(source.toc.uint(ds + 8, 4))
        let control = try XCTUnwrap(source.files.firstIndex { $0.name == "control.nacp" })
        let exefs = try XCTUnwrap(source.packages[0].exefs)
        for variant in 0...2 {
            var bytes = try Data(contentsOf: url), toc = source.toc
            if variant == 0 {
                let at = slots + (first + 2) * 4
                let a = try toc.bytes(at, 4)
                toc.put(try toc.bytes(at + 4, 4), at: at); toc.put(a, at: at + 4)
            } else if variant == 1 {
                toc.put(try toc.bytes(ds + exefs * 24, 8), at: files + control * 80)
            }
            bytes.put(toc, at: 128); bytes.put(toc.sha256, at: 24)
            if variant == 2 { bytes[24] ^= 1 }
            let broken = try write("invalid-\(variant).nup", bytes)
            XCTAssertThrowsError(try NUPArchive(url: broken, validation: .browsing))
            XCTAssertFalse(try ArchiveDiagnosis.inspect(broken).canRepair)
            XCTAssertEqual(try Data(contentsOf: broken), bytes)
        }
    }

    func testFoldersFirstRefusesUnrelatedChangesDuringRecovery() throws {
        let (url, _) = try foldersFirstFixture()
        let source = try NUPArchive(url: url, validation: .browsing)
        let plan = try ArchiveFilePlan.repair(source, context: JobContext())
        let file = try regularFile(url, writable: true)
        try ArchiveContentJournal(archive: source, plan: plan).prepare(url: url, file: file)
        try plan.writeTOC(to: file)
        try file.seek(toOffset: 128 + 48)
        try file.write(contentsOf: Data([source.toc[48] ^ 1]))
        try file.close()
        let changed = try Data(contentsOf: url)
        XCTAssertThrowsError(try NUPArchive(url: url, validation: .browsing))
        XCTAssertEqual(try Data(contentsOf: url), changed)
        XCTAssertTrue(fm.fileExists(atPath: ArchiveContentJournal.journals(for: url).pending.path))
    }

    func testFocusedUUIDRepairChangesOnlyUUIDAndDoesNotInterpretPackageEvidence() throws {
        // The ordinary fixture intentionally has a minimal, non-META NPDM.
        // UUID repair derives a field from the validated TOC without changing
        // or guessing any package identity based on embedded program metadata.
        let initial = try packed()
        var before = try Data(contentsOf: initial.url)
        before.put(Data(repeating: 0x42, count: 16), at: 80)
        try before.write(to: initial.url)
        XCTAssertFalse(try ArchiveDiagnosis.inspect(initial.url).blockers.isEmpty)
        let report = try ArchiveDiagnosis.inspectUUID(initial.url)
        XCTAssertTrue(report.uuidOnly); XCTAssertTrue(report.canRepair)
        XCTAssertEqual(report.repairTargets, [.uuid]); XCTAssertTrue(report.packages.isEmpty)
        XCTAssertEqual(report.proposed?.toc, initial.toc)
        XCTAssertEqual(try Data(contentsOf: initial.url), before)
        let source = try XCTUnwrap(report.source)
        let repaired = try ArchiveRepair.apply(report, selection: [.uuid])
        var expected = before; expected.put(initial.uuid, at: 80)
        XCTAssertEqual(try Data(contentsOf: initial.url), expected)
        XCTAssertEqual(repaired.revision.inode, source.revision.inode)
        XCTAssertTrue(repaired.hasCanonicalUUID); XCTAssertTrue(repaired.permitsEditing)
        try repaired.verify(deep: true, context: JobContext())
        let healthy = try ArchiveDiagnosis.inspectUUID(initial.url)
        XCTAssertFalse(healthy.canRepair); XCTAssertTrue(healthy.repairTargets.isEmpty)
        XCTAssertThrowsError(try ArchiveRepair.apply(healthy))
    }

    func testFocusedUUIDRepairRollsBackCancellationAndRefusesStalePreview() throws {
        let url = try noncanonicalUUIDFixture(), before = try Data(contentsOf: url)
        for phase in [0.8, 0.9] {
            let report = try ArchiveDiagnosis.inspectUUID(url)
            final class Box: @unchecked Sendable { var context: JobContext? }
            let box = Box()
            let cancelAt = phase == 0.8 ? L10n.text("Reparaturdatensätze korrigiert …") : L10n.text("Prüfe reparierte NUP …")
            box.context = JobContext { _, message in if message.text(in: L10n.language) == cancelAt { box.context?.cancel() } }
            defer { box.context = nil }
            XCTAssertThrowsError(try ArchiveRepair.apply(report, context: box.context!)) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertEqual(try Data(contentsOf: url), before)
            XCTAssertFalse(fm.fileExists(atPath: ArchiveRepairJournal.journals(for: url).pending.path))
        }
        let report = try ArchiveDiagnosis.inspectUUID(url)
        var changed = before; changed.put(Data(repeating: 0x43, count: 16), at: 80)
        try changed.write(to: url)
        XCTAssertThrowsError(try ArchiveRepair.apply(report))
        XCTAssertEqual(try Data(contentsOf: url), changed)
    }
}
