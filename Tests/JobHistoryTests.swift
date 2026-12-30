import XCTest
import SwiftUI
@testable import NUPStudio

extension NUPCoreTests {
    private var historyDB: StudioHistory { StudioHistory(file: root.appendingPathComponent("history.sqlite")) }
    private var queueDB: BatchJournal { BatchJournal(file: root.appendingPathComponent("jobs.plist")) }

    private func jobs(_ count: Int) throws -> [ConversionTask] {
        try write("tiny/romfs/content", Data(repeating: 32, count: 200_000))
        for i in 0..<count {
            try NUPWriter.pack(source: root.appendingPathComponent("tiny"),
                               destination: root.appendingPathComponent("task\(i).nup"),
                               options: .init(codec: .raw), context: JobContext())
        }
        return try LibraryScanner.scan(root).entries.map { entry in
            let source = ConversionSource(entry)
            return ConversionTask(source: source, destination: source.destination(options: .init()))
        }
    }

    func testHistoryJobsReorderHoldSkipAndPreserveOriginals() throws {
        let tasks = try jobs(4), live = LiveBatch(), db = historyDB
        let once = DispatchSemaphore(value: 1)
        defer { once.signal() }
        let context = JobContext(meter: TransferMeter(), history: db) { _, _ in
            guard once.wait(timeout: .now()) == .success else { return }
            do {
                try live.change(tasks[3].source.id, action: .up)
                try live.change(tasks[1].source.id, action: .skip)
                try live.change(tasks[0].source.id, action: .hold)
            } catch { XCTFail(error.localizedDescription) }
        }
        let result = try queueDB.run(tasks, options: .init(), deleteOriginals: false, live: live, context: context)
        XCTAssertEqual(result.items.map(\.id), [0, 1, 3, 2].map { tasks[$0].source.id })
        XCTAssertEqual(result.items.first?.decision, .hold)
        XCTAssertEqual(result.items[1].decision, .skip)
        XCTAssertFalse(result.cancelled)
        XCTAssertFalse(BatchFinish.completed(result, sources: tasks.map(\.source.id)))
        XCTAssertEqual(result.errorCount, 0)
        XCTAssertEqual(result.skippedCount, 2)
        let paused = try XCTUnwrap(queueDB.load())
        XCTAssertEqual(paused.items.map(\.source), [tasks[0].source.id])
        XCTAssertTrue(paused.runnable.isEmpty)
        for task in tasks { try task.source.validate() }
        for task in tasks.suffix(2) { try NUPArchive(url: task.destination).verify(deep: true, context: JobContext()) }
        let history = try db.events()
        XCTAssertEqual(history.count, 4)
        XCTAssertEqual(history.first?.kind, .conversion)
        XCTAssertTrue(history.allSatisfy { $0.seconds != nil })
        XCTAssertGreaterThan(history.first?.rate ?? 0, 0)
    }

    func testHistoryJobsActiveSkipAndCancelAreDifferent() throws {
        let tasks = try jobs(2), live = LiveBatch()
        let once = DispatchSemaphore(value: 1)
        defer { once.signal() }
        let job = JobContext { _, _ in
            guard once.wait(timeout: .now()) == .success else { return }
            do { try live.change(tasks[0].source.id, action: .skip) }
            catch { XCTFail(error.localizedDescription) }
        }
        let report = try queueDB.run(tasks, options: .init(), deleteOriginals: true, live: live, context: job)
        XCTAssertFalse(report.cancelled)
        XCTAssertEqual(report.items.first?.decision, .skip)
        XCTAssertEqual(report.deleted, [tasks[1].source.id])
        try tasks[0].source.validate()
        XCTAssertFalse(fm.fileExists(atPath: tasks[0].destination.path))
        XCTAssertNil(queueDB.load())
    }

