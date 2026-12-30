import XCTest
import Darwin
@testable import NUPStudio

extension NUPCoreTests {
    func testOutputPublicationUsesExclusiveRenameOrSafeFallback() throws {
        let payload = Data("complete".utf8)
        for fallback in [false, true] {
            let source = try write("output-\(fallback).partial", payload)
            let target = root.appendingPathComponent("output-\(fallback).nup")
            var attempted = false
            let rename: TransactionJournal.ExclusiveRename = { from, to in
                attempted = true
                if fallback { throw POSIXError(.ENOTSUP) }
                try TransactionJournal.nativeRename(from, to)
            }
            try publishFile(source, to: target, exclusiveRename: rename)
            XCTAssertTrue(attempted)
            XCTAssertFalse(fm.fileExists(atPath: source.path))
            try Data([0]).write(to: source)
            XCTAssertThrowsError(try publishFile(source, to: target, exclusiveRename: rename))
            XCTAssertEqual(try Data(contentsOf: target), payload)
            XCTAssertEqual(try Data(contentsOf: source), Data([0]))
        }
        let source = try write("cannot-rename.partial", payload)
        let target = root.appendingPathComponent("unpublished.nup")
        XCTAssertThrowsError(try publishFile(source, to: target) { _, _ in throw POSIXError(.EACCES) })
        XCTAssertFalse(fm.fileExists(atPath: target.path))
    }

    private func portableJournal(_ data: Data, at destination: URL) throws {
        let temporary = try write("journal-\(UUID().uuidString)", data)
        defer { try? fm.removeItem(at: temporary) }
        try TransactionJournal.publish(temporary, to: destination, failure: "Test publication") { _, _ in
            throw POSIXError(.ENOTSUP)
        }
    }

    func testPortableRecoveryPreservesUnrelatedFilesAndAllowsReopening() throws {
        let original = try Data(contentsOf: packed().url)
        for committed in [false, true] {
            let url = try write("extra-\(committed).nup", original)
            let archive = try NUPArchive(url: url), file = try regularFile(url, writable: true)
            var metadata = archive.packages[0].metadata
            metadata[5] = Data("Edited".utf8)
            let transaction = try MetadataTransaction(archive: archive, package: 0, metadata: metadata, input: file)
            let paths = MetadataTransaction.journals(for: url)
            try portableJournal(transaction.journalData, at: paths.pending)
            try transaction.writePayload(to: file)
            try transaction.writeRecord(to: file)
            try transaction.writeHeader(to: file)
            if committed { try transaction.markCommitted(url: url) }
            try file.close()
            let journal = committed ? paths.committed : paths.pending
            let marker = journal.appendingPathComponent("unrelated.txt")
            let bytes = Data("Other client".utf8)
            try bytes.write(to: marker)
            let recovered = try NUPArchive(url: url)
            XCTAssertEqual(recovered.packages[0].metadata, committed ? metadata : archive.packages[0].metadata)
            XCTAssertEqual(try Data(contentsOf: marker), bytes)
            XCTAssertFalse(fm.fileExists(atPath: journal.appendingPathComponent("record").path))
            XCTAssertEqual(try NUPArchive(url: url).header, recovered.header)
            XCTAssertThrowsError(try ArchiveContentJournal.requireNoPendingChanges(at: url)) {
                XCTAssertTrue($0.localizedDescription.contains(journal.path))
            }
        }
    }

