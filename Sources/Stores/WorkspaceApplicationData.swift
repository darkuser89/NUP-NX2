import Foundation

extension WorkspaceStore {
    func requestLibraryMetadata(_ url: URL, action: LibraryMetadataAction = .edit) {
        guard !busy, canReceiveFiles, libraryCoverDraft == nil,
              library?.entries.contains(where: { $0.url == url && !$0.isOffline }) == true else { return }
        let existing = hasPendingEdits && editDraft?.archive.url == url ? editDraft : nil
        if let existing, action == .edit {
            showMetadataEditor(package: LibraryMetadataReader.editorPackage(in: existing.archive.packages))
            return
        }
        if existing == nil && deferNavigation(.metadata(url, action)) { return }
        perform(action == .fillFromArchive ? .localized("Anwendungsdaten lesen") : .localized("Metadaten korrigieren …")) { context in
            // Opening the editor must not run the automatic repairs of a normal open.
            try ArchiveContentJournal.requireNoPendingChanges(at: url)
            let current = try existing?.archive ?? NASDiagnostics.measure(.open) {
                try NUPArchive(url: url, context: context, recoverPendingMetadata: false, validation: .browsing)
            }
            guard current.permitsEditing, !current.packages.contains(where: ArchiveMetadataEvidence.isCandidate) else {
                let report = try ArchiveDiagnosis.inspect(url, context: context)
                return JobResult(message: .localized("Diagnose abgeschlossen · Datei unverändert."), repairReport: report)
            }
            try context.check()
            let index = LibraryMetadataReader.editorPackage(in: current.packages)
            if action == .fillFromArchive {
                var draft = existing ?? ArchiveEditDraft(archive: current)
                let result = try draft.fillMissingLibraryMetadata(context: context)
                return JobResult(message: result.message, archive: current, editDraft: draft,
                                 metadataEditorPackage: result.package ?? index)
            }
            return JobResult(message: .localized("Änderungen werden vorgemerkt und erst mit Übernehmen gespeichert."),
                             archive: current, metadataEditorPackage: index)
        }
    }

    func showMetadataEditor(package: Int) {
        fileSelection = nil
        packageIndex = package
        showingArchiveMetadata = true
        section = .archive
    }

    func checkLibraryMetadata(_ entries: [LibraryEntry]) {
        guard !busy, let library, !entries.isEmpty, metadataBatch == nil, namingPlan == nil, !showingConversion,
              libraryCoverDraft == nil, pendingNavigation == nil, repairReport == nil else { return }
        let selected = Set(entries.map(\.url))
        let targets = library.entries.filter { selected.contains($0.url) }
        guard targets.count == selected.count else { return }
        perform(.localized("Metadaten prüfen")) { context in
            let batch = LibraryMetadataBatch.check(targets, context: context)
            return JobResult(message: batch.summary, metadataResult: .init(batch: batch), preferLibrary: true)
        }
    }

    func repairLibraryMetadata(selected: Set<URL>? = nil, policy: LibraryMetadataBatch.Policy = .standard) {
        guard !busy, !hasPendingEdits, let batch = metadataBatch, batch.readyCount > 0,
              let library else { return }
        let targets = Set(batch.items.filter { $0.eligible(for: policy) && selected?.contains($0.id) != false }.map(\.id))
        guard !targets.isEmpty else { return }
        let urls = Set(library.entries.lazy.filter { !$0.isOffline }.map(\.url))
        guard targets.isSubset(of: urls) else {
            status = .localized("Bibliothek offline. Verbinde das Laufwerk und lies die Bibliothek erneut ein.")
            return
        }
        let opened = archive
        perform(.localized("Metadaten reparieren")) { context in
            let result = batch.repair(opened: opened, selected: targets, policy: policy, context: context)
            return JobResult(message: result.batch.summary, archive: result.opened,
                             metadataResult: result, preferLibrary: true)
        }
    }

    func stageStandardLanguages(package: Int) {
        guard !busy, let draft = editDraft, draft.archive.permitsEditing,
              draft.packages.indices.contains(package) else { return }
        perform(.localized("14 Sprachen ergänzen")) { context in
            var updated = draft
            let count = try updated.packages[package].fillStandardLanguages()
            try context.check()
            guard count > 0 else {
                return JobResult(message: .localized("Alle 14 Sprachen haben bereits einen Titel und ein Cover."))
            }
            return JobResult(message: .localized("Spracheinträge ergänzt: \(String(count)) · Mit „Übernehmen“ speichern."),
                             editDraft: updated)
        }
    }

    func stageCover(from source: Int, to targets: [Int], onlyMissing: Bool = false) {
        guard !busy, var draft = editDraft, draft.packages.indices.contains(source),
              let icon = draft.packages[source].icon, !icon.isEmpty else { return }
        var count = 0
        for target in Set(targets) where target != source && draft.packages.indices.contains(target) {
            let current = draft.packages[target].icon
            guard current != icon, !onlyMissing || current == nil else { continue }
            draft.packages[target].icon = icon
            count += 1
        }
        guard count > 0 else { return }
        editDraft = draft
        status = count == 1 ? .localized("Cover für ein Paket vorgemerkt.") : .localized("Cover für \(String(describing: count)) Pakete vorgemerkt.")
    }

    func stageMissingApplicationText(from source: Int, to target: Int) {
        guard !busy, var draft = editDraft, source != target,
              draft.packages.indices.contains(source), draft.packages.indices.contains(target) else { return }
        let origin = draft.packages[source]
        guard draft.packages[target].fillMissing(name: origin.name, publisher: origin.publisher) else { return }
        editDraft = draft
        status = .localized("Titel und Publisher aus Paket \(String(describing: source + 1)) ergänzt.")
    }

    func importApplicationData(package: Int, file: URL? = nil) {
        guard !busy, let draft = editDraft, draft.packages.indices.contains(package) else { return }
        perform(.localized("Anwendungsdaten lesen")) { context in
            let control: ApplicationControl
            let source: String
            if let file {
                control = try ApplicationControl.read(from: file, context: context)
                source = file.lastPathComponent
            } else {
                (control, source) = try ApplicationControl.read(from: draft.archive, package: package, context: context)
            }
            try context.check()
            var updated = draft
            let changed = updated.packages[package].importApplicationData(control, fromPackage: file == nil)
            return JobResult(message: changed ? .localized("\(String(describing: source)) · Anwendungsdaten vorgemerkt.") :
                .localized("\(String(describing: source)) gelesen · Keine Änderungen erforderlich."),
                editDraft: changed ? updated : nil)
        }
    }
}
