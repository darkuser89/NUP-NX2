import XCTest
@testable import NUPStudio

extension NUPCoreTests {
    private var recovery: OutputRecovery {
        OutputRecovery(directory: root.appendingPathComponent("local-tickets", isDirectory: true))
    }

    /// Releasing the descriptors without calling close() models a process exit
    /// before the normal cancellation or commit path runs.
    private func interruptOutput(_ target: URL, mode: ConversionPublication = .direct) throws {
        let writer = try NUPOutput(target: target, publication: mode, recovery: recovery)
        try writer.reservePrefix(256)
        try writer.output.write(contentsOf: Data(repeating: 42, count: 4096))
        try writer.output.synchronize()
    }

    @MainActor func testManualFolderDefersCleanupUntilConfirmedAndCancellationDoesNotClaimSuccess() async throws {
        let suite = "OutputRetry-\(UUID())", preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let path = root.resolvingSymlinksInPath().path
        preferences.set([path], forKey: "libraryFolderPaths")
        preferences.set([path], forKey: "libraryManualFolders.v1")
        let store = WorkspaceStore(defaults: preferences)
        let target = root.appendingPathComponent("interrupted.nup")
        try interruptOutput(target)
        await store.recoverIncompleteOutputs(using: recovery)
        XCTAssertTrue(store.cleanupPending)
        XCTAssertTrue(fm.fileExists(atPath: target.path))
        await store.recoverIncompleteOutputs(using: recovery, includeManual: true)
        XCTAssertFalse(store.cleanupPending)
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        store.perform(.verbatim("Cancel")) { _ in throw CancellationError() }
        try await waitForWorkspaceJob(store)
        XCTAssertEqual(store.outcome, .cancelled)
        XCTAssertEqual(store.status.text(in: .de), "Abgebrochen")
    }

