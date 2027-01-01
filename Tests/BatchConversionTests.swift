import XCTest
@testable import NUPStudio

extension NUPCoreTests {
    func testWholeLibraryToRAWOnlyConvertsMixedArchives() throws {
        let raw = try packed(options: PackOptions(codec: .raw))
        let cached = try LibraryMetadataReader.read(raw.url, context: JobContext()).item
        for codec in [NUPCompressionCodec.zstandard, .lz4b] {
            let url = root.appendingPathComponent("\(codec.shortName).nup")
            let mixed = try raw.converted(to: url, options: .init(codec: codec), context: JobContext())
            XCTAssertGreaterThan(mixed.compression.count(.raw), 0)
            XCTAssertGreaterThan(mixed.compression.count(codec), 0)
        }
        let library = try LibraryScanner.scan(root)
        XCTAssertEqual(library.entries.count, 3)
        let options = ArchiveConversionOptions(codec: .raw)
        let tasks = library.entries.map { entry in
            // A stale RAW preview from a different file must not hide compressed data.
            let source = ConversionSource(entry, cached: cached)
            return ConversionTask(source: source, destination: source.destination(options: options))
        }
        let untouched = try XCTUnwrap(tasks.first { $0.source.id.lastPathComponent == "game.nup" })
        XCTAssertTrue(untouched.source.alreadyMatches(.raw))
        XCTAssertEqual(tasks.filter { $0.source.alreadyMatches(.raw) }.count, 1)
        let report = BatchConversion.run(tasks, options: options, deleteOriginals: true, context: JobContext())
        XCTAssertEqual(report.items.map(\.id), tasks.map(\.source.id))
        XCTAssertEqual(report.errorCount, 0)
        XCTAssertEqual(report.items.filter(\.skipped).map(\.id), [untouched.source.id])
        XCTAssertEqual(report.deleted, Set(tasks.map(\.source.id).filter { $0 != untouched.source.id }))
        XCTAssertTrue(report.summary.text(in: .de).contains("Übersprungen: 1"))
        XCTAssertFalse(fm.fileExists(atPath: untouched.destination.path))
        try raw.revision.requireCurrent(at: raw.url)
        let outputs = report.items.compactMap(\.output)
        XCTAssertEqual(outputs.count, 2)
        for url in outputs {
            let output = try NUPArchive(url: url)
            XCTAssertTrue(output.compression.isRawOnly)
            try output.verify(deep: true, context: JobContext())
        }
        XCTAssertEqual(try XCTUnwrap(library.applying(report)).entries.count, 3)
    }

    func testBatchRAWDoesNotReserveDestinationOfSkippedFile() throws {
        let seed = try batchSource("same")
        let compressed = try NUPArchive(url: seed.id).converted(to: root.appendingPathComponent("same-ZSTD.nup"),
                                                               options: .init(codec: .zstandard), context: JobContext())
        let entry = try XCTUnwrap(LibraryScanner.scan(root).entries.first { $0.name == compressed.url.lastPathComponent })
        let options = ArchiveConversionOptions(codec: .raw)
        let tasks = [seed, ConversionSource(entry)].map {
            ConversionTask(source: $0, destination: $0.destination(options: options, folder: root))
        }
        XCTAssertEqual(tasks[0].destination, tasks[1].destination)
        let report = BatchConversion.run(tasks, options: options, context: JobContext())
        XCTAssertEqual(report.errorCount, 0)
        XCTAssertEqual(report.items.map(\.skipped), [true, false])
        XCTAssertEqual(report.items.last?.output?.lastPathComponent, "same-RAW.nup")
        XCTAssertTrue(report.deleted.isEmpty)
        try XCTUnwrap(seed.revision).requireCurrent(at: seed.id)
    }

    func testBatchRAWLeavesMatchingOriginalsUntouchedEvenWithDeletionEnabled() throws {
        let raw = try batchSource("already-RAW")
        let misleading = try batchSource("different-name-LZ4B")
        let options = ArchiveConversionOptions(codec: .raw)
        let tasks = [raw, misleading].map { ConversionTask(source: $0, destination: $0.destination(options: options)) }
        XCTAssertEqual(tasks[0].destination, raw.id)
        let report = BatchConversion.run(tasks, options: options, deleteOriginals: true, context: JobContext())
        XCTAssertEqual(report.skippedCount, 2)
        XCTAssertEqual(report.errorCount, 0)
        XCTAssertTrue(report.deleted.isEmpty)
        XCTAssertTrue(report.items.allSatisfy { $0.output == nil })
        XCTAssertFalse(fm.fileExists(atPath: tasks[1].destination.path))
        for task in tasks { try XCTUnwrap(task.source.revision).requireCurrent(at: task.source.id) }
    }

