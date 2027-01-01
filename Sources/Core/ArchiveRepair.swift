import Foundation

enum ArchiveRepair {
    /// Only an explicit open can normalize an appended package table.
    /// Legacy streaming layouts still require a separate repair request.
    static func correctOnOpen(_ source: NUPArchive, context: JobContext) throws -> NUPArchive {
        if source.hasAppendedPackageTOC {
            let plan = try ArchiveFilePlan.repair(source, context: context)
            let updated = try source.repairContainerLayout(plan, context: context)
            context.history?.record(.init(kind: .repair, url: updated.url, detail: L10n.text("Containeraufbau")))
            return updated
        }
        guard source.hasCanonicalLayout, !source.orderRepairs.isEmpty || !source.hasCanonicalUUID else { return source }
        do {
            return try correctOnce(source.refreshedSMBSource(context: context, verifyPayload: true), context: context)
        } catch is CancellationError { throw CancellationError() }
        catch {
            // macOS can update extended attributes while the Open panel hands
            // off a file. Retry once from a fresh snapshot, never a stale plan.
            try context.check()
            let input = try regularFile(source.url)
            defer { try? input.close() }
            let revision = try FileRevision(handle: input)
            guard revision.differsOnlyInChangeTime(from: source.revision) ||
                  revision.isSMBModeRefresh(from: source.revision, handle: input) else { throw error }
            try ArchiveContentJournal.requireNoPendingChanges(at: source.url)
            let fresh = try NUPArchive(url: source.url, context: context, recoverPendingMetadata: false, validation: .browsing)
            guard fresh.revision == revision, fresh.header == source.header, fresh.toc == source.toc,
                  zip(fresh.packages, source.packages).allSatisfy({ $0.metadata == $1.metadata }) else { throw error }
            try fresh.revision.requireCurrent(at: source.url)
            return try correctOnce(fresh, context: context)
        }
    }

    private static func correctOnce(_ source: NUPArchive, context: JobContext) throws -> NUPArchive {
        if !source.orderRepairs.isEmpty {
            let plan = try ArchiveFilePlan.repair(source, context: context)
            let updated = try source.repairContainerLayout(plan, context: context)
            let detail = source.hasCanonicalUUID
                ? L10n.text("Sortierung automatisch korrigiert · Bearbeitung möglich.")
                : L10n.text("Sortierung und UUID automatisch korrigiert · Bearbeitung möglich.")
            context.history?.record(.init(kind: .repair, url: updated.url, detail: detail))
            return updated
        }
        let report = try ArchiveDiagnosis.inspectUUID(source.url, context: context)
        try require(report.uuidOnly && report.source?.revision == source.revision &&
                    report.source?.header == source.header && report.source?.toc == source.toc,
                    L10n.text("Die Reparaturvorschau ist veraltet. Bitte erneut prüfen."))
        return try apply(report, selection: [.uuid], context: context)
    }

    /// Run only after structural repairs, never for a library scan or a read-only diagnosis.
    static func correctTitleIDsOnOpen(_ source: NUPArchive, context: JobContext) throws -> NUPArchive {
        guard source.permitsEditing else { return source }
        let report = try ArchiveDiagnosis.inspectTitleIDs(source, context: context)
        if let blocker = report.blockers.first { throw NUPError(blocker) }
        guard report.canRepair else { return source }
        return try apply(report, context: context)
    }

    static func apply(_ report: ArchiveRepairReport, selection: Set<ArchiveRepairTarget>? = nil,
                      metadataPolicy: LibraryMetadataBatch.Policy = .full,
                      context: JobContext = JobContext()) throws -> NUPArchive {
        let updated = try commit(report, selection: selection, metadataPolicy: metadataPolicy, context: context)
        if let history = context.history, let before = report.source {
            let detail = (selection ?? report.repairTargets).map { target -> String in
                switch target {
                case .layout: return L10n.text("Containeraufbau")
                case .uuid: return "UUID"
                case .package(let index): return L10n.text("Paketkennung") + " #\(index + 1)"
                case .romfs(let index): return "RomFS #\(index + 1)"
                case .metadata(let index): return L10n.text("Metadaten") + " #\(index + 1)"
                }
            }.sorted().prefix(32).joined(separator: ", ")
            if report.metadataRepairs.isEmpty {
                history.record(.init(kind: .repair, url: updated.url, detail: detail))
            } else {
                history.edited(before, updated, files: false, kind: .repair, detail: detail)
            }
        }
        return updated
    }