    func testJournalCleanupRefusesReplacedRecordsAndLinkedFolders() throws {
        let journal = root.appendingPathComponent("pending")
        try portableJournal(Data([1]), at: journal)
        let original = try TransactionJournal.Record(at: journal)
        let alias = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: journal)
        XCTAssertThrowsError(try original.remove(at: alias))
        let record = journal.appendingPathComponent("record")
        XCTAssertEqual(try Data(contentsOf: record), Data([1]))
        try Data([2]).write(to: record, options: .atomic)
        XCTAssertThrowsError(try original.remove(at: journal))
        XCTAssertEqual(try Data(contentsOf: record), Data([2]))
    }

    func testPortableJournalPublicationCommitAndLegacyReading() throws {
        let bytes = Data("complete undo record".utf8)
        let pending = root.appendingPathComponent("pending"), committed = root.appendingPathComponent("committed")
        try portableJournal(bytes, at: pending)
        var directory: ObjCBool = false
        XCTAssertTrue(fm.fileExists(atPath: pending.path, isDirectory: &directory)); XCTAssertTrue(directory.boolValue)
        let input = try TransactionJournal.open(pending)
        XCTAssertEqual(try readExactly(input, bytes.count), bytes); try input.close()
        try TransactionJournal.commit(pending, to: committed, failure: "Test commit") { _, _ in throw POSIXError(.ENOTSUP) }
        XCTAssertFalse(fm.fileExists(atPath: pending.path))
        let output = try TransactionJournal.open(committed)
        XCTAssertEqual(try readExactly(output, bytes.count), bytes); try output.close()
        let legacy = try write("legacy", bytes), old = try TransactionJournal.open(legacy)
        XCTAssertEqual(try readExactly(old, bytes.count), bytes); try old.close()
    }

    func testPortablePublicationNeverReplacesExistingTargetsOrFollowsSymlinks() throws {
        let bytes = Data("keep existing".utf8)
        let file = try write("existing-file", bytes)
        let nonempty = root.appendingPathComponent("existing-folder")
        try write("existing-folder/keep", bytes)
        let empty = root.appendingPathComponent("empty-folder")
        try fm.createDirectory(at: empty, withIntermediateDirectories: false)
        let link = root.appendingPathComponent("dangling-link")
        try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("missing"))
        for target in [file, nonempty, empty, link] {
            XCTAssertThrowsError(try portableJournal(Data("replacement".utf8), at: target))
        }
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(try Data(contentsOf: nonempty.appendingPathComponent("keep")), bytes)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: empty.path), [])
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), root.appendingPathComponent("missing").path)
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".nup-journal-") })

        let pending = root.appendingPathComponent("pending")
        try portableJournal(bytes, at: pending)
        XCTAssertThrowsError(try TransactionJournal.commit(pending, to: nonempty, failure: "Test commit") { _, _ in throw POSIXError(.ENOTSUP) })
        let preserved = try TransactionJournal.open(pending)
        XCTAssertEqual(try readExactly(preserved, bytes.count), bytes); try preserved.close()
    }

    func testJournalFallbackDoesNotHidePermissionErrorsOrOpenLinkedRecords() throws {
        let source = try write("source", Data([1, 2, 3])), target = root.appendingPathComponent("target")
        XCTAssertThrowsError(try TransactionJournal.publish(source, to: target, failure: "Test") { _, _ in throw POSIXError(.EACCES) })
        XCTAssertEqual(try Data(contentsOf: source), Data([1, 2, 3]))
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        let folder = root.appendingPathComponent("linked-record")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("record"), withDestinationURL: source)
        XCTAssertThrowsError(try TransactionJournal.open(folder))
        let alias = root.appendingPathComponent("linked-folder")
        try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
        XCTAssertThrowsError(try TransactionJournal.open(alias))
        XCTAssertEqual(try Data(contentsOf: source), Data([1, 2, 3]))
    }

    func testPortableMetadataJournalsRecoverAtEveryWriteStage() throws {
        let original = try Data(contentsOf: packed().url)
        for package in [0, 2] {
            for stage in 0...4 {
                let url = try write("portable-\(package)-\(stage).nup", original)
                let archive = try NUPArchive(url: url), input = try regularFile(url)
                var metadata = archive.packages[package].metadata; metadata[5] = Data("Portable title".utf8)
                let transaction = try MetadataTransaction(archive: archive, package: package, metadata: metadata, input: input)
                try input.close()
                let paths = MetadataTransaction.journals(for: url)
                try portableJournal(transaction.journalData, at: paths.pending)
                let output = try regularFile(url, writable: true)
                if stage >= 1 { try transaction.writePayload(to: output) }
                if stage >= 2 { try transaction.writeRecord(to: output) }
                if stage >= 3 { try transaction.writeHeader(to: output) }
                if stage == 4 { try transaction.markCommitted(url: url) }
                try output.close()
                let recovered = try NUPArchive(url: url)
                if stage < 4 { XCTAssertEqual(try Data(contentsOf: url), original) }
                else { XCTAssertEqual(recovered.packages[package].text(5, profile: .specification), "Portable title") }
                XCTAssertEqual(recovered.revision.inode, archive.revision.inode)
                XCTAssertFalse(fm.fileExists(atPath: paths.pending.path)); XCTAssertFalse(fm.fileExists(atPath: paths.committed.path))
                try recovered.verify(deep: true, context: JobContext())
            }
        }
    }

    func testPortableContentJournalRollsBackAndKeepsCommittedMetadata() throws {
        let original = try Data(contentsOf: packed().url)
        for committed in [false, true] {
            let url = try write("content-\(committed).nup", original), archive = try NUPArchive(url: url)
            var metadata = archive.packages[0].metadata; metadata[5] = Data("Portable content edit".utf8)
            let plan = try ArchiveFilePlan(archive: archive, groups: [], stageSize: 0, metadata: [0: metadata])
            let journal = ArchiveContentJournal(archive: archive, plan: plan), input = try regularFile(url)
            try journal.prepare(url: url, file: input)
            let paths = ArchiveContentJournal.journals(for: url), bytes = try Data(contentsOf: paths.pending)
            try fm.removeItem(at: paths.pending); try portableJournal(bytes, at: paths.pending)
            let output = try regularFile(url, writable: true), stageURL = try write("empty-stage", Data())
            let stage = try regularFile(stageURL)
            _ = try plan.appendPayloads(input: input, output: output, stage: stage, context: JobContext())
            try plan.writeTOC(to: output); try plan.writeHeader(to: output)
            if committed { try ArchiveContentJournal.markCommitted(url: url) }
            try stage.close(); try input.close(); try output.close()
            let recovered = try NUPArchive(url: url)
            if committed { XCTAssertEqual(recovered.packages[0].text(5, profile: .specification), "Portable content edit") }
            else { XCTAssertEqual(try Data(contentsOf: url), original) }
            XCTAssertFalse(fm.fileExists(atPath: paths.pending.path)); XCTAssertFalse(fm.fileExists(atPath: paths.committed.path))
            try recovered.verify(deep: true, context: JobContext())
        }
    }

    func testPortableRepairJournalRecoversUUIDRepair() throws {
        let healthy = try packed(), bytes = try Data(contentsOf: healthy.url)
        var broken = bytes; broken[80] ^= 1
        for committed in [false, true] {
            let url = try write("repair-\(committed).nup", broken), report = try ArchiveDiagnosis.inspectUUID(url)
            let journal = try ArchiveRepairJournal(source: XCTUnwrap(report.source), layout: XCTUnwrap(report.proposed))
            let paths = ArchiveRepairJournal.journals(for: url)
            try portableJournal(journal.data, at: paths.pending)
            let output = try regularFile(url, writable: true)
            try journal.writeRecords(to: output); try journal.writeHeader(to: output)
            if committed { try ArchiveRepairJournal.markCommitted(url: url) }
            try output.close()
            let recovered = try NUPArchive(url: url, validation: .browsing)
            XCTAssertEqual(recovered.hasCanonicalUUID, committed)
            XCTAssertEqual(try Data(contentsOf: url), committed ? bytes : broken)
            XCTAssertFalse(fm.fileExists(atPath: paths.pending.path)); XCTAssertFalse(fm.fileExists(atPath: paths.committed.path))
        }
    }

    func testSMBRepairAfterDirectoryEnumeration() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("NUP_STUDIO_SMB_TEST_FOLDER")
        }
        let folder = URL(fileURLWithPath: path).appendingPathComponent(".nup-order-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let (grouped, expected) = try foldersFirstFixture()
        let target = folder.appendingPathComponent("order.nup")
        try Data(contentsOf: grouped).write(to: target)
        let source = try NUPArchive(url: target, validation: .browsing)
        let listing = try LibraryScanner.scan(folder)
        XCTAssertEqual(listing.entries.count, 1)
        let ordered = try ArchiveRepair.correctOnOpen(source, context: JobContext())
        try ordered.revision.requireCurrent(at: target)
        XCTAssertEqual(try Data(contentsOf: target), expected)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["order.nup"])
    }

    func testSMBRepairStillRejectsChangedFileAfterDirectoryEnumeration() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("NUP_STUDIO_SMB_TEST_FOLDER")
        }
        let folder = URL(fileURLWithPath: path).appendingPathComponent(".nup-change-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let (grouped, _) = try foldersFirstFixture()
        let target = folder.appendingPathComponent("changed.nup")
        try Data(contentsOf: grouped).write(to: target)
        let source = try NUPArchive(url: target, validation: .browsing)
        var changed = try Data(contentsOf: target)
        let offset = try XCTUnwrap(source.files.first { $0.size > 0 }?.offset)
        changed[Int(offset)] ^= 1
        let writer = try regularFile(target, writable: true)
        try writer.seek(toOffset: offset)
        try writer.write(contentsOf: Data([changed[Int(offset)]]))
        try writer.close()
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: target.path)
        _ = try LibraryScanner.scan(folder)
        XCTAssertThrowsError(try ArchiveRepair.correctOnOpen(source, context: JobContext()))
        XCTAssertEqual(try Data(contentsOf: target), changed)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["changed.nup"])
    }

    func testMetadataTransactionsOnRequestedSMBFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("Set NUP_STUDIO_SMB_TEST_FOLDER to run the optional network-volume integration test.")
        }
        let folder = URL(fileURLWithPath: path).appendingPathComponent(".nup-journal-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let local = try packed(), url = folder.appendingPathComponent("test.nup")
        try Data(contentsOf: local.url).write(to: url)
        let original = try NUPArchive(url: url)
        // Directory enumeration can refresh the provisional mode on SMB.
        XCTAssertEqual(try LibraryScanner.scan(folder).entries.count, 1)
        var metadata = original.packages[0].metadata; metadata[5] = Data("SMB edited title".utf8)
        let edited = try original.applyEdits(ArchiveEditRequest(metadata: [0: metadata]))
        let beforeCancel = try Data(contentsOf: url)
        XCTAssertEqual(edited.revision, try NUPArchive(url: url).revision)
        XCTAssertEqual(edited.packages[0].text(5, profile: .specification), "SMB edited title")
        XCTAssertEqual(edited.files.map(\.hash), original.files.map(\.hash))
        XCTAssertEqual(edited.revision.inode, original.revision.inode)
        try edited.verify(deep: true, context: JobContext())
        // A stale editor must still reject a real metadata change after a scan.
        XCTAssertEqual(try LibraryScanner.scan(folder).entries.count, 1)
        var stale = original.packages[0].metadata
        stale[5] = Data("Stale edit".utf8)
        XCTAssertThrowsError(try original.applyEdits(.init(metadata: [0: stale])))
        XCTAssertEqual(try Data(contentsOf: url), beforeCancel)

        final class Box: @unchecked Sendable { var context: JobContext? }
        let box = Box()
        box.context = JobContext { fraction, _ in if fraction >= 0.85 { box.context?.cancel() } }
        metadata[5] = Data("Must roll back".utf8)
        XCTAssertThrowsError(try MetadataTransaction.update(archive: edited, package: 0, metadata: metadata, context: box.context!)) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertEqual(try Data(contentsOf: url), beforeCancel)
        let fresh = try NUPArchive(url: url), input = try regularFile(url)
        let transaction = try MetadataTransaction(archive: fresh, package: 0, metadata: metadata, input: input)
        try input.close(); try transaction.prepare(url: url)
        var isDirectory: ObjCBool = false
        let paths = MetadataTransaction.journals(for: url)
        XCTAssertTrue(fm.fileExists(atPath: paths.pending.path, isDirectory: &isDirectory)); XCTAssertTrue(isDirectory.boolValue)
        let output = try regularFile(url, writable: true)
        try transaction.writePayload(to: output); try transaction.writeRecord(to: output); try transaction.writeHeader(to: output)
        try output.close()
        _ = try NUPArchive(url: url)
        XCTAssertEqual(try Data(contentsOf: url), beforeCancel)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["test.nup"])

        // Multiple package changes use the streamed content journal, including
        // its reader during rollback. Exercise that same SMB cleanup path.
        let current = try NUPArchive(url: url)
        var other = current.packages[1].metadata; other[5] = Data("SMB update title".utf8)
        let multi = try current.applyEdits(ArchiveEditRequest(metadata: [0: metadata, 1: other]), context: JobContext())
        try multi.revision.requireCurrent(at: url)
        XCTAssertEqual(multi.packages[0].text(5, profile: .specification), "Must roll back")
        XCTAssertEqual(multi.packages[1].text(5, profile: .specification), "SMB update title")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["test.nup"])
        let beforeContentRecovery = try Data(contentsOf: url)
        other[5] = Data("Interrupted content edit".utf8)
        let plan = try ArchiveFilePlan(archive: multi, groups: [], stageSize: 0, metadata: [1: other])
        let contentJournal = ArchiveContentJournal(archive: multi, plan: plan)
        let contentInput = try regularFile(url), contentOutput = try regularFile(url, writable: true)
        let empty = try regularFile(write("smb-empty-stage", Data()))
        try contentJournal.prepare(url: url, file: contentInput)
        _ = try plan.appendPayloads(input: contentInput, output: contentOutput, stage: empty, context: JobContext())
        try plan.writeTOC(to: contentOutput); try plan.writeHeader(to: contentOutput)
        try empty.close(); try contentInput.close(); try contentOutput.close()
        _ = try NUPArchive(url: url)
        XCTAssertEqual(try Data(contentsOf: url), beforeContentRecovery)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["test.nup"])

        let damaged = try regularFile(url, writable: true)
        try damaged.seek(toOffset: 80); try damaged.write(contentsOf: Data([multi.header[80] ^ 1])); try damaged.close()
        let report = try ArchiveDiagnosis.inspectUUID(url)
        let repaired = try ArchiveRepair.apply(report, selection: [.uuid])
        try repaired.revision.requireCurrent(at: url)
        XCTAssertTrue(repaired.hasCanonicalUUID)
        XCTAssertEqual(try Data(contentsOf: url), beforeContentRecovery)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["test.nup"])

        let (grouped, expected) = try foldersFirstFixture()
        let target = folder.appendingPathComponent("order.nup")
        try Data(contentsOf: grouped).write(to: target)
        let source = try NUPArchive(url: target, validation: .browsing)
        let ordered = try ArchiveRepair.correctOnOpen(source, context: JobContext())
        try ordered.revision.requireCurrent(at: target)
        XCTAssertTrue(ordered.permitsEditing)
        XCTAssertEqual(try Data(contentsOf: target), expected)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), ["order.nup", "test.nup"])
    }
}