    func testBatchNormalizesCodecNamesAndKeepsOriginalOnCollision() throws {
        let source = try batchSource("Spiel-RAW-ZSTD")
        let options = ArchiveConversionOptions(codec: .lz4b)
        let adjacent = source.destination(options: options)
        XCTAssertEqual(adjacent.lastPathComponent, "Spiel-LZ4B.nup")
        XCTAssertEqual(source.destination(options: options, folder: root).lastPathComponent, "Spiel-LZ4B.nup")
        let existing = Data("existing".utf8)
        try existing.write(to: adjacent)
        let task = ConversionTask(source: source, destination: adjacent)
        let report = BatchConversion.run([task], options: options, deleteOriginals: true, context: JobContext())
        XCTAssertEqual(report.errorCount, 1)
        XCTAssertTrue(report.deleted.isEmpty)
        try XCTUnwrap(source.revision).requireCurrent(at: source.id)
        XCTAssertEqual(try Data(contentsOf: adjacent), existing)
    }

    func testBatchConversionOnRequestedSMBFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("Set NUP_STUDIO_SMB_TEST_FOLDER to test conversion on a network volume.")
        }
        let folder = URL(fileURLWithPath: path).appendingPathComponent(".nup-conversion-test-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        XCTAssertEqual(try ConversionPublication.mode(in: folder), .direct)
        let seed = try batchSource("local")
        let created = folder.appendingPathComponent("packed.nup")
        try NUPWriter.pack(source: root.appendingPathComponent("local/dump"), destination: created,
                           options: PackOptions(), context: JobContext())
        let remote = try NUPArchive(url: created)
        try remote.verify(deep: true, context: JobContext())
        XCTAssertEqual(remote.files.map(\.hash), try NUPArchive(url: seed.id).files.map(\.hash))
        try fm.removeItem(at: created)
        let packed = try NUPArchive(url: seed.id).converted(to: root.appendingPathComponent("compressed.nup"),
                                                           options: .init(), context: JobContext())
        for name in ["A.nup", "B.nup"] {
            let url = folder.appendingPathComponent(name)
            try Data(contentsOf: packed.url).write(to: url, options: .withoutOverwriting)
            _ = try NUPArchive(url: url, recoverPendingMetadata: false)
        }
        let entries = try LibraryScanner.scan(folder).entries
        XCTAssertEqual(entries.map(\.name), ["A.nup", "B.nup"])
        let options = ArchiveConversionOptions(codec: .raw)
        let tasks = entries.map { entry in
            let source = ConversionSource(entry)
            return ConversionTask(source: source, destination: source.destination(options: options))
        }
        let report = BatchConversion.run(tasks, options: options, deleteOriginals: true, context: JobContext())
        XCTAssertEqual(report.deleted.count, 2, report.items.compactMap(\.error).joined(separator: "\n"))
        for task in tasks {
            XCTAssertFalse(fm.fileExists(atPath: task.source.id.path))
            let result = try NUPArchive(url: task.destination)
            XCTAssertEqual(result.files.map(\.hash), packed.files.map(\.hash))
            try result.verify(deep: true, context: JobContext())
        }
    }

    private func batchSource(_ name: String) throws -> ConversionSource {
        let dir = root.appendingPathComponent(name)
        try write(name + "/dump/base/romfs/test", Data(repeating: 77, count: 16384))
        var options = PackOptions()
        options.name = name
        options.codec = .raw
        let url = dir.appendingPathComponent(name + ".nup")
        try NUPWriter.pack(source: dir.appendingPathComponent("dump"), destination: url, options: options, context: JobContext())
        return ConversionSource(try XCTUnwrap(LibraryScanner.scan(dir).entries.first))
    }

    func testBatchKeepsOriginalsByDefaultAndPublishesToDifferentFolders() throws {
        let options = ArchiveConversionOptions(codec: .lz4b)
        let one = try batchSource("a"), two = try batchSource("b"), three = try batchSource("c")
        let tasks = [
            ConversionTask(source: one, destination: one.destination(options: options)),
            ConversionTask(source: two, destination: two.destination(options: options, folder: root)),
            ConversionTask(source: three, destination: root.appendingPathComponent("custom.nup"))
        ]
        XCTAssertEqual(tasks[0].destination.lastPathComponent, "a-LZ4B.nup")
        XCTAssertEqual(tasks[1].destination.lastPathComponent, "b-LZ4B.nup")
        let report = BatchConversion.run(tasks, options: options, context: JobContext())
        XCTAssertFalse(report.cancelled)
        XCTAssertEqual(report.items.map(\.id), tasks.map(\.source.id))
        XCTAssertTrue(report.deleted.isEmpty)
        for (item, task) in zip(report.items, tasks) {
            XCTAssertNil(item.error)
            try task.source.revision?.requireCurrent(at: item.id)
            let result = try NUPArchive(url: XCTUnwrap(item.output))
            XCTAssertEqual(result.files.first?.codec, 2)
            try result.verify(deep: true, context: JobContext())
        }
    }

    func testBatchRAWChecksOutputsBeforeRemovingCompressedOriginals() throws {
        let options = ArchiveConversionOptions(codec: .raw)
        let tasks = try [NUPCompressionCodec.lz4b, .zstandard].map { codec in
            let seed = try batchSource("seed-" + codec.shortName)
            let input = try NUPArchive(url: seed.id).converted(to: root.appendingPathComponent(codec.shortName + ".nup"),
                                                               options: .init(codec: codec), context: JobContext())
            XCTAssertGreaterThan(input.compression.count(codec), 0)
            let entries = try LibraryScanner.scan(root).entries
            let source = ConversionSource(try XCTUnwrap(entries.first { $0.relativePath == input.url.lastPathComponent }))
            return ConversionTask(source: source, destination: source.destination(options: options))
        }
        let report = BatchConversion.run(tasks, options: options, deleteOriginals: true, context: JobContext())
        XCTAssertEqual(report.deleted, Set(tasks.map(\.source.id)))
        for task in tasks {
            XCTAssertFalse(fm.fileExists(atPath: task.source.id.path))
            let output = try NUPArchive(url: task.destination)
            XCTAssertEqual(output.compression.title(in: .de), "RAW (unkomprimiert)")
            XCTAssertTrue(output.files.allSatisfy { $0.codec == 0 && $0.storedSize == $0.size })
            try output.verify(deep: true, context: JobContext())
        }
    }

    func testBatchOnlyDeletesAfterVerificationAndContinuesOnFailure() throws {
        let options = ArchiveConversionOptions()
        let good = try batchSource("one"), broken = try batchSource("two"), collision = try batchSource("three")
        let last = try batchSource("four")
        var bytes = try Data(contentsOf: broken.id)
        let offset = try XCTUnwrap(NUPArchive(url: broken.id).files.first?.offset)
        bytes[Int(offset)] ^= 1
        try bytes.write(to: broken.id)
        let corrupt = ConversionSource(try XCTUnwrap(LibraryScanner.scan(broken.id.deletingLastPathComponent()).entries.first))
        let tasks = [good, corrupt, collision, last].map { ConversionTask(source: $0, destination: $0.destination(options: options)) }
        let existing = Data("do not overwrite".utf8)
        try existing.write(to: tasks[2].destination)
        let report = BatchConversion.run(tasks, options: options, deleteOriginals: true, context: JobContext())
        XCTAssertEqual(report.deleted, [good.id, last.id])
        XCTAssertEqual(report.items.map { $0.error != nil }, [false, true, true, false])
        XCTAssertFalse(fm.fileExists(atPath: tasks[1].destination.path))
        XCTAssertEqual(try Data(contentsOf: corrupt.id), bytes)
        XCTAssertEqual(try Data(contentsOf: tasks[2].destination), existing)
        try collision.revision?.requireCurrent(at: collision.id)
        for item in report.items where item.deleted {
            XCTAssertFalse(fm.fileExists(atPath: item.id.path))
            let output = try NUPArchive(url: XCTUnwrap(item.output))
            try output.verify(deep: true, context: JobContext())
        }
    }

    func testBatchRejectsBothConflictingTargetsEvenThroughFolderAlias() throws {
        let first = try batchSource("a"), second = try batchSource("b"), good = try batchSource("c")
        let folder = root.appendingPathComponent("output", isDirectory: true)
        let alias = root.appendingPathComponent("alias", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
        let tasks = [
            ConversionTask(source: first, destination: folder.appendingPathComponent("same.nup")),
            ConversionTask(source: second, destination: alias.appendingPathComponent("same.nup")),
            ConversionTask(source: good, destination: folder.appendingPathComponent("good.nup"))
        ]
        let report = BatchConversion.run(tasks, options: .init(), deleteOriginals: true, context: JobContext())
        XCTAssertEqual(report.deleted, [good.id])
        XCTAssertEqual(report.errorCount, 2)
        XCTAssertTrue(report.items.prefix(2).allSatisfy { $0.error?.contains("same.nup") == true && $0.output == nil })
        XCTAssertFalse(fm.fileExists(atPath: tasks[0].destination.path))
        try XCTUnwrap(first.revision).requireCurrent(at: first.id)
        try XCTUnwrap(second.revision).requireCurrent(at: second.id)
        try NUPArchive(url: tasks[2].destination).verify(deep: true, context: JobContext())
        XCTAssertEqual(JobResult(message: report.summary, conversionReport: report).outcome, .warning)
    }

    func testBatchRejectsRedirectedAndReplacedFoldersAfterPreflight() throws {
        let sources = try ["first", "second", "third"].map { try batchSource($0) }
        let selected = root.appendingPathComponent("selected", isDirectory: true)
        let different = root.appendingPathComponent("different", isDirectory: true)
        let replaced = root.appendingPathComponent("replaced", isDirectory: true)
        for folder in [selected, different, replaced] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let tasks = zip(sources, [root!, selected, replaced]).map { source, folder in
            ConversionTask(source: source, destination: source.destination(options: .init(), folder: folder))
        }
        let once = DispatchSemaphore(value: 1)
        defer { once.signal() }
        let job = JobContext { _, _ in
            guard once.wait(timeout: .now()) == .success else { return }
            let manager = FileManager.default
            do {
                for folder in [selected, replaced] {
                    try manager.moveItem(at: folder, to: folder.appendingPathExtension("previous"))
                }
                try manager.createSymbolicLink(at: selected, withDestinationURL: different)
                try manager.createDirectory(at: replaced, withIntermediateDirectories: false)
            } catch { XCTFail(error.localizedDescription) }
        }
        let report = BatchConversion.run(tasks, options: .init(), deleteOriginals: true, context: job)
        XCTAssertEqual(report.deleted, [sources[0].id])
        XCTAssertEqual(report.errorCount, 2)
        for task in tasks.dropFirst() {
            try task.source.validate()
            XCTAssertFalse(fm.fileExists(atPath: task.destination.path))
        }
    }

    func testBatchChecksOriginalAliasAgainAfterCheckpointBeforeDeletion() throws {
        let source = try batchSource("seed")
        let folder = root.appendingPathComponent("destination", isDirectory: true)
        let alias = root.appendingPathComponent("selected", isDirectory: true)
        let other = root.appendingPathComponent("other", isDirectory: true)
        for url in [folder, other] { try fm.createDirectory(at: url, withIntermediateDirectories: false) }
        try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
        let task = ConversionTask(source: source, destination: alias.appendingPathComponent("output.nup", isDirectory: false))
        let report = BatchConversion.run([task], options: .init(), deleteOriginals: true, context: JobContext()) { _ in
            try self.fm.removeItem(at: alias)
            try self.fm.createSymbolicLink(at: alias, withDestinationURL: other)
        }
        XCTAssertEqual(report.errorCount, 1)
        XCTAssertTrue(report.deleted.isEmpty)
        try source.validate()
        XCTAssertFalse(fm.fileExists(atPath: task.destination.path))
        try NUPArchive(url: folder.appendingPathComponent("output.nup")).verify(deep: true, context: JobContext())
    }

    func testConversionRefusesOrphanedTransactionAtTarget() throws {
        let source = try batchSource("source")
        let target = root.appendingPathComponent("target.nup")
        let journal = MetadataTransaction.journals(for: target).pending
        let data = Data("pending transaction".utf8)
        try data.write(to: journal)
        let task = ConversionTask(source: source, destination: target)
        let report = BatchConversion.run([task], options: .init(), deleteOriginals: true, context: JobContext())
        XCTAssertEqual(report.errorCount, 1)
        XCTAssertTrue(report.deleted.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertEqual(try Data(contentsOf: journal), data)
        try XCTUnwrap(source.revision).requireCurrent(at: source.id)
        XCTAssertEqual(JobResult(message: report.summary, conversionReport: report).outcome, .failed)
    }

    func testBatchRefreshesStaleTargetEntryWithoutDuplicatingIt() throws {
        let source = try batchSource("seed")
        let target = try write("result.nup", Data([1]))
        let library = try LibraryScanner.scan(root)
        try fm.removeItem(at: target)
        let task = ConversionTask(source: source, destination: target)
        let report = BatchConversion.run([task], options: .init(), context: JobContext())
        XCTAssertEqual(report.errorCount, 0)
        let updated = try XCTUnwrap(library.applying(report))
        let results = updated.entries.filter { $0.relativePath == "result.nup" }
        XCTAssertEqual(results.count, 1)
        let entry = try XCTUnwrap(results.first)
        XCTAssertEqual(entry.size, try FileRevision(at: target).size)
        try ConversionSource(entry).validate()
    }

    func testBatchSkipsReplacedInputsAndNeverUsesAnInputAsOutput() throws {
        let a = try batchSource("a"), b = try batchSource("b"), c = try batchSource("c")
        let options = ArchiveConversionOptions()
        let tasks = [ConversionTask(source: a, destination: a.destination(options: options)),
                     ConversionTask(source: b, destination: b.destination(options: options)),
                     ConversionTask(source: c, destination: a.id)]
        let newContents = try Data(contentsOf: c.id)
        try newContents.write(to: b.id, options: .atomic)
        let report = BatchConversion.run(tasks, options: options, deleteOriginals: true, context: JobContext())
        XCTAssertEqual(report.deleted, [a.id])
        XCTAssertEqual(report.items.map { $0.error != nil }, [false, true, true])
        XCTAssertEqual(try Data(contentsOf: b.id), newContents)
        XCTAssertFalse(fm.fileExists(atPath: a.id.path))
        XCTAssertFalse(fm.fileExists(atPath: tasks[1].destination.path))
        try c.revision?.requireCurrent(at: c.id)
    }

    func testBatchStaleLocalDateStillRejectsReadOnlyAndDeletingTasks() throws {
        let queued = try batchSource("dated")
        let url = queued.id
        let contents = try Data(contentsOf: url)
        let date = try XCTUnwrap(queued.entry.modified).addingTimeInterval(5)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        for selection in [queued, ConversionSource(queued.entry)] {
            XCTAssertThrowsError(try selection.validate())
            XCTAssertThrowsError(try selection.validate(deleteOriginals: true))
            let task = ConversionTask(source: selection, destination: root.appendingPathComponent("result.nup"))
            for delete in [false, true] {
                let report = BatchConversion.run([task], options: .init(), deleteOriginals: delete, context: JobContext())
                XCTAssertEqual(report.errorCount, 1)
                XCTAssertTrue(report.deleted.isEmpty)
                XCTAssertFalse(fm.fileExists(atPath: task.destination.path))
                XCTAssertEqual(try Data(contentsOf: url), contents)
            }
        }
    }

    func testBatchCancelDuringVerificationKeepsCurrentAndRemainingOriginals() throws {
        final class Cancellation: @unchecked Sendable { weak var context: JobContext? }
        let options = ArchiveConversionOptions()
        let tasks = try ["a", "b", "c"].map { name in
            let input = try batchSource(name)
            return ConversionTask(source: input, destination: input.destination(options: options))
        }
        let control = Cancellation()
        let job = JobContext { fraction, _ in
            if fraction >= 0.65 { control.context?.cancel() }
        }
        control.context = job
        let report = BatchConversion.run(tasks, options: options, deleteOriginals: true, context: job)
        XCTAssertTrue(report.cancelled)
        XCTAssertEqual(JobResult(message: report.summary, conversionReport: report).outcome, .cancelled)
        XCTAssertTrue(report.summary.text(in: .de).hasPrefix("Abgebrochen"))
        XCTAssertTrue(report.summary.text(in: .en).hasPrefix("Canceled"))
        XCTAssertTrue(report.summary.text(in: .ro).hasPrefix("Anulat"))
        XCTAssertEqual(report.deleted, [tasks[0].source.id])
        for task in tasks.dropFirst() {
            try XCTUnwrap(task.source.revision).requireCurrent(at: task.source.id)
            XCTAssertFalse(fm.fileExists(atPath: task.destination.path))
            XCTAssertFalse(try fm.contentsOfDirectory(atPath: task.source.id.deletingLastPathComponent().path)
                .contains { $0.hasSuffix(".partial") })
        }
    }

    func testBatchLockedSourceKeepsBothFiles() throws {
        let source = try batchSource("a")
        let file = try regularFile(source.id)
        defer { try? file.close() }
        try MetadataTransaction.lock(file)
        let task = ConversionTask(source: source, destination: root.appendingPathComponent("output.nup"))
        let report = BatchConversion.run([task], options: .init(), deleteOriginals: true, context: JobContext())
        XCTAssertNotNil(report.items.first?.error)
        XCTAssertTrue(report.deleted.isEmpty)
        try XCTUnwrap(source.revision).requireCurrent(at: source.id)
        try NUPArchive(url: task.destination).verify(deep: true, context: JobContext())
    }

    func testBatchRejectsOutputTamperedWithAtEndOfVerification() throws {
        let source = try batchSource("a")
        let folder = source.id.deletingLastPathComponent()
        let task = ConversionTask(source: source, destination: folder.appendingPathComponent("output.nup"))
        let context = JobContext { progress, _ in
            guard progress == 1,
                  let partial = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                    .first(where: { $0.pathExtension == "partial" }),
                  let file = try? regularFile(partial, writable: true) else { return }
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: Data([1]))
        }
        let report = BatchConversion.run([task], options: .init(), deleteOriginals: true, context: context)
        XCTAssertNotNil(report.items.first?.error)
        XCTAssertTrue(report.deleted.isEmpty)
        try XCTUnwrap(source.revision).requireCurrent(at: source.id)
        XCTAssertFalse(fm.fileExists(atPath: task.destination.path))
    }

    @MainActor func testBatchProtectsDraftAndRefreshesLibraryAndRecentFiles() async throws {
        let source = try batchSource("a")
        let suite = "Batch-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        defer { store.libraryMetadata.cancel() }
        store.library = try LibraryScanner.scan(root)
        store.recent = [source.id.path]
        let archive = try NUPArchive(url: source.id)
        store.archive = archive
        store.editDraft = ArchiveEditDraft(archive: archive)
        store.editDraft?.packages[0].name = "Unsaved"
        store.showBatchConversion([source.entry])
        let task = ConversionTask(source: source, destination: source.destination(options: .init()))
        store.convertBatch([task], options: .init(), deleteOriginals: true)
        XCTAssertFalse(store.busy)
        XCTAssertTrue(store.hasPendingEdits)
        XCTAssertNotNil(store.conversionError)
        store.discardEdits()
        XCTAssertTrue(store.receiveExternalFileURLs([source.id]))
        store.convertBatch([task], options: .init(), deleteOriginals: true)
        let deadline = Date().addingTimeInterval(10)
        while store.busy {
            if Date() > deadline { throw NUPError("Timed out") }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(store.batchReport?.deleted, [source.id])
        XCTAssertEqual(store.outcome, .success)
        XCTAssertEqual(store.library?.entries.map { ConversionTask.path($0.url) }, [ConversionTask.path(task.destination)])
        XCTAssertNil(store.archive)
        XCTAssertTrue(store.recent.isEmpty)
        XCTAssertEqual(store.section, .library)
        store.showingConversion = false
        store.drainPendingOpenIfPossible()
        XCTAssertFalse(store.busy)
        XCTAssertNil(store.batchReport)
        XCTAssertTrue(store.batchEntries.isEmpty)
    }
}

extension NUPCoreTests {
    func testSkippedRAWNeedsNeitherSourceNorDestinationAtRuntime() throws {
        let knownRaw = try batchSource("unavailable-raw")
        let original = try batchSource("input")
        let compressed = try NUPArchive(url: original.id).converted(
            to: root.appendingPathComponent("other.nup"), options: .init(), context: JobContext())
        let active = ConversionSource(LibraryEntry(url: compressed.url, relativePath: "other.nup", revision: compressed.revision))
        try fm.moveItem(at: knownRaw.id, to: root.appendingPathComponent("offline.nup"))
        let output = root.appendingPathComponent("converted.nup")
        var finished = [URL]()
        let tasks = [ConversionTask(source: knownRaw, destination: knownRaw.id),
                     ConversionTask(source: active, destination: output)]
        let report = BatchConversion.run(tasks, options: .init(codec: .raw), context: JobContext()) { finished.append($0) }
        XCTAssertEqual(report.skippedCount, 1)
        XCTAssertEqual(report.errorCount, 0)
        XCTAssertEqual(finished, [compressed.url])
        XCTAssertTrue(try NUPArchive(url: output).compression.isRawOnly)
    }

    func testFailedDirectorySyncPreventsDeletionForLocalAndDirectOutput() throws {
        let source = try batchSource("sync")
        for mode in [ConversionPublication.staged, .direct] {
            let target = root.appendingPathComponent("dest-\(UUID()).nup")
            var attempted = false
            let report = BatchConversion.run([.init(source: source, destination: target)],
                options: .init(), deleteOriginals: true, publication: mode,
                synchronize: { _ in attempted = true; throw POSIXError(.EIO) }, context: JobContext())
            XCTAssertTrue(attempted)
            XCTAssertEqual(report.errorCount, 1)
            XCTAssertTrue(report.deleted.isEmpty)
            try source.validate()
            try NUPArchive(url: target).verify(deep: true, context: JobContext())
        }
        XCTAssertThrowsError(try MetadataTransaction.requireDirectorySync(source.id))
    }

    func testDirectCloseGapRequiresDeepReadbackEvenWithFreshRevision() throws {
        let source = try batchSource("close-gap")
        let archive = try NUPArchive(url: source.id)
        let target = root.appendingPathComponent("direct.nup")
        let ready = try archive.converted(to: target, options: .init(codec: .raw),
                                          context: JobContext(), publication: .direct)
        let offset = try XCTUnwrap(ready.files.first).offset
        let changed = try regularFile(target, writable: true)
        try changed.seek(toOffset: offset)
        try changed.write(contentsOf: Data([42]))
        try changed.synchronize()
        try changed.close()
        // Capture the post-close revision, as a reconnecting SMB volume can.
        let refreshed = try NUPArchive(url: target)
        XCTAssertEqual(refreshed.toc, ready.toc)
        XCTAssertThrowsError(try BatchConversion.deleteVerifiedOriginal(archive, output: refreshed,
            readBack: true, synchronize: MetadataTransaction.requireDirectorySync, context: JobContext()))
        try source.validate()
    }

    func testVerifiedDirectOutputAllowsDeletionAfterReadback() throws {
        let source = try batchSource("readback")
        let target = root.appendingPathComponent("readback.nup")
        let result = BatchConversion.run([.init(source: source, destination: target)], options: .init(),
            deleteOriginals: true, publication: .direct, context: JobContext())
        XCTAssertEqual(result.errorCount, 0, result.items.first?.error ?? "")
        XCTAssertEqual(result.deleted, [source.id])
        try NUPArchive(url: target).verify(deep: true, context: JobContext())
    }

    func testRememberedSourceFoldersAndRecentAliases() throws {
        let source = try batchSource("original-library")
        let entry = LibraryEntry(url: source.id, relativePath: "original-library/" + source.id.lastPathComponent,
                                 revision: try XCTUnwrap(source.revision))
        let alias = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: source.id.deletingLastPathComponent())
        let alternatePath = alias.appendingPathComponent(source.id.lastPathComponent).path
        let unrelated = root.appendingPathComponent("other-library/different.nup").path
        let removed = ConversionTask.deletedReferences([source.id], among: [alternatePath, unrelated])
        XCTAssertTrue(removed.contains(source.id.path))
        XCTAssertTrue(removed.contains(alternatePath))
        XCTAssertFalse(removed.contains(unrelated))
        let journal = BatchJournal(file: root.appendingPathComponent("queue.plist"))
        let task = ConversionTask(source: ConversionSource(entry), destination: root.appendingPathComponent("out.nup"))
        try journal.save(.init(tasks: [task], options: .init()))
        XCTAssertEqual(journal.load()?.sourceFolders, [source.id.deletingLastPathComponent().deletingLastPathComponent().path])
    }
}

