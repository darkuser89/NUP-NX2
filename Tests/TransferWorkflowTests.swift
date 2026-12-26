import XCTest
@testable import NUPStudio

extension NUPCoreTests {
    func testProfilesRespectAvailableProcessorsMemoryAndEnergyPreference() throws {
        let suite = "WorkerTest-" + UUID().uuidString
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        func limit(_ profile: PerformanceProfile, energy: Bool = false, level: Int = 3) -> Int {
            settings.set(profile.rawValue, forKey: PerformanceProfile.key)
            return ZstandardWorkers.configured(settings, lowPower: energy, processors: 12,
                                               memory: 32 << 30).maximum(level: level)
        }
        XCTAssertEqual(limit(.eco), 2)
        XCTAssertEqual(limit(.balanced), 8)
        XCTAssertEqual(limit(.maximum), 12)
        XCTAssertEqual(limit(.maximum, energy: true), 2)
        settings.set(false, forKey: PerformanceProfile.energyKey)
        XCTAssertEqual(limit(.maximum, energy: true), 12)
        for choice in [1, 2, 4, 6, 8, 12] {
            settings.set(choice, forKey: ZstandardWorkers.preference)
            XCTAssertEqual(limit(.custom), choice)
        }
        settings.set(-1, forKey: ZstandardWorkers.preference)
        XCTAssertEqual(limit(.custom), 12)
        settings.set(512, forKey: PerformanceProfile.ramKey)
        XCTAssertEqual(limit(.custom, level: 19), 1)
        XCTAssertEqual(limit(.custom), 5)
        XCTAssertEqual(limit(.maximum), 12)
        XCTAssertEqual(AppLanguage.en.text("Bis zu \(String(8)) von \(String(12)) Threads"), "Up to 8 of 12 threads")
    }

    func testPausedJobBlocksChildrenAndCancellationWakesThem() {
        for cancel in [false, true] {
            let job = JobContext(meter: TransferMeter())
            let child = JobContext(parent: job)
            let started = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
            job.setPaused(true)
            DispatchQueue.global().async {
                started.signal()
                do {
                    try child.check()
                    XCTAssertFalse(cancel)
                } catch {
                    XCTAssertTrue(cancel && error is CancellationError)
                }
                done.signal()
            }
            XCTAssertEqual(started.wait(timeout: .now() + 2), .success)
            XCTAssertEqual(done.wait(timeout: .now() + 0.04), .timedOut)
            if cancel { job.cancel() } else { job.setPaused(false) }
            XCTAssertEqual(done.wait(timeout: .now() + 2), .success)
        }
    }

    func testMeterIgnoresTimeSpentPaused() {
        let meter = TransferMeter()
        meter.begin(bytes: 1000, verification: false, followingBytes: nil, spaceNotice: nil, now: 0)
        meter.record(500, now: 1)
        meter.setPaused(true, now: 1)
        XCTAssertEqual(meter.snapshot(now: 200).bytesPerSecond, 0)
        XCTAssertNil(meter.snapshot(now: 200).itemSeconds)
        meter.setPaused(false, now: 220)
        meter.record(250, now: 221)
        XCTAssertEqual(meter.snapshot(now: 221).bytesPerSecond, 250)
        XCTAssertEqual(meter.snapshot(now: 221).itemSeconds, 1)
    }

    func testSearchAndCodecFiltersUseDuplicateIDsAcrossWholeLibrary() throws {
        let archive = try packed(options: .init(codec: .raw))
        for codec in [NUPCompressionCodec.lz4b, .zstandard] {
            _ = try archive.converted(to: root.appendingPathComponent(codec.shortName + ".nup"),
                                      options: .init(codec: codec), context: JobContext())
        }
        let library = try LibraryScanner.scan(root)
        var metadata = [URL: LibraryItemMetadata]()
        for entry in library.entries {
            metadata[entry.url] = try LibraryMetadataReader.read(entry.url, context: JobContext()).item
        }
        XCTAssertEqual(Set(metadata.values.compactMap(\.titleID)), [0x040074A01BF12000])
        for codec in NUPCompressionCodec.allCases {
            let filter = LibraryFilter(codec: codec, duplicatesOnly: true)
            let name = codec == .raw ? "game.nup" : codec.shortName + ".nup"
            XCTAssertEqual(filter.apply(to: library, search: name, metadata: metadata).map(\.name), [name])
            XCTAssertEqual(filter.apply(to: library, search: "", metadata: metadata).map(\.name), [name])
        }
        let duplicates = LibraryFilter(duplicatesOnly: true)
        for url in Array(metadata.keys) { metadata[url]?.titleID = 0 }
        XCTAssertTrue(duplicates.apply(to: library, search: "", metadata: metadata).isEmpty)
    }