    func testOutputRecoverySkipsActiveWriterAndNormalCancellationClearsTicket() throws {
        let target = root.appendingPathComponent("active.nup")
        let writer = try NUPOutput(target: target, publication: .direct, recovery: recovery)
        try writer.reservePrefix(256)
        XCTAssertTrue(recovery.recover().isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: target.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: recovery.directory.path).count, 1)
        writer.close()
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: recovery.directory.path).isEmpty)
    }

    func testOutputRecoveryRemovesOnlyRecordedDirectAndStagedFilesOnce() throws {
        let original = try write("source.nup", Data(repeating: 99, count: 300))
        let target = root.appendingPathComponent("target.nup")
        try interruptOutput(target)
        try interruptOutput(root.appendingPathComponent("local.nup"), mode: .staged)
        let unrelated = try write("unrelated.nup", Data(contentsOf: target))
        let old = try write(".nup-convert-\(UUID()).partial")
        let recovered = OutputRecovery(directory: recovery.directory).recover()
        XCTAssertEqual(recovered.count, 2)
        XCTAssertEqual(recovered.filter { $0.pathExtension == "partial" }.count, 1)
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertTrue(recovered.allSatisfy { !fm.fileExists(atPath: $0.path) })
        XCTAssertTrue(recovery.recover().isEmpty)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: recovery.directory.path).isEmpty)
        for file in [original, unrelated, old] { XCTAssertTrue(fm.fileExists(atPath: file.path)) }
    }

    func testOutputRecoveryRetriesAfterDisconnectAndLockContention() throws {
        let share = root.appendingPathComponent("share", isDirectory: true)
        let offline = root.appendingPathComponent("offline", isDirectory: true)
        try fm.createDirectory(at: share, withIntermediateDirectories: false)
        let target = share.appendingPathComponent("job.nup")
        let writer = try NUPOutput(target: target, publication: .direct, recovery: recovery)
        try writer.reservePrefix(256)
        try fm.moveItem(at: share, to: offline)
        writer.close()
        XCTAssertTrue(recovery.recover().isEmpty)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: recovery.directory.path).count, 1)
        try fm.moveItem(at: offline, to: share)
        let reader = try regularFile(target)
        try MetadataTransaction.lock(reader)
        XCTAssertTrue(recovery.recover().isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: target.path))
        try reader.close()
        XCTAssertEqual(recovery.recover().map(\.lastPathComponent), ["job.nup"])
        XCTAssertFalse(fm.fileExists(atPath: target.path))
    }

    func testOutputRecoveryProtectsCompletedReplacedAndLinkedFiles() throws {
        let complete = try packed()
        let valid = root.appendingPathComponent("complete.nup")
        let replaced = root.appendingPathComponent("other.nup")
        let link = root.appendingPathComponent("link.nup")
        let hardLink = root.appendingPathComponent("hard.nup")
        for target in [valid, replaced, link, hardLink] { try interruptOutput(target) }
        // A crash can leave a stale ticket after a successful header write.
        let data = try Data(contentsOf: complete.url)
        try data.write(to: valid)
        let different = Data(repeating: 7, count: 4352)
        try different.write(to: replaced, options: .atomic)
        let moved = root.appendingPathComponent("moved.nup")
        try fm.moveItem(at: link, to: moved)
        try fm.createSymbolicLink(at: link, withDestinationURL: moved)
        try fm.linkItem(at: hardLink, to: root.appendingPathComponent("alias.nup"))
        XCTAssertTrue(recovery.recover().isEmpty)
        XCTAssertEqual(try Data(contentsOf: valid), data)
        XCTAssertEqual(try Data(contentsOf: replaced), different)
        XCTAssertTrue(fm.fileExists(atPath: link.path))
        XCTAssertTrue(fm.fileExists(atPath: hardLink.path))
        try complete.revision.requireCurrent(at: complete.url)
    }

    func testOutputRecoveryDoesNotFollowReplacedParentDirectory() throws {
        let folder = root.appendingPathComponent("folder", isDirectory: true)
        let moved = root.appendingPathComponent("moved", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try interruptOutput(folder.appendingPathComponent("protected.nup"))
        try fm.moveItem(at: folder, to: moved)
        try fm.createSymbolicLink(at: folder, withDestinationURL: moved)
        XCTAssertTrue(recovery.recover().isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: moved.appendingPathComponent("protected.nup").path))
    }

    @MainActor func testOutputRecoveryLogsCleanupAndRefreshesVisibleLibrary() async throws {
        let suite = "OutputRecovery-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults)
        let folder = root.appendingPathComponent("library")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try interruptOutput(folder.appendingPathComponent("stale.nup"))
        store.library = try LibraryScanner.scan(folder)
        XCTAssertEqual(store.library?.entries.count, 1)
        await store.recoverIncompleteOutputs(using: recovery)
        XCTAssertEqual(store.library?.entries.count, 0)
        XCTAssertEqual(store.activity.first?.text(in: .de), "Unvollständige Ausgaben entfernt: 1")
    }

    func testOutputRecoveryOnRequestedSMBFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("Set NUP_STUDIO_SMB_TEST_FOLDER to test cleanup on a network volume.")
        }
        let folder = URL(fileURLWithPath: path).appendingPathComponent(".nup-cleanup-test-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let target = folder.appendingPathComponent("unfinished.nup")
        try interruptOutput(target)
        let original = folder.appendingPathComponent("original.nup")
        let data = Data(repeating: 42, count: 512)
        try data.write(to: original, options: .withoutOverwriting)
        XCTAssertEqual(recovery.recover().map(\.lastPathComponent), ["unfinished.nup"])
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertEqual(try Data(contentsOf: original), data)
    }
}

extension NUPCoreTests {
    /// A staged writer can exit after the final header replaced the marker but
    /// before the exclusive rename. Leave exactly the files a crash would.
    private func interruptedSealedOutput(_ source: NUPArchive) throws -> URL {
        let target = root.appendingPathComponent("published-\(UUID()).nup")
        let writer = try NUPOutput(target: target, publication: .staged, recovery: recovery)
        try writer.output.write(contentsOf: Data(contentsOf: source.url).dropFirst(128))
        let preview = try writer.preview(header: source.header, toc: source.toc, context: JobContext())
        XCTAssertEqual(try Data(contentsOf: preview.url), try Data(contentsOf: source.url))
        return preview.url
    }

    func testRecoveryAfterSealingBeforeRenameProtectsReplacements() throws {
        let source = try packed()
        let abandoned = try interruptedSealedOutput(source)
        let replaced = try interruptedSealedOutput(source)
        let original = try Data(contentsOf: source.url)
        try original.write(to: replaced, options: .atomic)
        XCTAssertEqual(recovery.recover().map(\.lastPathComponent), [abandoned.lastPathComponent])
        XCTAssertFalse(fm.fileExists(atPath: abandoned.path))
        XCTAssertEqual(try Data(contentsOf: replaced), original)
        XCTAssertTrue(recovery.recover().isEmpty)
        try source.revision.requireCurrent(at: source.url)
    }

