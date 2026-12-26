import XCTest
@testable import NUPStudio

extension NUPCoreTests {
    func testWorkerBudgetRespectsLevelMemorySizeAndManualLimit() {
        let auto = ZstandardWorkers(processors: 12, memory: 16 << 30)
        XCTAssertEqual(auto.count(size: 4 << 20, level: 3), 1)
        XCTAssertEqual(auto.count(size: 16 << 20, level: 3), 2)
        XCTAssertEqual(auto.count(size: 16 << 20, level: 19), 1)
        XCTAssertEqual(auto.count(size: 512 << 20, level: 6), 8)
        XCTAssertEqual(ZstandardWorkers(limit: 1, processors: 12, memory: 16 << 30).maximum(level: 3), 1)
        XCTAssertEqual(ZstandardWorkers(limit: 8, processors: 4, memory: 16 << 30).maximum(level: 3), 4)
        XCTAssertEqual(ZstandardWorkers(limit: 8, processors: 8, memory: 4 << 30).maximum(level: 19), 2)
        XCTAssertEqual(ZstandardWorkers(processors: 1, memory: 4 << 30).maximum(level: 3), 1)
    }

    func testMultithreadedZstandardPackConvertAndVerify() throws {
        let source = root.appendingPathComponent("parallel")
        let payload = try write("parallel/romfs/data.bin", Data(repeating: 65, count: (16 << 20) + 77))
        let workers = ZstandardWorkers(limit: 2, processors: 4, memory: 8 << 30)
        let job = JobContext(workers: workers, meter: TransferMeter())
        let url = root.appendingPathComponent("parallel.nup")
        try NUPWriter.pack(source: source, destination: url, options: .init(level: 5), context: job)
        let archive = try NUPArchive(url: url)
        let file = try XCTUnwrap(archive.files.first)
        XCTAssertEqual(file.codec, NUPCompressionCodec.zstandard.rawValue)
        XCTAssertEqual(file.hash, try Data(contentsOf: payload).sha256)
        try archive.verify(deep: true, context: JobContext())
        let child = JobContext(parent: job)
        XCTAssertEqual(child.workers.maximum(level: 3), 2)
        XCTAssertTrue(child.meter === job.meter)
        let converted = try archive.converted(to: root.appendingPathComponent("again.nup"),
                                              options: .init(level: 3), context: child)
        XCTAssertEqual(converted.files.first?.hash, file.hash)
        XCTAssertEqual(converted.files.first?.codec, 1)
        try converted.verify(deep: true, context: JobContext())
    }

    func testTransferRateRemainingTimeAndStalledNAS() throws {
        let meter = TransferMeter()
        meter.begin(bytes: 10_000_000, verification: true, followingBytes: 20_000_000, spaceNotice: nil, now: 0)
        XCTAssertNil(meter.snapshot(now: 0).bytesPerSecond)
        meter.record(2_000_000, now: 1)
        let encoding = meter.snapshot(now: 1)
        XCTAssertEqual(encoding.bytesPerSecond, 2_000_000)
        XCTAssertEqual(try XCTUnwrap(encoding.itemSeconds), 4 + 5 * 0.15 / 0.85, accuracy: 0.001)
        XCTAssertGreaterThan(try XCTUnwrap(encoding.batchSeconds), try XCTUnwrap(encoding.itemSeconds))
        meter.beginVerification(now: 5)
        meter.record(5_000_000, now: 6)
        let verification = meter.snapshot(now: 6)
        XCTAssertEqual(verification.bytesPerSecond, 5_000_000)
        XCTAssertEqual(verification.itemSeconds, 1)
        XCTAssertEqual(verification.batchSeconds, 15)
        let stalled = meter.snapshot(now: 10)
        XCTAssertEqual(stalled.bytesPerSecond, 0)
        XCTAssertNil(stalled.itemSeconds)
        meter.begin(bytes: 100, verification: false, followingBytes: nil, spaceNotice: nil, now: 11)
        meter.record(50, now: 12)
        XCTAssertEqual(meter.snapshot(now: 12).itemSeconds, 1)
        XCTAssertNil(meter.snapshot(now: 12).batchSeconds)
        meter.beginRawReplay(size: 50)
        XCTAssertEqual(meter.snapshot(now: 12).itemSeconds, 2)
        meter.record(50, now: 13)
        XCTAssertEqual(meter.snapshot(now: 13).itemSeconds, 1)
    }