extension NUPCoreTests {
    private func stopDuringReadback(_ name: String) throws -> (BatchJournal, ConversionTask, SavedBatch) {
        final class Cancel: @unchecked Sendable { weak var job: JobContext? }
        let source = try batchSource(name)
        let task = ConversionTask(source: source, destination: root.appendingPathComponent(name + "-out.nup"))
        let journal = BatchJournal(file: root.appendingPathComponent(name + ".plist"))
        let control = Cancel()
        let job = JobContext { fraction, _ in
            if fraction > 0.9 { control.job?.cancel() }
        }
        control.job = job
        let stopped = try journal.run([task], options: .init(), deleteOriginals: true,
                                      publication: .direct, context: job)
        XCTAssertTrue(stopped.cancelled)
        XCTAssertTrue(stopped.items.compactMap(\.output).isEmpty)
        XCTAssertTrue(stopped.summary.text(in: .de).contains("Geprüft: 0"))
        XCTAssertTrue(stopped.deleted.isEmpty)
        try source.validate()
        let saved = try XCTUnwrap(journal.load())
        XCTAssertEqual(saved.items.count, 1)
        XCTAssertEqual(try XCTUnwrap(saved.items.first?.pendingOutput).header, try NUPArchive(url: task.destination).header)
        return (journal, task, saved)
    }