    func testFinalPauseCannotHideSameSizeChangeToVerifiedOutput() throws {
        let source = try packed(options: .init(codec: .raw))
        let bytes = try Data(contentsOf: source.url)
        let offset = try XCTUnwrap(source.files.first(where: { $0.size > 0 })).offset
        for mode in [ConversionPublication.staged, .direct] {
            let target = root.appendingPathComponent("pause-\(UUID()).nup")
            let writer = try NUPOutput(target: target, publication: mode, recovery: recovery)
            defer { writer.close() }
            try writer.output.write(contentsOf: bytes.dropFirst(128))
            let job = JobContext()
            let result = try writer.preview(header: source.header, toc: source.toc, context: job)
            for file in result.files { try StreamCodec.consume(file, input: writer.output, context: job) }
            job.setPaused(true)
            let path = result.url
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
                defer { job.setPaused(false) }
                do {
                    let other = try regularFile(path, writable: true)
                    defer { try? other.close() }
                    try other.seek(toOffset: offset)
                    try other.write(contentsOf: Data([bytes[Int(offset)] ^ 1]))
                    try other.synchronize()
                    XCTAssertNotEqual(try FileRevision(handle: other), result.revision)
                } catch { XCTFail(error.localizedDescription) }
            }
            XCTAssertThrowsError(try writer.publish(result, context: job))
            XCTAssertNil(try? NUPArchive(url: target, recoverPendingMetadata: false))
            try source.revision.requireCurrent(at: source.url)
        }
    }
}

extension NUPCoreTests {
    func testRecoveryOfInterruptedHeaderOnlyRemovesMatchingStagedFiles() throws {
        let source = try packed()
        var expected = Set<String>()
        for cut in [1, 8, 30, 67, 127, -1, -2] {
            let id = UUID()
            let file = root.appendingPathComponent(".nup-convert-\(id.uuidString).partial")
            let ticket = try recovery.begin(file, id: id)
            try ticket.marker.write(to: file)
            let output = try FileHandle(forWritingTo: file)
            try ticket.prepareStagedSeal(output: output, header: source.header)
            try output.write(contentsOf: source.header.prefix(max(cut, 8)))
            if cut == -1 { try output.write(contentsOf: Data(repeating: 0xff, count: 4)) }
            try output.close()
            ticket.finish(resolved: false)
            if cut == -2 { try Data(contentsOf: file).write(to: file, options: .atomic) }
            if cut > 0 { expected.insert(file.lastPathComponent) }
        }
        XCTAssertEqual(Set(recovery.recover().map(\.lastPathComponent)), expected)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".partial") }.count, 2)
        XCTAssertTrue(recovery.recover().isEmpty)
    }
}

extension NUPCoreTests {
    func testDisconnectAfterPublicationOnlyRetriesReopeningVerifiedOutput() throws {
        let source = try packed()
        let bytes = try Data(contentsOf: source.url)
        for replace in [false, true] {
            let target = root.appendingPathComponent("reopen-\(replace).nup")
            var writes = 0, reads = 0
            let job = JobContext()
            func run() throws -> NUPArchive {
                try TransferRetry.run(source: source.url, target: target, context: job, delays: [0]) { _ in
                    writes += 1
                    let writer = try NUPOutput(target: target, publication: .direct, recovery: recovery)
                    defer { writer.close() }
                    try writer.output.write(contentsOf: bytes.dropFirst(128))
                    let result = try writer.preview(header: source.header, toc: source.toc, context: job)
                    return try writer.publish(result, context: job, delays: [0]) { url in
                        reads += 1
                        if reads == 1 {
                            if replace { try bytes.write(to: url, options: .atomic) }
                            throw POSIXError(.ENOTCONN)
                        }
                        return try regularFile(url)
                    }
                }
            }
            if replace {
                XCTAssertThrowsError(try run())
            } else {
                let result = try run()
                XCTAssertEqual(result.header, source.header)
                try result.verify(deep: true, context: job)
            }
            XCTAssertEqual(writes, 1)
            XCTAssertEqual(reads, 2)
            XCTAssertEqual(try Data(contentsOf: target), bytes)
            try source.revision.requireCurrent(at: source.url)
        }
    }
}
