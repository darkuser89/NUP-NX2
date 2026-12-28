import AppKit

extension WorkspaceStore {
    func showJobs(for url: URL? = nil) {
        guard !showingConversion, !showingInsights, repairReport == nil, metadataBatch == nil,
              libraryCoverDraft == nil, pendingNavigation == nil else { return }
        historyFilter = url
        jobNotice = nil
        showingJobs = true
    }

    func dismissJobs() {
        historyFilter = nil
        if let retry = startAfterJobs {
            startAfterJobs = nil
            runSaved(failedOnly: retry)
        }
        drainPendingOpenIfPossible()
    }

    func changeSaved(_ url: URL, action: SavedBatch.Action) {
        guard !busy, !showingConversion, var saved = pendingBatch else { return }
        saved.change(url, action: action)
        _ = persistQueue(saved)
    }

    func schedule(_ date: Date?) {
        guard !busy, !showingConversion, var saved = pendingBatch,
              date == nil || !saved.runnable.isEmpty else { return }
        saved.scheduledAt = date
        _ = persistQueue(saved)
    }

    private func persistQueue(_ saved: SavedBatch) -> Bool {
        do {
            try batchJournal.save(saved)
            pendingBatch = saved.items.isEmpty ? nil : saved
            jobNotice = nil
            return true
        } catch {
            jobNotice = error.localizedDescription
            return false
        }
    }

    func startDueBatch(now: Date = Date()) {
        guard let date = pendingBatch?.scheduledAt, date <= now,
              workspaceWindow?.attachedSheet == nil, NSApp.modalWindow == nil, error == nil else { return }
        runSaved(failedOnly: false)
    }

    // A scheduled start or retry never inherits a deletion or sleep request.
    // Consume the date durably before accessing a source, even if it is offline.
    func runSaved(failedOnly: Bool) {
        guard !busy, !recovering, !readingDumpMetadata, !hasPendingEdits, !hasPendingExternalOpen,
              canReceiveFiles, libraryCoverDraft == nil, var saved = pendingBatch else { return }
        let selected = saved.runnable.filter { !failedOnly || $0.failed == true }
        guard !selected.isEmpty else { return }
        saved.scheduledAt = nil
        guard persistQueue(saved) else { self.error = jobNotice; return }
        let urls = Set(selected.map(\.source))
        let live = LiveBatch(retaining: saved.items.filter { !urls.contains($0.source) })
        saved.items = selected
        let plan = saved, journal = batchJournal, catalog = library
        resumedBatch = saved
        batchEntries = selected.map(\.entry)
        conversionError = nil
        showingConversion = true
        liveBatch = live
        perform(.localized("NUP-Kompression konvertieren"), transfer: true,
                reportFailure: { [weak self] in self?.conversionError = $0 }) { context in
            let tasks = try plan.items.map { item in
                try context.check()
                return autoreleasepool {
                    ConversionTask(source: ConversionSource(item.entry, expectedHeader: item.archiveHeader, context: context),
                                   destination: item.destination)
                }
            }
            let report = try journal.run(tasks, options: plan.options, resuming: plan, deleteOriginals: false,
                                         live: live, context: context)
            return JobResult(message: report.summary, reveal: report.items.last { $0.output != nil }?.output,
                             library: catalog?.applying(report), conversionReport: report, preferLibrary: catalog != nil)
        }
    }

    func canRestore(_ event: StudioHistory.Event) -> Bool {
        guard event.restorable, history != nil, let url = event.url, !busy, !hasPendingEdits, !recovering,
              !readingDumpMetadata, !showingConversion, libraryCoverDraft == nil, metadataBatch == nil,
              pendingNavigation == nil, repairReport == nil, !isProtected(url),
              ArchiveOpenMode.selected(in: defaults) != .readOnly else { return false }
        if let archive, archive.url.standardizedFileURL == url.standardizedFileURL { return archive.permitsEditing }
        return library?.entries.contains { $0.url == url && !$0.isOffline } == true
    }

    func restoreHistory(_ event: StudioHistory.Event) {
        guard canRestore(event), let history, let url = event.url else { return }
        let current = archive?.url.standardizedFileURL == url.standardizedFileURL ? archive : nil
        jobNotice = nil
        perform(.localized("Metadaten wiederherstellen"), reportFailure: { [weak self] in self?.jobNotice = $0 }) { context in
            do {
                try ArchiveContentJournal.requireNoPendingChanges(at: url)
                let source = try current ?? NUPArchive(url: url, context: context, recoverPendingMetadata: false)
                let restored = try history.restore(event, current: source, context: context)
                return JobResult(message: .localized("Metadaten wiederhergestellt."), archive: restored,
                                 reveal: restored.url, restoringHistory: true)
            } catch let failure as ArchiveEditFailure {
                if current == nil { throw failure.underlying }
                throw failure
            }
        }
    }
}