    func testPreviewReadsOnlyBoundedSamplesAndWritesNothing() throws {
        let archive = try packed()
        let folder = root.appendingPathComponent("dump")
        let before = try fm.contentsOfDirectory(atPath: root.path).sorted()
        for codec in [NUPCompressionCodec.zstandard, .lz4b] {
            let dump = try CompressionPreview.Source.dump(folder, .init(codec: codec)).estimate(context: JobContext())
            XCTAssertLessThan(dump.estimated, dump.original)
            XCTAssertTrue((1...(6 << 20)).contains(dump.sampledBytes))
            let estimate = try CompressionPreview.Source.archive(archive.url, .init(codec: codec)).estimate(context: JobContext())
            XCTAssertTrue((1...(6 << 20)).contains(estimate.sampledBytes))
            XCTAssertGreaterThan(estimate.estimated, 0)
        }
        let raw = try CompressionPreview.Source.archive(archive.url, .init(codec: .raw)).estimate(context: JobContext())
        XCTAssertEqual(raw.sampledBytes, 0)
        XCTAssertGreaterThan(raw.estimated, Double(archive.fileSize))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).sorted(), before)
        try archive.revision.requireCurrent(at: archive.url)
        let job = JobContext()
        job.cancel()
        XCTAssertThrowsError(try CompressionPreview.Source.dump(folder, .init()).estimate(context: job))
    }

    func testRetryUsesBackoffOnlyForConnectionErrors() throws {
        let source = root.appendingPathComponent("source.nup"), target = root.appendingPathComponent("out.nup")
        var calls = 0
        let value = try TransferRetry.run(source: source, target: target, context: JobContext(), delays: [0, 0]) { retry in
            XCTAssertEqual(retry, calls > 0)
            calls += 1
            if calls == 1 { throw POSIXError(.ENOTCONN) }
            if calls == 2 { throw NUPError("offline", systemCode: ETIMEDOUT) }
            return 42
        }
        XCTAssertEqual(value, 42)
        XCTAssertEqual(calls, 3)
        for code in [POSIXErrorCode.ENOSPC, .EACCES, .EEXIST] {
            calls = 0
            XCTAssertThrowsError(try TransferRetry.run(source: source, target: target, context: JobContext(), delays: [0]) { _ in
                calls += 1
                throw POSIXError(code)
            } as Void)
            XCTAssertEqual(calls, 1)
        }
        XCTAssertThrowsError(try TransferRetry.run(source: source, target: target, context: JobContext(), delays: [0]) { _ in
            throw POSIXError(.ENETDOWN)
        } as Void) { XCTAssertTrue($0 is TransferRetry.Unavailable) }
    }

    func testRetryCannotReplacePublishedOutputAndCanBeCancelled() throws {
        let source = root.appendingPathComponent("source.nup"), target = root.appendingPathComponent("out.nup")
        let job = JobContext()
        var calls = 0
        XCTAssertThrowsError(try TransferRetry.run(source: source, target: target, context: job, delays: [0]) { _ in
            calls += 1
            try Data([42]).write(to: target)
            throw POSIXError(.ENOTCONN)
        } as Void)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(try Data(contentsOf: target), Data([42]))
        let ready = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            do {
                try TransferRetry.run(source: source, target: target, context: job, delays: [30]) { _ in
                    ready.signal()
                    throw POSIXError(.ECONNRESET)
                } as Void
                XCTFail("Expected cancellation")
            } catch { XCTAssertTrue(error is CancellationError) }
            done.signal()
        }
        XCTAssertEqual(ready.wait(timeout: .now() + 2), .success)
        job.cancel()
        XCTAssertEqual(done.wait(timeout: .now() + 2), .success)
    }
}