    func testInterruptedReadbackResumesExistingOutputAndRequiresNewDeletionConsent() throws {
        for allow in [false, true] {
            let (journal, task, saved) = try stopDuringReadback("resume-\(allow)")
            let revision = try FileRevision(at: task.destination)
            let item = try XCTUnwrap(saved.items.first)
            let source = ConversionSource(item.entry, expectedHeader: item.archiveHeader)
            let resumed = ConversionTask(source: source, destination: item.destination)
            let report = try journal.run([resumed], options: saved.options, resuming: saved,
                                         deleteOriginals: allow, publication: .direct, context: JobContext())
            XCTAssertEqual(report.errorCount, 0, report.items.compactMap(\.error).joined(separator: "\n"))
            XCTAssertEqual(report.items.first?.output, task.destination)
            XCTAssertEqual(report.items.first?.deleted, allow)
            XCTAssertEqual(fm.fileExists(atPath: source.id.path), !allow)
            XCTAssertNil(journal.load())
            try revision.requireCurrent(at: task.destination)
            try NUPArchive(url: task.destination).verify(deep: true, context: JobContext())
        }
    }

    func testPendingReadbackRejectsChangedPayloadAndReplacedFile() throws {
        for replace in [false, true] {
            let (journal, task, saved) = try stopDuringReadback("tamper-\(replace)")
            let target = task.destination
            let result = try NUPArchive(url: target)
            var data = try Data(contentsOf: target)
            if replace {
                try data.write(to: target, options: .atomic)
            } else {
                let at = Int(try XCTUnwrap(result.files.first).offset)
                data[at] ^= 1
                let handle = try regularFile(target, writable: true)
                try handle.seek(toOffset: UInt64(at))
                try handle.write(contentsOf: Data([data[at]]))
                try handle.close()
            }
            let report = try journal.run([task], options: saved.options, resuming: saved,
                                         deleteOriginals: true, publication: .direct, context: JobContext())
            XCTAssertEqual(report.errorCount, 1)
            XCTAssertNil(report.items.first?.output)
            XCTAssertTrue(report.deleted.isEmpty)
            XCTAssertNotNil(journal.load()?.items.first?.pendingOutput)
            XCTAssertEqual(try Data(contentsOf: target), data)
            try task.source.validate()
        }
    }