    func testLateSkipAtEndOfVerificationLeavesNoReceiptOrRunnableJob() throws {
        let tasks = try jobs(2)
        for (task, mode) in zip(tasks, [ConversionPublication.staged, .direct]) {
            let live = LiveBatch()
            let job = JobContext { fraction, _ in
                guard fraction >= 1 else { return }
                do { try live.change(task.source.id, action: .skip) }
                catch { XCTFail(error.localizedDescription) }
            }
            let report = try queueDB.run([task], options: .init(), deleteOriginals: false,
                                         publication: mode, live: live, context: job)
            XCTAssertEqual(report.items.first?.decision, .skip)
            XCTAssertFalse(report.cancelled)
            XCTAssertFalse(fm.fileExists(atPath: task.destination.path))
            XCTAssertNil(queueDB.load())
            try task.source.validate()
        }
    }

    func testSkipAndReceiptAreMutuallyExclusiveAtPublication() throws {
        let tasks = try jobs(2)
        for (index, task) in tasks.enumerated() {
            let live = LiveBatch()
            _ = try live.begin([task], options: .init(), resuming: nil, journal: queueDB)
            let report = BatchConversion.run([task], options: .init(), recordOutput: { url, receipt in
                if index == 0 { try live.change(url, action: .skip) }
                try live.update(url, output: receipt)
                if index == 1 {
                    try live.change(url, action: .skip)
                    XCTAssertNil(live.decision(url))
                    XCTAssertNotNil(self.queueDB.load()?.items.first?.pendingOutput)
                }
            }, control: live, context: JobContext()) { try live.update($0, output: nil) }
            XCTAssertEqual(report.errorCount, 0)
            XCTAssertEqual(report.items.first?.decision, index == 0 ? .skip : nil)
            XCTAssertEqual(fm.fileExists(atPath: task.destination.path), index == 1)
            XCTAssertNil(queueDB.load())
            try task.source.validate()
        }
    }

    func testHistoryJobsOutageContinuesAndRetainsFailedSource() throws {
        let tasks = try jobs(2), live = LiveBatch()
        _ = try live.begin(tasks, options: .init(), resuming: nil, journal: queueDB)
        let result = BatchConversion.run(tasks, options: .init(), recordOutput: { url, receipt in
            if url == tasks[0].source.id { throw TransferRetry.Unavailable(error: POSIXError(.ENETDOWN)) }
            try live.update(url, output: receipt)
        }, control: live, context: JobContext()) { try live.update($0, output: nil) }
        XCTAssertTrue(result.stoppedForNetwork)
        XCTAssertEqual(result.errorCount, 1)
        XCTAssertEqual(result.items.count, 2)
        XCTAssertEqual(result.items.last?.output?.lastPathComponent, tasks[1].destination.lastPathComponent)
        XCTAssertEqual(queueDB.load()?.items.first?.failed, true)
        XCTAssertEqual(queueDB.load()?.items.count, 1)
        for task in tasks { try task.source.validate() }
        try NUPArchive(url: tasks[1].destination).verify(deep: true, context: JobContext())
    }

    func testHistoryJobsJournalCompatibilityAndReceiptProtection() throws {
        let tasks = try jobs(3)
        var plan = SavedBatch(tasks: tasks, options: .init())
        try queueDB.save(plan)
        XCTAssertNil(queueDB.load()?.scheduledAt)
        let output = try NUPArchive(url: tasks[0].source.id)
        plan.items[0].pendingOutput = PendingOutput(output)
        plan.change(tasks[0].source.id, action: .skip)
        plan.change(tasks[1].source.id, action: .hold)
        plan.change(tasks[2].source.id, action: .up)
        plan.scheduledAt = Date(timeIntervalSince1970: 2_000_000_000)
        try queueDB.save(plan)
        var restored = try XCTUnwrap(queueDB.load())
        XCTAssertEqual(restored.items.count, 3)
        XCTAssertNotNil(restored.items.first?.pendingOutput)
        XCTAssertEqual(restored.runnable.map(\.source), [tasks[0].source.id, tasks[2].source.id])
        XCTAssertEqual(restored.scheduledAt, plan.scheduledAt)
        restored.change(tasks[1].source.id, action: .hold)
        XCTAssertEqual(restored.runnable.count, 3)
    }