extension NUPCoreTests {
    @MainActor func testSavedBatchRestoresOnlyUnfinishedJobsWithTheirDestinations() async throws {
        let suite = "Workflow-" + UUID().uuidString
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        let journal = BatchJournal(file: root.appendingPathComponent("queue.plist"))
        let archive = try packed(options: .init(codec: .raw))
        try fm.copyItem(at: archive.url, to: root.appendingPathComponent("second.nup"))
        let snapshot = try LibraryScanner.scan(root)
        let options = ArchiveConversionOptions(codec: .zstandard, level: 5)
        let tasks = snapshot.entries.map { entry in
            ConversionTask(source: ConversionSource(entry), destination: root.appendingPathComponent("out-" + entry.name))
        }
        XCTAssertEqual(tasks.count, 2)
        let store = WorkspaceStore(defaults: settings, batchJournal: journal)
        store.library = snapshot
        store.showBatchConversion(snapshot.entries)
        store.saveBatch(tasks, options: options)
        XCTAssertFalse(store.showingConversion)
        var remaining = try XCTUnwrap(journal.load())
        XCTAssertEqual(remaining.items.map(\.source), tasks.map(\.source.id))
        let job = JobContext()
        let report = BatchConversion.run(tasks, options: options, context: job) { id in
            remaining.items.removeAll { $0.source == id }
            try journal.save(remaining)
            job.cancel()
        }
        XCTAssertTrue(report.cancelled)
        XCTAssertEqual(report.items.compactMap(\.output).map(ConversionTask.path), [ConversionTask.path(tasks[0].destination)])
        let firstResult = try FileRevision(at: tasks[0].destination)
        let restarted = WorkspaceStore(defaults: settings, batchJournal: journal)
        restarted.resumeBatch()
        let saved = try XCTUnwrap(restarted.resumedBatch)
        XCTAssertEqual(saved.options.codec, .zstandard)
        XCTAssertEqual(saved.options.level, 5)
        XCTAssertEqual(restarted.batchEntries.map(\.url), [tasks[1].source.id])
        let item = try XCTUnwrap(saved.items.first)
        XCTAssertEqual(item.destination, tasks[1].destination)
        XCTAssertEqual(item.archiveHeader, archive.header)
        let source = ConversionSource(item.entry, expectedHeader: item.archiveHeader)
        restarted.convertBatch([ConversionTask(source: source, destination: item.destination)],
                               options: saved.options, deleteOriginals: false)
        let deadline = Date().addingTimeInterval(10)
        while restarted.busy {
            if Date() > deadline { throw NUPError("Timed out") }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(restarted.batchReport?.errorCount, 0)
        XCTAssertNil(restarted.pendingBatch)
        XCTAssertNil(journal.load())
        try firstResult.requireCurrent(at: tasks[0].destination)
        for task in tasks {
            try task.source.validate()
            try NUPArchive(url: task.destination).verify(deep: true, context: JobContext())
        }
    }

    func testBatchNeverDeletesIfCheckpointFailsOrSavedHeaderDiffers() throws {
        let archive = try packed(options: .init(codec: .raw))
        let entry = try XCTUnwrap(LibraryScanner.scan(root).entries.first)
        let options = ArchiveConversionOptions(codec: .lz4b)
        for mismatch in [true, false] {
            let source = ConversionSource(entry, expectedHeader: mismatch ? Data([42]) : archive.header)
            let task = ConversionTask(source: source, destination: root.appendingPathComponent("converted.nup"))
            var checkpoint = false
            let report = BatchConversion.run([task], options: options, deleteOriginals: true, context: JobContext()) { _ in
                checkpoint = true
                throw POSIXError(.ENOSPC)
            }
            XCTAssertEqual(report.errorCount, 1)
            XCTAssertEqual(checkpoint, !mismatch)
            XCTAssertTrue(report.deleted.isEmpty)
            try archive.revision.requireCurrent(at: archive.url)
        }
    }

    func testQueueExcludesRawSkipsAndDiscardLeavesFilesUntouched() throws {
        let raw = try packed(options: .init(codec: .raw))
        _ = try raw.converted(to: root.appendingPathComponent("compressed.nup"), options: .init(), context: JobContext())
        let journal = BatchJournal(file: root.appendingPathComponent("queue.plist"))
        let tasks = try LibraryScanner.scan(root).entries.map {
            ConversionTask(source: ConversionSource($0), destination: root.appendingPathComponent("out-" + $0.name))
        }
        try journal.save(SavedBatch(tasks: tasks, options: .init(codec: .raw)))
        XCTAssertEqual(journal.load()?.items.map(\.source.lastPathComponent), ["compressed.nup"])
        try journal.clear()
        XCTAssertNil(journal.load())
        for task in tasks { try task.source.validate() }
    }
}

extension NUPCoreTests {
    func testDiscoveryDoesNotLoseBaseUpdatesOrDLCOnLookupFailure() throws {
        let folder = try fixture()
        XCTAssertEqual(try DumpDiscovery.discover(folder, options: .init(), context: JobContext()).count, 3)
        for name in ["base", "updates", "dlc"] {
            for failure in [POSIXErrorCode.EIO, .ENOTCONN, .EACCES, .ENOENT] {
                XCTAssertThrowsError(try DumpDiscovery.discover(folder, options: .init(), context: JobContext()) { url in
                    if url.lastPathComponent == name {
                        // A folder enumerated moments ago must not silently disappear.
                        if failure == .ENOENT { return nil }
                        throw POSIXError(failure)
                    }
                    return try DumpDiscovery.fileType(url)
                }) { error in
                    XCTAssertEqual((error as? POSIXError)?.code, failure)
                }
            }
        }
    }

