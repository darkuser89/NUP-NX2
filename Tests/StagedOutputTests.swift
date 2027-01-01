import XCTest
import Darwin
import os
@testable import NUPStudio

extension NUPCoreTests {
    // Force the real reservation implementation on the local fixture volume.
    private func smbOutputJob() -> JobContext {
        JobContext(outputOperations: .init(rename: { _, _ in throw POSIXError(.ENOTSUP) }, isSMB: { _ in true }))
    }

    private func checkOutputRoundTrip(in folder: URL, context: JobContext) throws {
        let archive = try packed()
        let original = try Data(contentsOf: archive.url)
        let destination = folder.appendingPathComponent("extracted", isDirectory: true)
        try archive.extractAll(destination: destination, context: context)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("updates/458752/romfs/update")), Data("patch".utf8))
        let subtree = folder.appendingPathComponent("subtree", isDirectory: true)
        try archive.extract(package: 0, subtree: "romfs", destination: subtree, context: context)
        XCTAssertEqual(try Data(contentsOf: subtree.appendingPathComponent("日本語.txt")), Data("Grüße 🌍".utf8))
        let saved = folder.appendingPathComponent("edited.nup")
        var changes = archive.packages[0].metadata
        changes[5] = Data("Edited".utf8)
        let copy = try archive.saveEditsAs(.init(metadata: [0: changes]), destination: saved, context: context)
        try copy.verify(deep: true, context: context)
        XCTAssertEqual(copy.packages[0].metadata, changes)
        XCTAssertEqual(try Data(contentsOf: archive.url), original)
        let json = folder.appendingPathComponent("title.json")
        try MetadataExchange(ArchivePackageDraft(copy.packages[0])).export(to: json, context: context)
        XCTAssertEqual(try MetadataExchange.read(json).title, "Edited")
        let report = LibraryIntegrity(entries: [])
        try report.export(.html, to: folder.appendingPathComponent("test.html"), language: .de, context: context)
        try report.export(.csv, to: folder.appendingPathComponent("test.csv"), language: .de, context: context)
        XCTAssertThrowsError(try archive.extractAll(destination: destination, context: context))
        XCTAssertThrowsError(try archive.saveEditsAs(.init(), destination: saved, context: context))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix(".nup-") })
    }

    func testStagedOutputsOnSMBWithoutExclusiveRenameOrLinks() throws {
        try checkOutputRoundTrip(in: root, context: smbOutputJob())
        let finder = try FinderRequest(action: .extract, urls: [root.appendingPathComponent("game.nup")])
        try finder.extract(into: root, context: smbOutputJob())
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("game-Dump/base/romfs/raw.bin").path))
    }

    func testStagedOutputsOnRequestedSMBFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("Set NUP_STUDIO_SMB_TEST_FOLDER for the network output test.")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(".nup-output-test-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        try checkOutputRoundTrip(in: folder, context: JobContext())
    }

    func testSMBDraftRefreshRequiresIdenticalBytesUnderLock() throws {
        try checkDraftRefresh(in: root, operations: .init(isSMB: { _ in true }))
    }

    func testDraftRefreshOnRequestedSMBFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("NUP_STUDIO_SMB_TEST_FOLDER")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
            .appendingPathComponent(".nup-draft-test-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        try checkDraftRefresh(in: folder, operations: .init())
    }

    private func checkDraftRefresh(in folder: URL, operations: StagedOutput.Operations) throws {
        let original = try packed()
        let bytes = try Data(contentsOf: original.url)
        let raw = try XCTUnwrap(original.files.first { $0.name == "raw.bin" })
        var metadata = original.packages[0].metadata
        metadata[5] = Data("Edited".utf8)
        for count in 0...2 {
            var request = ArchiveEditRequest()
            if count > 0 { request.metadata[0] = metadata }
            if count == 2 { request.metadata[1] = [5: Data("Edited update".utf8)] }
            for corrupt in [false, true] {
                let dest = folder.appendingPathComponent("copy-\(count)-\(corrupt).nup")
                let changed = expectation(description: "Refresh after the read-only open")
                let job = JobContext(capacity: .init { _ in UInt64.max }, outputOperations: operations) { _, message in
                    guard message.text(in: .en) == AppLanguage.en.text("Bereite Änderungen vor …") else { return }
                    do {
                        let fm = FileManager.default
                        let url = try XCTUnwrap(fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                            .first { $0.lastPathComponent.hasPrefix(".nup-draft-") })
                        if corrupt {
                            let file = try regularFile(url, writable: true)
                            try file.seek(toOffset: raw.offset)
                            try file.write(contentsOf: Data([bytes[Int(raw.offset)] ^ 1]))
                            try file.close()
                        }
                        // A date before creation would also move the birth date on APFS.
                        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(2)], ofItemAtPath: url.path)
                        changed.fulfill()
                    } catch { XCTFail(error.localizedDescription) }
                }
                if corrupt {
                    XCTAssertThrowsError(try original.saveEditsAs(request, destination: dest, context: job)) { error in
                        XCTAssertEqual(error.localizedDescription, L10n.text("Die SHA-256-Prüfsumme der Kopie stimmt nicht mit der Quelle überein."))
                    }
                    XCTAssertFalse(try destinationExists(dest))
                } else {
                    let copy = try original.saveEditsAs(request, destination: dest, context: job)
                    if count == 0 { XCTAssertEqual(try Data(contentsOf: dest), bytes) }
                    for (package, fields) in request.metadata { XCTAssertEqual(copy.packages[package].metadata, fields) }
                    try copy.verify(deep: true, context: JobContext())
                }
                wait(for: [changed], timeout: 0.1)
                XCTAssertEqual(try Data(contentsOf: original.url), bytes)
                XCTAssertFalse(try fm.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix(".nup-") })
            }
        }
    }

    func testOutputSpacePreflightIncludesSubtreeAndChangedCopyBeforeWriting() throws {
        let archive = try packed()
        let target = root.appendingPathComponent("insufficient")
        let sourceBytes = archive.fileSize
        let noRoom = JobContext(capacity: .init { _ in 1 }, outputOperations: .init(rename: { _, _ in
            XCTFail("Probe ran despite insufficient space")
        }))
        let onlySource = JobContext(capacity: .init { _ in sourceBytes })
        let before = try fm.contentsOfDirectory(atPath: root.path).sorted()
        XCTAssertThrowsError(try archive.extractAll(destination: target, context: noRoom))
        XCTAssertThrowsError(try archive.extract(package: 0, subtree: "exefs", destination: target, context: noRoom))
        XCTAssertThrowsError(try archive.saveEditsAs(.init(), destination: target, context: noRoom))
        XCTAssertThrowsError(try archive.saveEditsAs(.init(metadata: [0: [5: Data("New".utf8)]]),
                                                   destination: target, context: onlySource))
        XCTAssertThrowsError(try LibraryIntegrity(entries: []).export(.csv, to: target, language: .de, context: noRoom))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).sorted(), before)
        // The selected update is much smaller than the complete dump.
        try archive.extract(package: 1, subtree: "romfs", destination: target, context: JobContext(capacity: .init { _ in 5 }))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("update")), Data("patch".utf8))
    }

    func testUnsupportedOutputFailsInProbeWithoutStartingTransfer() throws {
        let job = JobContext(outputOperations: .init(rename: { _, _ in throw POSIXError(.EACCES) },
                                                      isSMB: { _ in XCTFail("Access denied must not fall back"); return true }))
        let target = root.appendingPathComponent("report.csv")
        XCTAssertThrowsError(try ExchangeOutput.write(to: target, bytes: 20, context: job) { _ in
            XCTFail("Export started before capability check")
        }) { XCTAssertTrue($0 is NUPError) }
        let unsupported = JobContext(outputOperations: .init(rename: { _, _ in throw POSIXError(.ENOTSUP) }, isSMB: { _ in false }))
        XCTAssertThrowsError(try StagedOutput(target: target, prefix: "extract", folder: true, required: 0, context: unsupported))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: root.path).isEmpty)
        try ExchangeOutput.write(to: target, bytes: 1, context: unsupported) { try $0.write(contentsOf: Data([7])) }
        XCTAssertEqual(try Data(contentsOf: target), Data([7]))
    }

    func testReservedOutputRejectsCompetingCreationBeforeAndDuringPublication() throws {
        let target = root.appendingPathComponent("target")
        let foreign = Data("Other client".utf8)
        XCTAssertThrowsError(try ExchangeOutput.write(to: target, bytes: 1, context: smbOutputJob()) { file in
            try file.write(contentsOf: Data([1]))
            try foreign.write(to: target)
        })
        XCTAssertEqual(try Data(contentsOf: target), foreign)
        let folder = root.appendingPathComponent("other", isDirectory: true)
        let sentinel = folder.appendingPathComponent("mine")
        do {
            let stage = try StagedOutput(target: folder, prefix: "extract", folder: true, required: 1, context: smbOutputJob())
            try stage.writeFile(["romfs", "test"]) { try $0.write(contentsOf: Data([1])) }
            XCTAssertThrowsError(try stage.publish { try foreign.write(to: sentinel) })
        }
        XCTAssertEqual(try Data(contentsOf: sentinel), foreign)
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".nup-") })
    }

    func testCancelledStagingPreservesReplacedFilesAndUnrelatedDirectoryEntries() throws {
        let job = smbOutputJob(), target = root.appendingPathComponent("result")
        let staging: URL
        let sentinel = Data("Foreign".utf8)
        do {
            let stage = try StagedOutput(target: target, prefix: "extract", folder: true, required: 16, context: job)
            staging = stage.url
            try stage.writeFile(["data", "ours"]) { try $0.write(contentsOf: Data([1])) }
            try stage.writeFile(["data", "replaced"]) { try $0.write(contentsOf: Data([2])) }
            try sentinel.write(to: staging.appendingPathComponent("data/replaced"), options: .atomic)
            try sentinel.write(to: staging.appendingPathComponent("data/other"))
            job.cancel()
            XCTAssertThrowsError(try stage.publish()) { XCTAssertTrue($0 is CancellationError) }
        }
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertFalse(fm.fileExists(atPath: staging.appendingPathComponent("data/ours").path))
        for name in ["replaced", "other"] {
            XCTAssertEqual(try Data(contentsOf: staging.appendingPathComponent("data/\(name)")), sentinel)
        }
    }

    func testExtractionPublicationRejectsMissingFilesAndEmptyDirectories() throws {
        let target = root.appendingPathComponent("result")
        for job in [JobContext(), smbOutputJob()] {
            for missing in ["data/file", "data/empty"] {
                let stage = try StagedOutput(target: target, prefix: "extract", folder: true, required: 1, context: job)
                try stage.makeDirectory(["data", "empty"])
                try stage.writeFile(["data", "file"]) { try $0.write(contentsOf: Data([1])) }
                try fm.removeItem(at: stage.url.appendingPathComponent(missing))
                XCTAssertThrowsError(try stage.publish())
                XCTAssertFalse(fm.fileExists(atPath: target.path))
            }
        }
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testExtractionPublicationRejectsTruncatedAndReplacedFilesWithoutDeletingThem() throws {
        let target = root.appendingPathComponent("result")
        for replace in [false, true] {
            let changed: URL
            do {
                let stage = try StagedOutput(target: target, prefix: "extract", folder: true, required: 1, context: smbOutputJob())
                try stage.writeFile(["data", "file"]) { try $0.write(contentsOf: Data([1])) }
                changed = stage.url.appendingPathComponent("data/file")
                if replace { try Data([2]).write(to: changed, options: .atomic) }
                else {
                    let output = try regularFile(changed, writable: true)
                    try output.truncate(atOffset: 0)
                    try output.close()
                }
                XCTAssertThrowsError(try stage.publish())
            }
            XCTAssertFalse(fm.fileExists(atPath: target.path))
            XCTAssertEqual(try Data(contentsOf: changed), replace ? Data([2]) : Data())
        }
    }

    private func checkExtractionRefresh(in folder: URL, context: JobContext) throws {
        let data = Data(repeating: 0x5a, count: StreamCodec.chunkSize + 7)
        let hash = data.sha256
        enum Change: CaseIterable { case timestamp, abortAfterCheck, altered, replaced, changedAfterCheck }
        for change in Change.allCases {
            let target = folder.appendingPathComponent("out-\(change)", isDirectory: true)
            let temp: URL, file: URL
            var expected = data
            do {
                let stage = try StagedOutput(target: target, prefix: "extract", folder: true,
                                             required: UInt64(data.count), context: context)
                temp = stage.url
                file = temp.appendingPathComponent("romfs/data")
                try stage.writeFile(["romfs", "data"], expectedSize: UInt64(data.count), expectedHash: hash) {
                    try $0.write(contentsOf: data)
                }
                if change == .altered {
                    expected[expected.count - 1] ^= 1
                    let other = try regularFile(file, writable: true)
                    try other.seek(toOffset: UInt64(expected.count - 1))
                    try other.write(contentsOf: expected.suffix(1))
                    try other.synchronize()
                    try other.close()
                } else if change == .replaced {
                    // The same bytes under the same name must not justify adopting another file.
                    try fm.moveItem(at: file, to: folder.appendingPathComponent("moved"))
                    try data.write(to: file, options: .withoutOverwriting)
                }
                try fm.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
                switch change {
                case .timestamp:
                    try stage.publish()
                    XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("romfs/data")), data)
                case .abortAfterCheck:
                    XCTAssertThrowsError(try stage.publish { throw CancellationError() }) { XCTAssertTrue($0 is CancellationError) }
                case .altered, .replaced:
                    XCTAssertThrowsError(try stage.publish())
                case .changedAfterCheck:
                    expected[0] ^= 1
                    XCTAssertThrowsError(try stage.publish {
                        try expected.write(to: file)
                        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: file.path)
                    })
                }
            }
            if change != .timestamp { XCTAssertFalse(try destinationExists(target)) }
            if change == .timestamp || change == .abortAfterCheck {
                XCTAssertFalse(try destinationExists(temp))
            } else {
                XCTAssertEqual(try Data(contentsOf: file), expected)
            }
        }
    }

    func testExtractionRefreshRequiresIdenticalBytesAndIdentity() throws {
        try checkExtractionRefresh(in: root, context: smbOutputJob())
    }

    func testExtractionRefreshOnRequestedSMBFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("NUP_STUDIO_SMB_TEST_FOLDER")
        }
        let folder = URL(fileURLWithPath: path).appendingPathComponent(".nup-extract-refresh-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        // Keep another reader open over the writer's close. The server can
        // then correct the first file's mtime while the second file is copied.
        let first = Data(repeating: 65, count: 512 * 1024)
        let next = Data(repeating: 66, count: 512 * 1024)
        try write("unique/base/romfs/first.bin", first)
        try write("unique/base/romfs/next.bin", next)
        let source = root.appendingPathComponent("test.nup")
        try NUPWriter.pack(source: root.appendingPathComponent("unique"), destination: source,
                           options: .init(), context: JobContext())
        let reader = OSAllocatedUnfairLock(initialState: FileHandle?.none)
        let observed = expectation(description: "Reader held until the next file")
        let job = JobContext(network: NetworkBudget(megabytes: 1)) { fraction, _ in
            do {
                if fraction > 0.45 && fraction < 0.55 && reader.withLock({ $0 == nil }) {
                    let dirs = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                    let stage = try XCTUnwrap(dirs.first { $0.lastPathComponent.hasPrefix(".nup-extract-") })
                    let file = try regularFile(stage.appendingPathComponent("first.bin"))
                    XCTAssertEqual(try file.read(upToCount: 64), first.prefix(64))
                    reader.withLock { $0 = file }
                    Thread.sleep(forTimeInterval: 0.12)
                } else if let file = reader.withLock({ state in
                    defer { state = nil }
                    return state
                }) {
                    try file.close()
                    observed.fulfill()
                    Thread.sleep(forTimeInterval: 4.2)
                }
            } catch { XCTFail(error.localizedDescription) }
        }
        let target = folder.appendingPathComponent("part", isDirectory: true)
        try NUPArchive(url: source).extract(package: 0, subtree: "romfs", destination: target, context: job)
        wait(for: [observed], timeout: 0.1)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("first.bin")), first)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("next.bin")), next)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["part"])
        try checkExtractionRefresh(in: folder, context: JobContext())
    }

    func testShortExtractionWriteCannotBePublished() throws {
        let target = root.appendingPathComponent("result")
        let stage = try StagedOutput(target: target, prefix: "extract", folder: true, required: 2, context: smbOutputJob())
        XCTAssertThrowsError(try stage.writeFile(["file"], expectedSize: 2) { try $0.write(contentsOf: Data([1])) })
        XCTAssertThrowsError(try stage.publish())
        XCTAssertFalse(fm.fileExists(atPath: target.path))
    }

    func testExtractionPublicationRefusesRedirectedCachedParent() throws {
        let target = root.appendingPathComponent("result")
        let moved = root.appendingPathComponent("moved")
        do {
            let stage = try StagedOutput(target: target, prefix: "extract", folder: true, required: 1, context: smbOutputJob())
            try stage.writeFile(["data", "file"]) { try $0.write(contentsOf: Data([1])) }
            let folder = stage.url.appendingPathComponent("data")
            try fm.moveItem(at: folder, to: moved)
            try fm.createSymbolicLink(at: folder, withDestinationURL: moved)
            XCTAssertThrowsError(try stage.publish())
        }
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("file")), Data([1]))
    }

    func testClosedSMBWriterPreservesOwnershipAndCancellationChecks() throws {
        let job = smbOutputJob()
        let target = root.appendingPathComponent("copy.nup")
        let original = Data([31, 41, 59])
        let replacement = Data([26, 53, 58])
        let exchanged: URL
        do {
            let stage = try StagedOutput(target: target, prefix: "copy", required: 3, context: job)
            try stage.handle.write(contentsOf: original)
            try stage.finishWriting()
            XCTAssertThrowsError(try stage.handle.offset())
            exchanged = stage.url
            XCTAssertEqual(try Data(contentsOf: exchanged), original)
            try replacement.write(to: exchanged, options: .atomic)
            XCTAssertThrowsError(try stage.validate())
            XCTAssertThrowsError(try stage.publish())
        }
        XCTAssertEqual(try Data(contentsOf: exchanged), replacement)
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        let cancelled: URL
        do {
            let stage = try StagedOutput(target: target, prefix: "draft", required: 3, context: job)
            try stage.handle.write(contentsOf: original)
            try stage.finishWriting()
            cancelled = stage.url
            job.cancel()
            XCTAssertThrowsError(try stage.publish()) { XCTAssertTrue($0 is CancellationError) }
        }
        XCTAssertFalse(fm.fileExists(atPath: cancelled.path))
        XCTAssertFalse(fm.fileExists(atPath: target.path))
    }

    func testReplacedStagingPathIsNeitherPublishedNorDeleted() throws {
        let target = root.appendingPathComponent("target")
        let staging: URL
        do {
            let stage = try StagedOutput(target: target, prefix: "export", required: 1, context: smbOutputJob())
            staging = stage.url
            try stage.handle.write(contentsOf: Data([1]))
            try fm.removeItem(at: staging)
            try Data([9]).write(to: staging)
            XCTAssertThrowsError(try stage.publish())
        }
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertEqual(try Data(contentsOf: staging), Data([9]))
    }
}