    @MainActor func testHistoryJobsScheduledStartAndRetrySubsetAfterRestart() async throws {
        let tasks = try jobs(3), db = historyDB
        let suite = "JobHistory-\(UUID())"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        var plan = SavedBatch(tasks: tasks, options: .init())
        plan.items[0].failed = true
        plan.items[2].held = true
        try queueDB.save(plan)
        let first = WorkspaceStore(defaults: settings, batchJournal: queueDB, history: db)
        first.runSaved(failedOnly: true)
        try await waitForWorkspaceJob(first)
        XCTAssertEqual(first.batchReport?.errorCount, 0)
        XCTAssertEqual(queueDB.load()?.items.map(\.source), tasks.dropFirst().map(\.source.id))
        XCTAssertFalse(fm.fileExists(atPath: tasks[1].destination.path))
        first.showingConversion = false
        let start = Date().addingTimeInterval(300)
        first.schedule(start)
        let second = WorkspaceStore(defaults: settings, batchJournal: queueDB, history: db)
        second.startDueBatch(now: start.addingTimeInterval(-5))
        XCTAssertFalse(second.busy)
        second.showingJobs = true
        second.startDueBatch(now: start.addingTimeInterval(1))
        XCTAssertFalse(second.busy)
        second.showingJobs = false
        second.startDueBatch(now: start.addingTimeInterval(1))
        XCTAssertTrue(second.busy)
        try await waitForWorkspaceJob(second)
        XCTAssertNil(queueDB.load()?.scheduledAt)
        XCTAssertEqual(queueDB.load()?.items.map(\.source), [tasks[2].source.id])
        XCTAssertEqual(queueDB.load()?.items.first?.held, true)
        XCTAssertEqual(try db.events().filter { $0.kind == .job }.count, 2)
        XCTAssertFalse(fm.fileExists(atPath: tasks[2].destination.path))
        for task in tasks { try task.source.validate() }
    }

    func testHistoryJobsMetadataRoundTripAndPreviousCover() throws {
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQCmr4DwADogH8SmkI7gAAAABJRU5ErkJggg=="))
        var options = PackOptions()
        options.icon = png
        options.name = "Old title"
        let archive = try packed(options: options), db = historyDB
        var first = archive.packages[0].metadata, second = archive.packages[1].metadata
        first.removeValue(forKey: 3)
        first[5] = Data("First new title".utf8)
        second[5] = Data("Second new title".utf8)
        let updated = try archive.applyEdits(.init(metadata: [0: first, 1: second]), context: JobContext(history: db))
        let event = try XCTUnwrap(try historyDB.events().first)
        XCTAssertEqual(event.kind, .cover)
        XCTAssertTrue(event.restorable)
        XCTAssertNotNil(db.previousCover(event))
        let restored = try db.restore(event, current: updated, context: JobContext(history: db))
        XCTAssertEqual(restored.packages.map(\.metadata), archive.packages.map(\.metadata))
        XCTAssertEqual(restored.files.map(\.hash), archive.files.map(\.hash))
        try restored.verify(deep: true, context: JobContext())
        XCTAssertThrowsError(try db.restore(event, current: restored, context: JobContext()))
        XCTAssertEqual(try db.events().map(\.kind), [.restored, .cover])
        XCTAssertEqual(try db.events().map(\.restorable), [true, false])
    }

    func testHistoryJobsRejectsStaleCoverAndIgnoresStaging() throws {
        let archive = try packed(), db = historyDB, context = JobContext(history: historyDB)
        var values = archive.packages[0].metadata
        values[5] = Data("First".utf8)
        let request = ArchiveEditRequest(metadata: [0: values])
        _ = try archive.saveEditsAs(request, destination: root.appendingPathComponent("copy.nup"), context: context)
        XCTAssertTrue(try db.events().isEmpty)
        let updated = try archive.applyEdits(request, context: context)
        let event = try XCTUnwrap(try db.events().first)
        values[5] = Data("Other".utf8)
        let external = try updated.applyEdits(.init(metadata: [0: values]))
        let data = try Data(contentsOf: external.url)
        XCTAssertThrowsError(try db.restore(event, current: updated, context: context))
        XCTAssertThrowsError(try db.restore(event, current: external, context: context))
        XCTAssertEqual(try Data(contentsOf: external.url), data)
        XCTAssertEqual(try db.events().count, 1)
    }

