import Foundation

extension WorkspaceStore {
    func showConversion() {
        guard !busy, !showingConversion, metadataBatch == nil, namingPlan == nil, integrityReport == nil, !showingInsights, archive != nil, repairReport == nil, libraryCoverDraft == nil else { return }
        conversionError = nil; showingConversion = true
    }

    // Finder services can supply a batch before a library is loaded.
    func showBatchConversion(_ entries: [LibraryEntry]) {
        guard !busy, !showingConversion, metadataBatch == nil, namingPlan == nil, integrityReport == nil, !showingInsights, !entries.isEmpty,
              !entries.contains(where: \.isOffline), pendingNavigation == nil, repairReport == nil, libraryCoverDraft == nil else { return }
        batchEntries = entries
        conversionError = nil
        showingConversion = true
    }

    func saveBatch(_ tasks: [ConversionTask], options: ArchiveConversionOptions, start: Date? = nil) {
        guard !busy, showingConversion, batchReport == nil, !tasks.isEmpty,
              tasks.map(\.source.id) == batchEntries.map(\.url) else { return }
        var pending = SavedBatch(tasks: tasks, options: options, resuming: resumedBatch)
        if let start {
            guard start > Date() else {
                conversionError = L10n.text("Wähle eine Startzeit in der Zukunft.")
                return
            }
            pending.scheduledAt = start
        }
        guard !pending.items.isEmpty else { return }
        do {
            try batchJournal.save(pending)
            pendingBatch = pending
            showingConversion = false
            if let start {
                status = .localized("Geplanter Start am \(start.formatted(date: .abbreviated, time: .shortened))")
            } else { status = .localized("Warteschlange gespeichert.") }
        } catch { conversionError = error.localizedDescription }
    }

    func resumeBatch() {
        if pendingBatch?.items.contains(where: { $0.held == true }) == true {
            showJobs()
            return
        }
        guard !busy, !showingConversion, let pendingBatch, pendingNavigation == nil,
              repairReport == nil, libraryCoverDraft == nil else { return }
        resumedBatch = pendingBatch
        batchEntries = pendingBatch.items.map(\.entry)
        conversionError = nil
        showingConversion = true
    }

    func discardBatch() {
        guard !busy, !showingConversion else { return }
        do { try batchJournal.clear(); pendingBatch = nil }
        catch { self.error = error.localizedDescription }
    }

    func convertBatch(_ tasks: [ConversionTask], options: ArchiveConversionOptions, deleteOriginals: Bool) {
        guard !busy, showingConversion, batchReport == nil, !tasks.isEmpty,
              tasks.map(\.source.id) == batchEntries.map(\.url) else { return }
        guard !hasPendingEdits else {
            conversionError = L10n.text("Vor der Konvertierung Änderungen übernehmen oder verwerfen.")
            return
        }
        conversionError = nil
        let library = library, journal = batchJournal, saved = resumedBatch, live = LiveBatch()
        liveBatch = live
        perform(.localized("NUP-Kompression konvertieren"), transfer: true,
                reportFailure: { [weak self] in self?.conversionError = $0 }) { context in
            let report = try journal.run(tasks, options: options, resuming: saved,
                                         deleteOriginals: deleteOriginals, live: live, context: context)
            let last = report.items.last(where: { $0.output != nil })?.output
            return JobResult(message: report.summary, reveal: last, library: library?.applying(report),
                             conversionReport: report, preferLibrary: library != nil)
        }
    }

    func convert(options: ArchiveConversionOptions, destination: URL? = nil) {
        guard !busy, let source = archive else { return }
        guard !hasPendingEdits else {
            conversionError = L10n.text("Vor der Konvertierung Änderungen übernehmen oder verwerfen.")
            return
        }
        guard let target = destination ?? FilePanels.save(
            name: options.outputName(for: source.url),
            title: L10n.text("Konvertierte NUP speichern")) else { return }
        conversionError = nil
        perform(.localized("NUP-Kompression konvertieren"), transfer: true, reportFailure: { [weak self] in self?.conversionError = $0 }) { context in
            let result = try TransferRetry.run(source: source.url, target: target, context: context) { retry in
                let current = retry ? try NUPArchive(url: source.url, context: context, recoverPendingMetadata: false, validation: .browsing) : source
                try require(current.header == source.header && current.toc == source.toc &&
                            current.revision.size == source.revision.size &&
                            ((current.revision.modifiedSeconds == source.revision.modifiedSeconds &&
                              current.revision.modifiedNanoseconds == source.revision.modifiedNanoseconds) ||
                                current.revision.matchesSMBArchive(source.revision)),
                            L10n.text("Container wurde seit dem Öffnen verändert. Bitte erneut öffnen."))
                return try current.converted(to: target, options: options, context: context)
            }
            let old = ByteCountFormatter.string(fromByteCount: Int64(clamping: source.fileSize), countStyle: .file)
            let new = ByteCountFormatter.string(fromByteCount: Int64(clamping: result.fileSize), countStyle: .file)
            let message: AppMessage
            if result.fileSize < source.fileSize {
                let saved = ByteCountFormatter.string(fromByteCount: Int64(clamping: source.fileSize - result.fileSize), countStyle: .file)
                message = .localized("Konvertiert: \(old) → \(new) · \(saved) gespart · SHA-256 geprüft.")
            } else {
                message = .localized("Konvertiert: \(old) → \(new) · Keine Platzersparnis · SHA-256 geprüft.")
            }
            return JobResult(message: message, archive: result, reveal: result.url, converted: true)
        }
    }
}