extension NUPCoreTests {
    private func selectedExport(in folder: URL) throws {
        try write("dump/base/romfs/Extra/Part/a.txt", Data("alpha".utf8))
        try write("dump/base/romfs/Extra/b.txt", Data("beta".utf8))
        try write("dump/base/romfs/Skip/Part/a.txt", Data("other".utf8))
        let archive = try packed(options: PackOptions(codec: .lz4b)).readOnlySnapshot()
        let branch = try XCTUnwrap(archive.directories.firstIndex { $0.name == "Extra" })
        let nested = archive.directories.count + (try XCTUnwrap(archive.files.firstIndex { $0.name == "b.txt" }))
        let single = archive.directories.count + (try XCTUnwrap(archive.files.firstIndex { $0.name == "main" }))
        let empty = archive.directories.count + (try XCTUnwrap(archive.files.firstIndex { $0.name == "empty" }))
        let target = folder.appendingPathComponent("selected", isDirectory: true)
        let selection: Set<Int> = [branch, nested, single, empty]
        let context = JobContext(capacity: .init { _ in 105 })
        try archive.extract(package: 0, selection: selection, destination: target, context: context)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("romfs/Extra/Part/a.txt")), Data("alpha".utf8))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("romfs/Extra/b.txt")), Data("beta".utf8))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("exefs/main")).count, 96)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("romfs/empty")), Data())
        XCTAssertFalse(fm.fileExists(atPath: target.appendingPathComponent("exefs/main.npdm").path))
        XCTAssertFalse(fm.fileExists(atPath: target.appendingPathComponent("romfs/Skip").path))
        XCTAssertFalse(fm.fileExists(atPath: target.appendingPathComponent("romfs/large.bin").path))
        XCTAssertThrowsError(try archive.extract(package: 0, selection: selection, destination: target, context: context))
        let insufficient = folder.appendingPathComponent("too-small")
        XCTAssertThrowsError(try archive.extract(package: 0, selection: selection, destination: insufficient,
                                                  context: JobContext(capacity: .init { _ in 104 })))
        XCTAssertFalse(fm.fileExists(atPath: insufficient.path))
        for invalid: Set<Int> in [[], [-1], [Int.max], [archive.packages[0].root], [single, archive.packages[1].root]] {
            XCTAssertThrowsError(try archive.extract(package: 0, selection: invalid, destination: insufficient,
                                                     context: JobContext()))
            XCTAssertFalse(fm.fileExists(atPath: insufficient.path))
        }
    }

    func testSelectedExtractionKeepsPathsDeduplicatesBranchesAndBudgetsOnlySelectedBytes() throws {
        try selectedExport(in: root)
    }

    func testSelectedExtractionOnRequestedSMBFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("Set NUP_STUDIO_SMB_TEST_FOLDER for selective extraction.")
        }
        let folder = URL(fileURLWithPath: path).appendingPathComponent(".nup-selected-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        try selectedExport(in: folder)
    }

    func testSelectedExtractionChecksOnlyChosenPayloadAndCleansUpOnHashFailure() throws {
        let original = try packed()
        let bad = try XCTUnwrap(original.files.firstIndex { $0.name == "raw.bin" })
        let good = try XCTUnwrap(original.files.firstIndex { $0.name == "日本語.txt" })
        var bytes = try Data(contentsOf: original.url)
        bytes[Int(original.files[bad].offset)] ^= 0x80
        try bytes.write(to: original.url)
        let archive = try NUPArchive(url: original.url)
        let target = root.appendingPathComponent("only")
        try archive.extract(package: 0, selection: [archive.directories.count + good], destination: target, context: JobContext())
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("romfs/日本語.txt")), Data("Grüße 🌍".utf8))
        let failed = root.appendingPathComponent("damaged")
        XCTAssertThrowsError(try archive.extract(package: 0, selection: [archive.directories.count + bad],
                                                destination: failed, context: JobContext()))
        XCTAssertFalse(fm.fileExists(atPath: failed.path))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".nup-extract-") })
    }
}