    func testHistoryJobsVerificationRepairAndLimits() throws {
        let task = try XCTUnwrap(try jobs(1).first)
        let url = task.source.id, db = historyDB, context = JobContext(history: historyDB)
        _ = try ArchiveInspection.inspect(url, deep: false, context: context)
        XCTAssertTrue(try db.events().isEmpty)
        var data = try Data(contentsOf: url)
        data[80] ^= 1
        try data.write(to: url)
        let problem = try ArchiveDiagnosis.inspectUUID(url)
        let fixed = try ArchiveRepair.apply(problem, context: context)
        XCTAssertEqual(try db.events().first?.detail, "UUID")
        XCTAssertEqual(try db.events().first?.restorable, false)
        _ = try ArchiveInspection.inspect(url, deep: true, context: context)
        XCTAssertEqual(try db.events().first?.kind, .verified)
        var limited = db
        limited.limit = 2
        limited.budget = 1
        var fields = fixed.packages[0].metadata
        fields[5] = Data("Budget".utf8)
        _ = try fixed.applyEdits(.init(metadata: [0: fields]), context: JobContext(history: limited))
        XCTAssertEqual(try db.events().count, 2)
        XCTAssertEqual(try db.events().first?.restorable, false)
        try limited.clear()
        XCTAssertTrue(try db.events().isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: url.path))
    }

    @MainActor func testHistoryJobsRestoreProtectsDraftAndReadOnlyMode() async throws {
        let suite = "HistoryRestore-\(UUID())"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        let db = historyDB, archive = try packed()
        var values = archive.packages[0].metadata
        values[5] = Data("Modified".utf8)
        let current = try archive.applyEdits(.init(metadata: [0: values]), context: JobContext(history: db))
        let event = try XCTUnwrap(try db.events().first)
        let store = WorkspaceStore(defaults: settings, batchJournal: queueDB, history: db)
        store.archive = current
        store.editDraft = ArchiveEditDraft(archive: current)
        settings.set(ArchiveOpenMode.readOnly.rawValue, forKey: ArchiveOpenMode.key)
        XCTAssertFalse(store.canRestore(event))
        settings.set(ArchiveOpenMode.ask.rawValue, forKey: ArchiveOpenMode.key)
        store.editDraft?.packages[0].name = "Unsaved"
        store.restoreHistory(event)
        XCTAssertFalse(store.busy)
        XCTAssertTrue(store.hasPendingEdits)
        store.discardEdits()
        store.restoreHistory(event)
        try await waitForWorkspaceJob(store)
        XCTAssertEqual(store.archive?.packages[0].metadata, archive.packages[0].metadata)
        XCTAssertNil(store.jobNotice)
    }

    func testHistoryJobsLiveAppendControlsRespectDeletionBoundary() throws {
        let tasks = try jobs(4), live = LiveBatch()
        let once = DispatchSemaphore(value: 1)
        defer { once.signal() }
        let job = JobContext { _, _ in
            guard once.wait(timeout: .now()) == .success else { return }
            do {
                try live.append(Array(tasks.dropFirst()), options: .init())
                try live.change(tasks[1].source.id, action: .up)
                try live.change(tasks[3].source.id, action: .up)
                try live.change(tasks[1].source.id, action: .hold)
                XCTAssertEqual(live.state().order, [0, 1, 3, 2].map { tasks[$0].source.id })
            } catch { XCTFail(error.localizedDescription) }
        }
        let report = try queueDB.run([tasks[0]], options: .init(), deleteOriginals: true, live: live, context: job)
        XCTAssertEqual(report.items.map(\.id), [0, 1, 3, 2].map { tasks[$0].source.id })
        XCTAssertEqual(report.deleted, [tasks[0].source.id])
        XCTAssertEqual(queueDB.load()?.items.first?.held, true)
        for task in tasks.dropFirst() { try task.source.validate() }
    }

    func testHistoryJobsNetworkDeferralDoesNotBlockLocalQueue() throws {
        let tasks = try jobs(2), live = LiveBatch()
        let fake = URL(fileURLWithPath: "/Volumes/NUP-Test-Unmounted-\(UUID())/a.nup", isDirectory: false)
        live.unavailable(.init(source: tasks[0].source, destination: fake))
        XCTAssertTrue(live.deferred(.init(source: tasks[1].source,
            destination: fake.deletingLastPathComponent().appendingPathComponent("b.nup", isDirectory: false))))
        XCTAssertFalse(live.deferred(tasks[1]))
    }

    func testNetworkOutageDefersOnlyTheIdentifiedShare() throws {
        let local = try XCTUnwrap(try jobs(1).first)
        let a = URL(fileURLWithPath: "/Volumes/NUP-A-\(UUID())/source.nup", isDirectory: false)
        let b = URL(fileURLWithPath: "/Volumes/NUP-B-\(UUID())/target.nup", isDirectory: false)
        let source = ConversionSource(LibraryEntry(url: a, relativePath: a.lastPathComponent,
                                                 size: 3, modified: nil, searchKey: "a"))
        let both = ConversionTask(source: source, destination: b)
        let onlyA = ConversionTask(source: source, destination: local.destination)
        let onlyB = ConversionTask(source: local.source, destination: b)
        let ambiguous = LiveBatch()
        ambiguous.unavailable(both)
        XCTAssertFalse(ambiguous.deferred(onlyB))
        for failed in [a, b] {
            let live = LiveBatch()
            XCTAssertThrowsError(try TransferRetry.run(source: a, target: b, context: JobContext(), delays: []) { _ in
                try TransferRetry.at(failed) { throw POSIXError(.ENETDOWN) }
            } as Void) { error in
                let path = (error as? TransferRetry.Unavailable)?.failedPath
                XCTAssertEqual(path, failed)
                live.unavailable(both, failedPath: path)
            }
            XCTAssertEqual(live.deferred(onlyA), failed == a)
            XCTAssertEqual(live.deferred(onlyB), failed == b)
            XCTAssertFalse(live.deferred(local))
        }
    }

    func testHistoryJobsMissingLogCannotFailCommittedEditOrFollowLink() throws {
        let archive = try packed(), db = historyDB
        let marker = Data("keep me".utf8)
        let target = try write("target", marker)
        try fm.createSymbolicLink(at: db.file, withDestinationURL: target)
        var fields = archive.packages[0].metadata
        fields[5] = Data("New title".utf8)
        let result = try archive.applyEdits(.init(metadata: [0: fields]), context: JobContext(history: db))
        XCTAssertEqual(result.packages[0].metadata, fields)
        XCTAssertThrowsError(try db.events())
        XCTAssertEqual(try Data(contentsOf: target), marker)
    }

    @MainActor func testHistoryJobsLibraryRestoreKeepsDifferentEditorOpen() async throws {
        let tasks = try jobs(2), db = historyDB
        let settings = try XCTUnwrap(UserDefaults(suiteName: "HistoryLibrary-\(UUID())"))
        let store = WorkspaceStore(defaults: settings, batchJournal: queueDB, libraryCacheURL: root.appendingPathComponent("cache.db"),
                                   history: db)
        let other = try NUPArchive(url: tasks[0].source.id)
        store.archive = other
        store.editDraft = ArchiveEditDraft(archive: other)
        let source = try NUPArchive(url: tasks[1].source.id)
        var fields = source.packages[0].metadata
        fields[5] = Data("New title".utf8)
        _ = try source.applyEdits(.init(metadata: [0: fields]), context: JobContext(history: db))
        store.library = try LibraryScanner.scan(root)
        let event = try XCTUnwrap(try db.events().first)
        store.restoreHistory(event)
        try await waitForWorkspaceJob(store)
        XCTAssertNil(store.jobNotice)
        XCTAssertEqual(store.archive?.snapshotID, other.snapshotID)
        XCTAssertEqual(try NUPArchive(url: source.url).packages[0].metadata, source.packages[0].metadata)
    }

    @MainActor func testHistoryJobsViewsAndDraftBlockSchedule() throws {
        let tasks = try jobs(2), settings = try XCTUnwrap(UserDefaults(suiteName: "HistoryView-\(UUID())"))
        let store = WorkspaceStore(defaults: settings, batchJournal: queueDB, history: historyDB)
        var plan = SavedBatch(tasks: tasks, options: .init())
        plan.items[0].failed = true
        plan.items[1].held = true
        store.pendingBatch = plan
        store.schedule(Date(timeIntervalSinceNow: -1))
        let current = try NUPArchive(url: tasks[0].source.id)
        store.archive = current
        store.editDraft = ArchiveEditDraft(archive: current)
        store.editDraft?.packages[0].name = "Keep this draft"
        store.startDueBatch()
        XCTAssertFalse(store.busy)
        XCTAssertNotNil(queueDB.load()?.scheduledAt)
        for locale in [AppLanguage.de, .en, .ro] {
            let view = JobHistoryView(store: store).defaultAppStorage(settings).environment(\.appLanguage, locale)
            let host = NSHostingView(rootView: view)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.fittingSize, NSSize(width: 760, height: 565))
        }
        XCTAssertTrue(store.hasPendingEdits)
    }

    @MainActor func testHistoryJobsPreviewPlanPersistsOrderAndRejectsPast() throws {
        let tasks = Array(try jobs(2).reversed())
        let settings = try XCTUnwrap(UserDefaults(suiteName: "HistoryPreview-\(UUID())"))
        let store = WorkspaceStore(defaults: settings, batchJournal: queueDB, history: historyDB)
        store.showBatchConversion(tasks.map(\.source.entry))
        store.saveBatch(tasks, options: .init(), start: Date(timeIntervalSinceNow: -2))
        XCTAssertNil(queueDB.load())
        XCTAssertTrue(store.showingConversion)
        let plan = Date(timeIntervalSinceNow: 3600)
        store.saveBatch(tasks, options: .init(), start: plan)
        XCTAssertFalse(store.showingConversion)
        XCTAssertEqual(queueDB.load()?.scheduledAt, plan)
        XCTAssertEqual(queueDB.load()?.items.map(\.source), tasks.map(\.source.id))
        store.resumeBatch()
        store.showingConversion = false
        XCTAssertEqual(queueDB.load()?.scheduledAt, plan)
        store.schedule(nil)
        XCTAssertNil(queueDB.load()?.scheduledAt)
        XCTAssertEqual(queueDB.load()?.items.count, 2)
    }

    func testHistoryJobsSMBMetadataRestore() throws {
        guard let share = ProcessInfo.processInfo.environment["NUP_STUDIO_SMB_TEST_FOLDER"] else {
            throw XCTSkip("NUP_STUDIO_SMB_TEST_FOLDER")
        }
        let folder = URL(fileURLWithPath: share).appendingPathComponent("history-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let local = try packed(), url = folder.appendingPathComponent("sample.nup")
        try Data(contentsOf: local.url).write(to: url, options: .withoutOverwriting)
        let source = try NUPArchive(url: url), db = historyDB, context = JobContext(history: historyDB)
        var fields = source.packages[0].metadata
        fields[5] = Data("Remote".utf8)
        _ = try source.applyEdits(.init(metadata: [0: fields]), context: context)
        let event = try XCTUnwrap(try db.events().first)
        let restored = try db.restore(event, current: NUPArchive(url: url), context: context)
        XCTAssertEqual(restored.packages.map(\.metadata), source.packages.map(\.metadata))
        try restored.verify(deep: true, context: context)
    }
}