    func testPackingRejectsSameSizeReplacementOfLaterFile() throws {
        let payload = Data(repeating: 5, count: 8192)
        try write("planned/base/romfs/a", payload)
        let later = try write("planned/base/romfs/b", payload)
        let folder = root.appendingPathComponent("planned")
        let target = root.appendingPathComponent("planned.nup")
        let initial = try FileRevision(at: later)
        let job = JobContext { fraction, _ in
            guard fraction == 0 else { return }
            do {
                try Data(repeating: 6, count: payload.count).write(to: later, options: .atomic)
            } catch { XCTFail(error.localizedDescription) }
        }
        XCTAssertThrowsError(try NUPWriter.pack(source: folder, destination: target, options: .init(), context: job))
        let current = try FileRevision(at: later)
        XCTAssertEqual(current.size, initial.size)
        XCTAssertNotEqual(current.inode, initial.inode)
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasSuffix(".partial") })
    }

    func testRetryDistinguishesRemoteHandleErrorsFromLocalDiskFailures() throws {
        let invalid = FileHandle(fileDescriptor: Int32.max, closeOnDealloc: false)
        XCTAssertThrowsError(try FileRevision(handle: invalid)) { error in
            XCTAssertEqual((error as? NUPError)?.systemCode, EBADF)
        }
        let local = root.appendingPathComponent("new.nup")
        XCTAssertFalse(TransferRetry.transient(POSIXError(.EIO), paths: [local]))
        XCTAssertFalse(TransferRetry.transient(POSIXError(.EACCES), paths: [local]))
        for code in [ESTALE, ENOTCONN, ETIMEDOUT, ENETDOWN] {
            XCTAssertTrue(TransferRetry.transient(NUPError("lookup", systemCode: code), paths: [local]))
        }
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                              userInfo: [NSUnderlyingErrorKey: POSIXError(.ESTALE)])
        XCTAssertTrue(TransferRetry.transient(wrapped, paths: [local]))
    }
}

