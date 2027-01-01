import SwiftUI
import os
import XCTest
@testable import NUPStudio

extension NUPCoreTests {
    private var repairedURL: URL { root.appendingPathComponent("repaired.nup") }

    private func damagePayload(_ archive: NUPArchive, _ name: String) throws {
        let entry = try XCTUnwrap(archive.files.first { $0.name == name && $0.storedSize > 0 })
        let handle = try FileHandle(forUpdating: archive.url)
        defer { try? handle.close() }
        let byte = try readRange(handle, offset: entry.offset, count: 1)
        try handle.seek(toOffset: entry.offset)
        try handle.write(contentsOf: Data([byte[0] ^ 0xff]))
        try handle.synchronize()
    }

    private func repairPair(damages: [String] = ["raw.bin"], target: NUPCompressionCodec = .zstandard,
                            donor: NUPCompressionCodec = .raw) throws -> (ArchiveRepairReport, NUPArchive) {
        var settings = PackOptions()
        settings.name = "Keep title"
        settings.publisher = "Local"
        settings.codec = target
        settings.icon = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQCmr4DwADogH8SmkI7gAAAABJRU5ErkJggg=="))
        let bad = try packed(options: settings)
        let donorURL = root.appendingPathComponent("healthy.nup")
        settings.codec = donor
        settings.name = "Other title"
        settings.icon = nil
        try NUPWriter.pack(source: root.appendingPathComponent("dump"), destination: donorURL, options: settings, context: JobContext())
        for name in damages { try damagePayload(bad, name) }
        return try (ArchiveInspection.inspect(bad.url, deep: true), NUPArchive(url: donorURL))
    }

    func testSourceRepairRestoresMixedPackagesAndPreservesMetadataAndAliases() throws {
        let (report, donor) = try repairPair(damages: ["large.bin", "日本語.txt", "update", "dlc"])
        let source = try XCTUnwrap(report.source)
        let db = StudioHistory(file: root.appendingPathComponent("history.db"))
        let context = JobContext(meter: TransferMeter(), history: db)
        XCTAssertEqual(report.fileCheck?.failed, 5)
        let damaged = try Data(contentsOf: source.url), other = try Data(contentsOf: donor.url)
        let plan = try ArchiveSourceRepair.prepare(report, donorURL: donor.url, context: context)
        XCTAssertTrue(plan.complete)
        XCTAssertEqual(plan.matched, 5)
        XCTAssertTrue(try db.events().isEmpty)
        let result = try plan.save(report, to: repairedURL, context: context)
        XCTAssertEqual(result.packages.map(\.metadata), source.packages.map(\.metadata))
        XCTAssertNotEqual(result.packages.map(\.metadata), donor.packages.map(\.metadata))
        XCTAssertEqual(result.files.map(\.hash), source.files.map(\.hash))
        XCTAssertEqual(result.files.map(\.name), source.files.map(\.name))
        XCTAssertEqual(result.files.map(\.codec), source.files.map(\.codec))
        let large = try XCTUnwrap(result.files.first { $0.name == "large.bin" })
        XCTAssertEqual(large.offset, result.files.first { $0.name == "duplicate.bin" }?.offset)
        XCTAssertEqual(try Data(contentsOf: source.url), damaged)
        XCTAssertEqual(try Data(contentsOf: donor.url), other)
        XCTAssertEqual(try db.events().map(\.kind), [.verified, .repair])
        try result.verify(deep: true, context: JobContext())
        XCTAssertEqual(try ArchiveInspection.inspect(result.url, deep: true).fileCheck?.failed, 0)
    }