    func testCapacityCheckedBeforeCreatingAnyOutputAndDeduplicatesRAW() throws {
        let source = try packed()
        let url = root.appendingPathComponent("raw.nup")
        let raw = ArchiveConversionOptions(codec: .raw)
        let normal = try source.converted(to: url, options: raw, context: JobContext())
        let exact = normal.fileSize
        XCTAssertLessThan(exact, UInt64(source.compression.unpackedBytes))
        let insufficient = JobContext(capacity: .init { _ in exact - 1 })
        let missing = root.appendingPathComponent("no-space.nup")
        XCTAssertThrowsError(try source.converted(to: missing, options: raw, context: insufficient, publication: .direct))
        XCTAssertFalse(fm.fileExists(atPath: missing.path))
        let fits = try source.converted(to: missing, options: raw, context: JobContext(capacity: .init { _ in exact }))
        XCTAssertEqual(fits.fileSize, exact)
        try source.revision.requireCurrent(at: source.url)
        let full = root.appendingPathComponent("full.nup")
        XCTAssertThrowsError(try NUPWriter.pack(source: root.appendingPathComponent("dump"), destination: full,
                                                options: .init(), context: JobContext(capacity: .init { _ in 0 })))
        XCTAssertFalse(fm.fileExists(atPath: full.path))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasSuffix(".partial") })
    }

    func testSpaceWarningsAndCompressedOutputMayFit() throws {
        let meter = TransferMeter()
        let space = try OutputSpace(prefix: 128, metadata: 20, payloads: [(10, true), (1000, false)])
        XCTAssertEqual(space.required, 158)
        XCTAssertEqual(space.estimate, 1164)
        let target = root.appendingPathComponent("compressed.nup")
        let limited = JobContext(meter: meter, capacity: .init { _ in 200 })
        XCTAssertNotNil(try space.prepare(target: target, bytes: 1010, verification: false, context: limited))
        XCTAssertNotNil(meter.snapshot().spaceNotice)
        let unknown = JobContext(meter: meter, capacity: .init { _ in nil })
        XCTAssertNil(try space.prepare(target: target, bytes: 1010, verification: true, context: unknown))
        XCTAssertNotNil(meter.snapshot().spaceNotice)
        XCTAssertThrowsError(try OutputSpace(prefix: 128, metadata: 20, payloads: [(.max, true)]))
        XCTAssertThrowsError(try OutputSpaceMonitor(folder: root, metadata: 20, capacity: .init { _ in 10 }).advance(32 << 20))
    }

    func testBatchInsufficientSpacePreservesOriginalAndChecksEachDestination() throws {
        let raw = try packed()
        let first = root.appendingPathComponent("first", isDirectory: true)
        let second = root.appendingPathComponent("second", isDirectory: true)
        try fm.createDirectory(at: first, withIntermediateDirectories: false)
        try fm.createDirectory(at: second, withIntermediateDirectories: false)
        try fm.copyItem(at: raw.url, to: root.appendingPathComponent("second.nup"))
        let entries = try LibraryScanner.scan(root).entries
        let tasks = zip(entries, [first, second]).map { entry, dir in
            ConversionTask(source: ConversionSource(entry), destination: dir.appendingPathComponent("out.nup"))
        }
        let job = JobContext(meter: TransferMeter(), capacity: .init { folder in
            folder.lastPathComponent == "first" ? 0 : 1 << 30
        })
        let result = BatchConversion.run(tasks, options: .init(codec: .raw), deleteOriginals: true, context: job)
        XCTAssertEqual(result.errorCount, 1)
        XCTAssertEqual(result.deleted, [tasks[1].source.id])
        XCTAssertFalse(fm.fileExists(atPath: tasks[0].destination.path))
        try XCTUnwrap(tasks[0].source.revision).requireCurrent(at: tasks[0].source.id)
        try NUPArchive(url: tasks[1].destination).verify(deep: true, context: JobContext())
    }

    func testTransferSleepGuardReturnsResultsAndPropagatesCancellation() {
        for enabled in [false, true] {
            XCTAssertEqual(TransferActivity.run(enabled: enabled) { 17 }, 17)
            XCTAssertThrowsError(try TransferActivity.run(enabled: enabled) { throw CancellationError() }) {
                XCTAssertTrue($0 is CancellationError)
            }
        }
    }
}

extension NUPCoreTests {
    func testETAIncludesFinalReadbackForCurrentAndFollowingNASJobs() throws {
        let meter = TransferMeter()
        meter.begin(bytes: 1000, verification: true, followingBytes: 2000, spaceNotice: nil,
                    readback: true, followingReadbackBytes: 1000, now: 0)
        meter.record(1000, now: 10)
        XCTAssertEqual(try XCTUnwrap(meter.snapshot(now: 10).itemSeconds), 20 * 0.15 / 0.85, accuracy: 0.001)
        meter.beginVerification(now: 10)
        meter.record(1000, now: 15)
        XCTAssertEqual(meter.snapshot(now: 15).itemSeconds, 5)
        XCTAssertEqual(meter.snapshot(now: 15).batchSeconds, 40)
        meter.beginVerification(now: 15)
        XCTAssertEqual(meter.snapshot(now: 15).itemSeconds, 5)
        meter.record(1000, now: 20)
        XCTAssertEqual(meter.snapshot(now: 20).itemSeconds, 0)
        XCTAssertEqual(meter.snapshot(now: 20).batchSeconds, 35)
    }
}