extension NUPCoreTests {
    func testDirectBaseWithUpdateAndDLCDoesNotAbsorbSiblingPackages() throws {
        try write("direct/romfs/game", Data([1]))
        try write("direct/romfs/dlc/nested", Data([2]))
        try write("direct/exefs/main", Data([3]))
        try write("direct/dlc/0400000000001001/0/romfs/extra", Data([4]))
        let source = root.appendingPathComponent("direct")
        for update in [false, true] {
            if update { try write("direct/updates/6/romfs/patch", Data([5])) }
            let target = root.appendingPathComponent("direct-\(update).nup")
            try NUPWriter.pack(source: source, destination: target, options: .init(), context: JobContext())
            let archive = try NUPArchive(url: target)
            try archive.verify(deep: true, context: JobContext())
            XCTAssertEqual(archive.packages.map(\.kind), update ? [0, 1, 2] : [0, 2])
            XCTAssertTrue(archive.packages.allSatisfy { $0.flags == 0 })
            XCTAssertEqual(archive.files.map(\.name).sorted(), update
                ? ["extra", "game", "main", "nested", "patch"] : ["extra", "game", "main", "nested"])
            XCTAssertEqual(archive.compression(package: 0).unpackedBytes, 3)
        }
    }

    func testExtractRepackAllPackageKindsAndDuplicateVersions() throws {
        let id = "0400000000001001"
        let paths = ["base/romfs/base", "updates/6/romfs/patch", "dlc/\(id)/0/romfs/addon",
                     "dlc-updates/\(id)/7/romfs/one", "dlc-updates/\(id)/7-2/romfs/two",
                     "system/\(id)/8/romfs/system", "system/\(id)/8-2/romfs/other"]
        for (index, path) in paths.enumerated() { try write("original/" + path, Data([UInt8(index)])) }
        var source = root.appendingPathComponent("original")
        for name in ["first", "second"] {
            let target = root.appendingPathComponent(name + ".nup")
            try NUPWriter.pack(source: source, destination: target, options: .init(), context: JobContext())
            let archive = try NUPArchive(url: target)
            try archive.verify(deep: true, context: JobContext())
            XCTAssertEqual(archive.packages.map(\.kind), [0, 1, 2, 3, 3, 4, 4])
            XCTAssertEqual(archive.packages.map(\.version), [0, 6, 0, 7, 7, 8, 8])
            XCTAssertTrue(archive.packages.dropFirst(2).allSatisfy { $0.titleIDString == id })
            source = root.appendingPathComponent(name)
            try archive.extractAll(destination: source, context: JobContext())
            for (index, path) in paths.enumerated() {
                XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent(path)), Data([UInt8(index)]))
            }
        }
    }

    func testListingOnlyPackagesFollowPackOption() throws {
        try write("lists/base/romfs/.listing")
        try write("lists/updates/6/romfs/.listing")
        try write("lists/updates/7/romfs/real")
        try write("lists/dlc/0400000000001001/0/romfs/.listing")
        try write("lists/system/0400000000001001/1/.DS_Store")
        for keep in [true, false] {
            let plan = try NUPWriter.plan(source: root.appendingPathComponent("lists"),
                                          options: .init(keepListings: keep), context: JobContext())
            XCTAssertEqual(plan.records.map(\.kind), keep ? [0, 1, 1, 2] : [1])
            XCTAssertEqual(plan.paths.count, keep ? 4 : 1)
        }
    }

    func testLinkedPackageSubdirectoriesAreRejected() throws {
        let actual = try write("payload/romfs/data").deletingLastPathComponent().deletingLastPathComponent()
        for (index, path) in ["updates/7", "dlc/0400000000001001", "dlc/0400000000001001/0",
                              "dlc-updates/0400000000001001/5", "system/0400000000001001/7"].enumerated() {
            try write("links\(index)/base/romfs/data")
            let source = root.appendingPathComponent("links\(index)")
            let link = source.appendingPathComponent(path)
            try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: link, withDestinationURL: actual)
            XCTAssertThrowsError(try NUPWriter.plan(source: source, options: .init(), context: JobContext()), path)
        }
    }
}