    func testSourceRepairLZ4AndRawAndVerbatimHealthyBlocks() throws {
        let (report, donor) = try repairPair(damages: ["raw.bin"], target: .lz4b, donor: .zstandard)
        let original = try XCTUnwrap(report.source)
        let plan = try ArchiveSourceRepair.prepare(report, donorURL: donor.url, context: JobContext())
        let result = try plan.save(report, to: repairedURL, context: JobContext())
        let old = try XCTUnwrap(original.files.first { $0.name == "large.bin" })
        let new = try XCTUnwrap(result.files.first { $0.name == "large.bin" })
        XCTAssertEqual(old.codec, NUPCompressionCodec.lz4b.rawValue)
        let before = try regularFile(original.url), after = try regularFile(result.url)
        defer { try? before.close(); try? after.close() }
        XCTAssertEqual(try readRange(before, offset: old.offset, count: Int(old.storedSize)),
                       try readRange(after, offset: new.offset, count: Int(new.storedSize)))
        try result.verify(deep: true, context: JobContext())
    }

    func testSourceRepairRejectsCorruptDonorWithMatchingTOCAndPartialMatches() throws {
        let (report, donor) = try repairPair(damages: ["raw.bin", "dlc"])
        try damagePayload(donor, "raw.bin")
        let plan = try ArchiveSourceRepair.prepare(report, donorURL: donor.url, context: JobContext())
        XCTAssertFalse(plan.complete)
        XCTAssertEqual(plan.matched, 1)
        XCTAssertEqual(plan.issues.values.first, .unreadable)
        XCTAssertThrowsError(try plan.save(report, to: repairedURL, context: JobContext()))
        XCTAssertFalse(fm.fileExists(atPath: repairedURL.path))
    }

    func testSourceRepairRejectsWrongSizeDigestPathAndPackage() throws {
        let (report, good) = try repairPair()
        let dump = root.appendingPathComponent("dump")
        let file = dump.appendingPathComponent("base/romfs/raw.bin")
        let original = try Data(contentsOf: file)
        func check(_ kind: ArchiveSourceRepair.Issue) throws {
            let url = root.appendingPathComponent("\(kind).nup")
            try NUPWriter.pack(source: dump, destination: url, options: .init(), context: JobContext())
            let plan = try ArchiveSourceRepair.prepare(report, donorURL: url, context: JobContext())
            XCTAssertFalse(plan.complete)
            XCTAssertEqual(plan.issues.values.first, kind)
        }
        try Data([7]).write(to: file)
        try check(.size)
        try Data(repeating: 7, count: original.count).write(to: file)
        try check(.digest)
        try original.write(to: file)
        try fm.moveItem(at: file, to: file.deletingLastPathComponent().appendingPathComponent("another.bin"))
        try check(.path)
        var data = try Data(contentsOf: good.url), toc = good.toc
        toc.put(UInt64(good.packages[0].version) + 1, at: 48 + 20, width: 4)
        data.put(toc, at: 128)
        data.put(toc.sha256, at: 24)
        data.put(try ArchiveDiagnosis.uuid(toc: toc), at: 80)
        let version = try write("version.nup", data)
        let plan = try ArchiveSourceRepair.prepare(report, donorURL: version, context: JobContext())
        XCTAssertEqual(plan.issues.values.first, .package)
        XCTAssertFalse(plan.complete)
    }

    func testSourceRepairRequiresUnambiguousTitleIDAndPackageType() throws {
        let (report, good) = try repairPair(damages: ["dlc"])
        let dlc = try XCTUnwrap(good.packages.first { $0.kind == 2 })
        let at = 48 + dlc.id * 64
        func check(_ issue: ArchiveSourceRepair.Issue, _ change: (inout Data) -> Void) throws {
            var toc = good.toc, data = try Data(contentsOf: good.url)
            change(&toc)
            data.put(toc, at: 128)
            data.put(toc.sha256, at: 24)
            data.put(try ArchiveDiagnosis.uuid(toc: toc), at: 80)
            let altered = try write("\(UUID()).nup", data)
            let plan = try ArchiveSourceRepair.prepare(report, donorURL: altered, context: JobContext())
            XCTAssertEqual(plan.issues.values.first, issue)
            XCTAssertFalse(plan.complete)
            XCTAssertThrowsError(try plan.save(report, to: repairedURL, context: JobContext()))
        }
        try check(.package) { $0.put(dlc.titleID + 1, at: at, width: 8) }
        try check(.package) { $0[at + 24] = 3 }
        let update = try XCTUnwrap(good.packages.first { $0.kind == 1 })
        let second = 48 + update.id * 64
        try check(.ambiguous) {
            $0.put(dlc.titleID, at: second, width: 8)
            $0.put(UInt64(dlc.version), at: second + 20, width: 4)
            $0[second + 24] = dlc.kind
        }
        XCTAssertFalse(fm.fileExists(atPath: repairedURL.path))
    }