extension NUPCoreTests {
    private func changeRevisionDuringCommitPause(_ url: URL) -> JobContext {
        final class Box: @unchecked Sendable { weak var job: JobContext? }
        let box = Box()
        let context = JobContext { fraction, _ in
            guard fraction == 0.98, let job = box.job else { return }
            job.setPaused(true)
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) {
                defer { job.setPaused(false) }
                do {
                    let before = try FileRevision(at: url)
                    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)],
                                                          ofItemAtPath: url.path)
                    XCTAssertNotEqual(try FileRevision(at: url), before)
                } catch { XCTFail(error.localizedDescription) }
            }
        }
        box.job = context
        return context
    }

    func testFinalTransactionPauseRechecksVerifiedRevisionAndRollsBackEachJournalType() throws {
        let changed = L10n.text("Container wurde seit dem Öffnen verändert. Bitte erneut öffnen.")
        let original = try packed()
        let bytes = try Data(contentsOf: original.url)
        var metadata = original.packages[0].metadata
        metadata[5] = Data("Changed name".utf8)
        XCTAssertThrowsError(try MetadataTransaction.update(archive: original, package: 0, metadata: metadata,
                                                             context: changeRevisionDuringCommitPause(original.url))) {
            XCTAssertEqual($0.localizedDescription, changed)
        }
        XCTAssertEqual(try Data(contentsOf: original.url), bytes)
        try ArchiveContentJournal.requireNoPendingChanges(at: original.url)

        let updated = try NUPArchive(url: original.url)
        let folder = try XCTUnwrap(updated.packages[0].romfs)
        let newFile = try write("staging/newfile")
        XCTAssertThrowsError(try updated.editFiles(package: 0, directory: folder, adding: [newFile],
                                                    context: changeRevisionDuringCommitPause(updated.url))) {
            XCTAssertEqual($0.localizedDescription, changed)
        }
        XCTAssertEqual(try Data(contentsOf: updated.url), bytes)
        try ArchiveContentJournal.requireNoPendingChanges(at: updated.url)

        var wrong = bytes
        wrong[80] ^= 1
        let broken = try write("broken-uuid.nup", wrong)
        let report = try ArchiveDiagnosis.inspectUUID(broken)
        XCTAssertTrue(report.canRepair)
        XCTAssertThrowsError(try ArchiveRepair.apply(report, context: changeRevisionDuringCommitPause(broken))) {
            XCTAssertEqual($0.localizedDescription, changed)
        }
        XCTAssertEqual(try Data(contentsOf: broken), wrong)
        try ArchiveRepairJournal.requireNoPendingChanges(at: broken)
    }
}