    func testPendingReceiptCannotBeUsedForDifferentDestinationOrCodec() throws {
        let (journal, task, saved) = try stopDuringReadback("redirect")
        let other = root.appendingPathComponent("other.nup")
        let changed = ConversionTask(source: task.source, destination: other)
        XCTAssertNil(SavedBatch(tasks: [changed], options: saved.options, resuming: saved).items.first?.pendingOutput)
        XCTAssertNil(SavedBatch(tasks: [task], options: .init(codec: .lz4b), resuming: saved).items.first?.pendingOutput)
        XCTAssertNil(SavedBatch(tasks: [task], options: .init(level: 15), resuming: saved).items.first?.pendingOutput)
        try fm.removeItem(at: task.destination)
        let report = try journal.run([task], options: saved.options, resuming: saved,
                                     deleteOriginals: false, publication: .direct, context: JobContext())
        XCTAssertEqual(report.errorCount, 0)
        XCTAssertNil(journal.load())
        try NUPArchive(url: task.destination).verify(deep: true, context: JobContext())
        try task.source.validate()
    }

    func testFailedPublicationJournalWriteDoesNotPublishOrDelete() throws {
        for mode in [ConversionPublication.direct, .staged] {
            let source = try batchSource("journal-\(mode)")
            let target = root.appendingPathComponent("journal-\(mode)-out.nup")
            let task = ConversionTask(source: source, destination: target)
            let report = BatchConversion.run([task], options: .init(), deleteOriginals: true,
                publication: mode, recordOutput: { _, _ in throw POSIXError(.ENOSPC) },
                context: JobContext()) { _ in XCTFail("Incomplete output must stay queued") }
            XCTAssertEqual(report.errorCount, 1)
            XCTAssertNil(report.items.first?.output)
            XCTAssertFalse(fm.fileExists(atPath: target.path))
            try source.validate()
        }
    }