    private static func commit(_ report: ArchiveRepairReport, selection: Set<ArchiveRepairTarget>?,
                               metadataPolicy: LibraryMetadataBatch.Policy, context: JobContext) throws -> NUPArchive {
        try require(report.canRepair, L10n.text("Dieser Befund ist nicht sicher automatisch reparierbar."))
        if let plan = report.layoutPlan, let source = report.source {
            try require(selection == nil || selection == [.layout], L10n.text("Containeraufbau muss als vollständige Korrektur ausgewählt werden."))
            return try source.repairContainerLayout(plan, context: context)
        }
        guard let source = report.source, let complete = report.proposed else { throw NUPError(L10n.text("Reparaturvorschau fehlt.")) }
        let selected = selection ?? report.repairTargets
        if !report.metadataRepairs.isEmpty {
            let current = try NUPArchive(url: report.url, context: context, recoverPendingMetadata: false)
            if current.revision != source.revision && current.revision.matchesSMBArchive(source.revision) {
                let verified = try source.revision.revalidated(at: report.url, context: context)
                try require(verified == current.revision, L10n.text("Die Reparaturvorschau ist veraltet. Bitte erneut prüfen."))
            }
            let changes = try report.selectedMetadata(selected, current: current)
            // The editor owns the write lock and the undo journal. Reproduce
            // the evidence under that same lock before touching any bytes.
            return try current.applyEdits(ArchiveEditRequest(metadata: changes), context: context, recordHistory: false) { lockedRevision in
                let fresh = try metadataPolicy.projected(ArchiveDiagnosis.inspect(report.url, context: context))
                try require(try fresh.source?.revision == lockedRevision &&
                            fresh.source?.matchesMetadataSnapshot(source) == true &&
                            fresh.selectedMetadata(selected) == changes,
                            L10n.text("Die Belege haben sich seit der Vorschau geändert. Bitte erneut diagnostizieren."))
            }
        }
        let file = try regularFile(report.url, writable: true); defer { try? file.close() }
        try MetadataTransaction.lock(file)
        try ArchiveRepairJournal.requireNoPendingChanges(at: report.url)
        let baseline = try source.revision.revalidated(at: report.url, context: context)
        try require(try FileRevision(handle: file) == baseline,
                    L10n.text("Die Reparaturvorschau ist veraltet. Bitte erneut prüfen."))
        try baseline.requireCurrent(at: report.url)
        // Re-read the same scope under the write lock; never act on a stale preview.
        let fresh: ArchiveRepairReport
        switch report.scope {
        case .uuid:
            fresh = try ArchiveDiagnosis.inspectUUID(report.url, context: context)
        case .titleIDs:
            let current = try NUPArchive(url: report.url, context: context, recoverPendingMetadata: false)
            fresh = try ArchiveDiagnosis.inspectTitleIDs(current, context: context)
        case .full:
            fresh = try ArchiveDiagnosis.inspect(report.url, context: context)
        }
        try require(fresh.canRepair && fresh.source?.header == source.header && fresh.source?.toc == source.toc &&
                    fresh.proposed?.header == complete.header && fresh.proposed?.toc == complete.toc,
                    L10n.text("Die Belege haben sich seit der Vorschau geändert. Bitte erneut diagnostizieren."))
        let proposed = try fresh.selectedLayout(selected, context: context)
        try context.check(); try baseline.requireCurrent(at: report.url)
        let journal = try ArchiveRepairJournal(source: source, layout: proposed)
        _ = try journal.layouts(url: report.url, file: file)
        let record = try journal.prepare(url: report.url)
        var mutated = false, committed = false
        do {
            try context.check(); try baseline.requireCurrent(at: report.url)
            if !journal.entries.isEmpty { mutated = true; try journal.writeRecords(to: file) }
            try context.report(0.8, .localized("Reparaturdatensätze korrigiert …"), force: true)
            try context.check(); mutated = true; try journal.writeHeader(to: file)
            try context.report(0.9, .localized("Prüfe reparierte NUP …"), force: true)
            let current = try NUPArchive(url: report.url, context: context, recoverPendingMetadata: false)
            try require(current.header == proposed.header && current.toc == proposed.toc, L10n.text("Reparatur wurde nicht korrekt zurückgelesen."))
            try TransactionJournal.validateCommit(current, writer: file, context: context)
            try ArchiveRepairJournal.markCommitted(url: report.url)
            committed = true
            try? record.remove(at: ArchiveRepairJournal.journals(for: report.url).committed)
            MetadataTransaction.syncDirectory(report.url.deletingLastPathComponent())
            return try current.finishingWrite(file)
        } catch {
            if !committed {
                do {
                    if mutated { try ArchiveRepairJournal.rollback(url: report.url, file: file) }
                    else { try record.remove(at: ArchiveRepairJournal.journals(for: report.url).pending) }
                }
                catch { throw NUPError(L10n.text("Reparatur unterbrochen. Protokoll neben der NUP belassen und erneut öffnen: \(String(describing: error.localizedDescription))")) }
            }
            throw error
        }
    }
}