    @MainActor func testSourceRepairFromLibraryRefreshesDamageAndUsesFullFailureIndex() async throws {
        let (oldReport, donor) = try repairPair()
        try damagePayload(XCTUnwrap(oldReport.source), "dlc")
        let suite = "SourceRepair-\(UUID())"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: settings, batchJournal: BatchJournal(file: root.appendingPathComponent("q.plist")),
                                   libraryCacheURL: root.appendingPathComponent("cache.db"))
        store.nextIntegrityInspection = oldReport.url
        store.finishIntegritySheet()
        try await waitForWorkspaceJob(store)
        XCTAssertNil(store.nextIntegrityInspection)
        var fresh = try XCTUnwrap(store.repairReport)
        XCTAssertNotEqual(oldReport.id, fresh.id)
        XCTAssertEqual(fresh.fileCheck?.failed, 2)
        // Simulate the display limit on detailed failure messages. The
        // authoritative failure index must still cover all damaged files.
        fresh.fileCheck?.failures.removeLast()
        let plan = try ArchiveSourceRepair.prepare(fresh, donorURL: donor.url, context: JobContext())
        XCTAssertEqual(plan.matched, 2)
        let copy = try plan.save(fresh, to: repairedURL, context: JobContext())
        try copy.verify(deep: true, context: JobContext())
    }

    func testSourceRepairRejectsSameFileHardLinkAndPendingTransactions() throws {
        let (report, donor) = try repairPair()
        let original = report.url, alias = root.appendingPathComponent("alias.nup")
        try fm.linkItem(at: original, to: alias)
        let fresh = try ArchiveInspection.inspect(original, deep: true)
        for url in [original, alias] {
            XCTAssertThrowsError(try ArchiveSourceRepair.prepare(fresh, donorURL: url, context: JobContext()))
        }
        let pending = ArchiveContentJournal.journals(for: donor.url).pending
        try Data([1, 2, 3]).write(to: pending)
        XCTAssertThrowsError(try ArchiveSourceRepair.prepare(fresh, donorURL: donor.url, context: JobContext()))
        XCTAssertEqual(try Data(contentsOf: pending), Data([1, 2, 3]))
    }

    func testSourceRepairRejectsStalePreviewForeignReportAndOccupiedDestinations() throws {
        let (report, donor) = try repairPair()
        let plan = try ArchiveSourceRepair.prepare(report, donorURL: donor.url, context: JobContext())
        let occupied = try write("occupied.nup", Data([31]))
        for target in [report.url, donor.url, occupied] {
            XCTAssertThrowsError(try plan.save(report, to: target, context: JobContext()))
        }
        XCTAssertEqual(try Data(contentsOf: occupied), Data([31]))
        let fresh = try ArchiveInspection.inspect(report.url, deep: true)
        XCTAssertThrowsError(try plan.save(fresh, to: repairedURL, context: JobContext()))
        try damagePayload(donor, "update")
        XCTAssertThrowsError(try plan.save(report, to: repairedURL, context: JobContext()))
        XCTAssertFalse(fm.fileExists(atPath: repairedURL.path))
    }

    func testSourceRepairLowSpaceCancelAndPostPreviewMutationLeaveNoOutput() throws {
        final class Token: @unchecked Sendable { weak var job: JobContext? }
        let (report, good) = try repairPair(damages: ["large.bin"], target: .raw, donor: .lz4b)
        let plan = try ArchiveSourceRepair.prepare(report, donorURL: good.url, context: JobContext())
        let before = try fm.contentsOfDirectory(atPath: root.path).sorted()
        let noSpace = JobContext(capacity: .init { _ in 1 })
        XCTAssertThrowsError(try plan.save(report, to: repairedURL, context: noSpace))
        let cancelled = JobContext()
        cancelled.cancel()
        XCTAssertThrowsError(try ArchiveSourceRepair.prepare(report, donorURL: good.url, context: cancelled)) {
            XCTAssertTrue($0 is CancellationError)
        }
        for mode in [ConversionPublication.staged, .direct] {
            for threshold in [0.0, 0.85] {
                let token = Token()
                let job = JobContext { progress, _ in
                    if progress >= threshold { token.job?.cancel() }
                }
                token.job = job
                XCTAssertThrowsError(try plan.save(report, to: repairedURL, context: job, publication: mode)) {
                    XCTAssertTrue($0 is CancellationError, $0.localizedDescription)
                }
                XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).sorted(), before)
            }
        }
        try damagePayload(try XCTUnwrap(report.source), "update")
        XCTAssertThrowsError(try plan.save(report, to: repairedURL, context: JobContext()))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).sorted(), before)
    }

    func testSourceRepairDetectsTargetTamperingDuringReadback() throws {
        let (report, good) = try repairPair()
        let plan = try ArchiveSourceRepair.prepare(report, donorURL: good.url, context: JobContext())
        let target = repairedURL
        let modified = OSAllocatedUnfairLock(initialState: false)
        let job = JobContext { fraction, _ in
            guard fraction >= 0.85, !modified.withLock({ $0 }) else { return }
            do {
                let handle = try FileHandle(forUpdating: target)
                defer { try? handle.close() }
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: Data([1]))
                try handle.synchronize()
                modified.withLock { $0 = true }
            } catch { XCTFail(error.localizedDescription) }
        }
        XCTAssertThrowsError(try plan.save(report, to: target, context: job, publication: .direct))
        XCTAssertTrue(modified.withLock { $0 })
        XCTAssertFalse(fm.fileExists(atPath: target.path))
    }

    func testSourceRepairRejectsNewDestinationAppearingDuringWrite() throws {
        let (report, good) = try repairPair(damages: ["large.bin"], target: .lz4b, donor: .lz4b)
        let plan = try ArchiveSourceRepair.prepare(report, donorURL: good.url, context: JobContext())
        let target = repairedURL
        let job = JobContext { _, _ in
            try? Data("occupied".utf8).write(to: target, options: .withoutOverwriting)
        }
        XCTAssertThrowsError(try plan.save(report, to: target, context: job, publication: .staged))
        XCTAssertEqual(try Data(contentsOf: target), Data("occupied".utf8))
        try fm.removeItem(at: target)
        let final = try plan.save(report, to: target, context: JobContext())
        try final.verify(deep: true, context: JobContext())
    }

    func testSourceRepairCannotUseChangedInputDuringWrite() throws {
        let (report, good) = try repairPair()
        let plan = try ArchiveSourceRepair.prepare(report, donorURL: good.url, context: JobContext())
        let changed = OSAllocatedUnfairLock(initialState: false)
        let job = JobContext { _, _ in
            guard !changed.withLock({ $0 }) else { return }
            do {
                let handle = try FileHandle(forUpdating: good.url)
                defer { try? handle.close() }
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: Data([1]))
                try handle.synchronize()
                changed.withLock { $0 = true }
            } catch { XCTFail(error.localizedDescription) }
        }
        XCTAssertThrowsError(try plan.save(report, to: repairedURL, context: job))
        XCTAssertTrue(changed.withLock { $0 })
        XCTAssertFalse(fm.fileExists(atPath: repairedURL.path))
    }

    @MainActor func testSourceRepairWorkspaceGuardsDraftAndRefreshesLibrary() async throws {
        let (report, good) = try repairPair()
        let suite = "SourceRepair-\(UUID())"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        let db = StudioHistory(file: root.appendingPathComponent("jobs.db"))
        let store = WorkspaceStore(defaults: settings, batchJournal: BatchJournal(file: root.appendingPathComponent("q.plist")),
                                   libraryCacheURL: root.appendingPathComponent("cache.db"), history: db)
        let original = try NUPArchive(url: report.url)
        store.archive = original
        store.editDraft = ArchiveEditDraft(archive: original)
        store.library = try LibraryScanner.scan(root)
        store.repairReport = report
        store.editDraft?.packages[0].name = "Unsaved"
        store.checkRepairSource(report, donor: good.url)
        XCTAssertFalse(store.busy)
        XCTAssertTrue(store.hasPendingEdits)
        store.discardEdits()
        store.checkRepairSource(report, donor: good.url)
        try await waitForWorkspaceJob(store)
        XCTAssertTrue(try XCTUnwrap(store.sourceRepair).complete)
        store.repairReport = nil
        XCTAssertNil(store.sourceRepair)
        store.repairReport = report
        store.checkRepairSource(report, donor: good.url)
        try await waitForWorkspaceJob(store)
        for locale in [AppLanguage.de, .en, .ro] {
            let view = ArchiveRepairView(store: store, report: report)
                .environment(\.appLanguage, locale).defaultAppStorage(settings)
            let host = NSHostingView(rootView: view)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.fittingSize.width, 810, accuracy: 1)
        }
        store.editDraft?.packages[0].name = "Guard again"
        store.saveRepairedCopy(report, to: repairedURL)
        XCTAssertFalse(store.busy)
        store.discardEdits()
        settings.set(ArchiveOpenMode.readOnly.rawValue, forKey: ArchiveOpenMode.key)
        store.saveRepairedCopy(report, to: repairedURL)
        try await waitForWorkspaceJob(store)
        XCTAssertNil(store.repairError)
        XCTAssertNil(store.repairReport)
        XCTAssertNil(store.sourceRepair)
        XCTAssertEqual(store.archive?.url, repairedURL)
        XCTAssertEqual(store.archive?.openedReadOnly, true)
        XCTAssertEqual(store.lastOutput, repairedURL)
        XCTAssertEqual(store.library?.entries.count, 3)
        XCTAssertTrue(try db.events().contains { $0.kind == .repair && $0.url == repairedURL })
        XCTAssertEqual(try ArchiveInspection.inspect(report.url, deep: true).fileCheck?.failed, 1)
    }

    func testSourceRepairStreamingKeepsMemoryBounded() throws {
        let stream = try write("bulk/romfs/payload", Data())
        let handle = try FileHandle(forWritingTo: stream)
        let buffer = Data(repeating: 24, count: 1 << 20)
        for _ in 0..<96 { try handle.write(contentsOf: buffer) }
        try handle.close()
        let bad = root.appendingPathComponent("bad.nup"), donor = root.appendingPathComponent("second.nup")
        for (url, codec) in [(bad, NUPCompressionCodec.raw), (donor, .zstandard)] {
            try autoreleasepool {
                try NUPWriter.pack(source: root.appendingPathComponent("bulk"), destination: url,
                                   options: .init(codec: codec), context: JobContext())
            }
        }
        try damagePayload(NUPArchive(url: bad), "payload")
        let report = try ArchiveInspection.inspect(bad, deep: true)
        let start = try XCTUnwrap(ProcessReading.current()).footprint
        let peak = OSAllocatedUnfairLock(initialState: start)
        let job = JobContext { _, _ in
            if let reading = ProcessReading.current() { peak.withLock { $0 = max($0, reading.footprint) } }
        }
        let plan = try ArchiveSourceRepair.prepare(report, donorURL: donor, context: job)
        let recovered = try plan.save(report, to: repairedURL, context: job)
        let end = try XCTUnwrap(ProcessReading.current()).footprint
        let maxUsage = peak.withLock { max($0, end) }
        print("MEMORY repair 96 MiB, start \(start >> 20), sampled max \(maxUsage >> 20), end \(end >> 20) MiB")
        XCTAssertLessThan(maxUsage - start, 64 << 20)
        XCTAssertEqual(recovered.files.first?.size, 96 << 20)
        XCTAssertTrue(recovered.compression.isRawOnly)
        try recovered.verify(deep: true, context: JobContext())
    }

    func testSourceRepairSMBReadAndPublishWithoutChangingEitherInput() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("NUP_STUDIO_SMB_TEST_FOLDER")
        }
        let folder = URL(fileURLWithPath: path).appendingPathComponent(".repair-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        XCTAssertEqual(try ConversionPublication.mode(in: folder), .direct)
        let (local, good) = try repairPair(damages: ["large.bin", "dlc"], target: .zstandard, donor: .lz4b)
        let a = folder.appendingPathComponent("damaged.nup"), b = folder.appendingPathComponent("donor.nup")
        let damagedBytes = try Data(contentsOf: local.url), donorBytes = try Data(contentsOf: good.url)
        try damagedBytes.write(to: a, options: .withoutOverwriting)
        try donorBytes.write(to: b, options: .withoutOverwriting)
        let report = try ArchiveInspection.inspect(a, deep: true)
        let plan = try ArchiveSourceRepair.prepare(report, donorURL: b, context: JobContext())
        XCTAssertEqual(plan.matched, 3)
        let target = folder.appendingPathComponent("new.nup")
        let result = try plan.save(report, to: target, context: JobContext())
        try result.verify(deep: true, context: JobContext())
        XCTAssertEqual(try Data(contentsOf: a), damagedBytes)
        XCTAssertEqual(try Data(contentsOf: b), donorBytes)
        XCTAssertThrowsError(try plan.save(report, to: target, context: JobContext()))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix("._") }.sorted(),
                       ["damaged.nup", "donor.nup", "new.nup"])
    }

    func testSMBOutputRefreshValidatesMarkerTOCMetadataAndPayload() throws {
        let source = try packed(options: .init(name: "Sample", codec: .raw))
        let original = try Data(contentsOf: source.url)
        let payload = try XCTUnwrap(source.files.first { $0.size > 0 }).offset
        let metadata = try XCTUnwrap(source.packages.first { $0.metaSize > 8 }).metaOffset + 8
        let job = JobContext(outputOperations: .init(isSMB: { _ in true }))
        let tickets = OutputRecovery(directory: root.appendingPathComponent("refresh-tickets", isDirectory: true))
        let offsets: [UInt64?] = [nil, 0, 128, metadata, payload]
        for offset in offsets {
            let target = root.appendingPathComponent("refresh-\(UUID()).nup")
            let writer = try NUPOutput(target: target, publication: .direct, recovery: tickets)
            defer { writer.close() }
            try writer.output.write(contentsOf: original.dropFirst(128))
            let result = try writer.preview(header: source.header, toc: source.toc, context: job)
            _ = try ArchiveInspection.verifyFiles(in: result, input: writer.output, context: job, creating: writer)
            if let offset {
                let other = try regularFile(target, writable: true)
                let byte = try readRange(other, offset: offset, count: 1)
                try other.seek(toOffset: offset)
                try other.write(contentsOf: Data([byte[0] ^ 1]))
                try other.synchronize()
                try other.close()
            }
            // Trigger the slow path deterministically even with a local test volume.
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(2)], ofItemAtPath: target.path)
            XCTAssertNotEqual(try FileRevision(at: target), result.revision)
            if offset == nil {
                var rechecked = false
                let published = try writer.publish(result, context: job, recheck: { rechecked = true })
                XCTAssertTrue(rechecked)
                try published.verify(deep: true, context: job)
                XCTAssertEqual(try Data(contentsOf: target), original)
            } else {
                XCTAssertThrowsError(try writer.publish(result, context: job))
                XCTAssertNil(try? NUPArchive(url: target, recoverPendingMetadata: false))
            }
        }
        XCTAssertEqual(try Data(contentsOf: source.url), original)
    }

    func testDelayedOutputPublicationOnRequestedSMBFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("NUP_STUDIO_SMB_TEST_FOLDER")
        }
        let folder = URL(fileURLWithPath: path).appendingPathComponent(".output-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        XCTAssertEqual(try ConversionPublication.mode(in: folder), .direct)
        // Pause once at the first readback, past the SMB attributes cache.
        func slowCheck() -> JobContext {
            JobContext { fraction, message in
                if fraction == 0.85 && message.text(in: .de).hasPrefix("Prüfe Ausgabe 1/") {
                    Thread.sleep(forTimeInterval: 4.2)
                }
            }
        }
        // Use different files. Truncating a duplicate extent can itself
        // refresh the server's mode before verification even begins.
        try write("unique/base/romfs/a", Data(repeating: 1, count: 512 * 1024))
        try write("unique/base/romfs/b", Data(repeating: 2, count: 512 * 1024))
        let packed = try NUPWriter.packVerified(source: root.appendingPathComponent("unique"),
            destination: folder.appendingPathComponent("new.nup"), options: .init(), context: slowCheck())
        try packed.verify(deep: true, context: JobContext())
        let (report, good) = try repairPair()
        let original = try Data(contentsOf: report.url), donor = try Data(contentsOf: good.url)
        let converted = try good.converted(to: folder.appendingPathComponent("converted.nup"),
            options: .init(), context: JobContext(), willPublish: { _ in Thread.sleep(forTimeInterval: 4.2) })
        try converted.verify(deep: true, context: JobContext())
        let plan = try ArchiveSourceRepair.prepare(report, donorURL: good.url, context: JobContext())
        let restored = try plan.save(report, to: folder.appendingPathComponent("restored.nup"), context: slowCheck())
        try restored.verify(deep: true, context: JobContext())
        XCTAssertEqual(try Data(contentsOf: report.url), original)
        XCTAssertEqual(try Data(contentsOf: good.url), donor)
    }

    func testSourceRepairRechecksBothSMBInputsAfterScan() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("NUP_STUDIO_SMB_TEST_FOLDER")
        }
        let folder = URL(fileURLWithPath: path).appendingPathComponent(".repair-inputs-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let (local, good) = try repairPair()
        let damaged = try Data(contentsOf: local.url), healthy = try Data(contentsOf: good.url)
        for variant in ["unchanged", "newDamage", "brokenDonor"] {
            let input = folder.appendingPathComponent("source-\(variant).nup")
            let donor = folder.appendingPathComponent("donor-\(variant).nup")
            let target = root.appendingPathComponent("recovered-\(variant).nup")
            try damaged.write(to: input, options: .withoutOverwriting)
            try healthy.write(to: donor, options: .withoutOverwriting)
            let report = try ArchiveInspection.inspect(input, deep: true)
            XCTAssertNotNil(report.source?.revision.smbContentID)
            let plan = try ArchiveSourceRepair.prepare(report, donorURL: donor, context: JobContext())
            XCTAssertTrue(plan.complete)
            _ = try LibraryScanner.scan(folder)
            if variant == "unchanged" {
                XCTAssertTrue(try ArchiveSourceRepair.prepare(report, donorURL: donor, context: JobContext()).complete)
                let output = try plan.save(report, to: target, context: JobContext())
                try output.verify(deep: true, context: JobContext())
                XCTAssertEqual(try Data(contentsOf: input), damaged)
                XCTAssertEqual(try Data(contentsOf: donor), healthy)
            } else {
                if variant == "newDamage" { try damagePayload(NUPArchive(url: input), "update") }
                else { try damagePayload(NUPArchive(url: donor), "raw.bin") }
                XCTAssertThrowsError(try plan.save(report, to: target, context: JobContext()))
                XCTAssertFalse(try destinationExists(target))
            }
        }
    }

    func testSourceRepairRequiresFullCheckAndValidTOC() throws {
        let (report, donor) = try repairPair()
        let shallow = try ArchiveInspection.inspect(report.url, deep: false)
        XCTAssertThrowsError(try ArchiveSourceRepair.prepare(shallow, donorURL: donor.url, context: JobContext()))
        let healthy = try ArchiveInspection.inspect(donor.url, deep: true)
        XCTAssertThrowsError(try ArchiveSourceRepair.prepare(healthy, donorURL: report.url, context: JobContext()))
        var data = try Data(contentsOf: donor.url)
        data[129] ^= 1
        try data.write(to: donor.url)
        XCTAssertThrowsError(try ArchiveSourceRepair.prepare(report, donorURL: donor.url, context: JobContext()))
    }
}