    func testFinalReadbackCancellationAndCheckpointFailureNeverDeleteOriginal() throws {
        let source = try batchSource("checkpoint")
        let task = ConversionTask(source: source, destination: root.appendingPathComponent("checkpoint-out.nup"))
        var checkpoint = false
        let report = BatchConversion.run([task], options: .init(), deleteOriginals: true,
                                         publication: .direct, context: JobContext()) { _ in
            checkpoint = true
            throw POSIXError(.ENOSPC)
        }
        XCTAssertTrue(checkpoint)
        XCTAssertEqual(report.errorCount, 1)
        XCTAssertTrue(report.deleted.isEmpty)
        try source.validate()
        try NUPArchive(url: task.destination).verify(deep: true, context: JobContext())
    }
}

extension NUPCoreTests {
    func testSMBSourceRefreshDuringConversion() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("NUP_STUDIO_SMB_TEST_FOLDER")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
            .appendingPathComponent(".nup-active-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let local = try packed()
        let bytes = try Data(contentsOf: local.url)
        let url = folder.appendingPathComponent("active.nup")
        try bytes.write(to: url, options: .withoutOverwriting)
        let input = try NUPArchive(url: url)
        let job = JobContext { fraction, message in
            if fraction == 0 && message.text(in: .de).hasPrefix("Konvertiere 1/") {
                do {
                    _ = try LibraryScanner.scan(folder)
                    Thread.sleep(forTimeInterval: 4.2)
                    print("SMB attribute change during conversion:", try FileRevision(at: url) != input.revision)
                } catch { XCTFail(error.localizedDescription) }
            }
        }
        let result = try input.converted(to: root.appendingPathComponent("active-raw.nup"),
                                         options: .init(codec: .raw), context: job)
        try result.verify(deep: true, context: JobContext())
        XCTAssertEqual(result.packages.map(\.metadata), input.packages.map(\.metadata))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }
}
