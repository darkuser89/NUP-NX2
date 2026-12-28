import SwiftUI
import AppKit

enum WorkspaceSection: String, CaseIterable, Identifiable {
    case archive = "Container"
    case library = "Bibliothek"
    case pack = "Erstellen"
    var id: String { rawValue }
    func title(in language: AppLanguage) -> String {
        switch self {
        case .archive: language.text("Container")
        case .library: language.text("Bibliothek")
        case .pack: language.text("Erstellen")
        }
    }
    var symbol: String {
        switch self {
        case .archive: return "shippingbox"
        case .library: return "folder"
        case .pack: return "shippingbox.and.arrow.backward"
        }
    }
}

enum JobOutcome: String, Codable, Sendable {
    case idle, success, warning, failed, cancelled
}

struct JobResult: Sendable {
    var message: AppMessage
    var archive: NUPArchive? = nil
    var reveal: URL? = nil
    var library: LibrarySnapshot? = nil
    var coverDraft: LibraryCoverDraft? = nil
    var repairReport: ArchiveRepairReport? = nil
    var sourceRepair: ArchiveSourceRepair?
    var recoveryRequest: URL?
    var repaired = false
    var converted = false
    var conversionReport: ConversionReport?
    var namingPlan: LibraryNaming.Plan?
    var namingReport: LibraryNaming.Report?
    var libraryCopy: LibraryCopy.Report?
    var duplicateFailures = 0
    var integrityReport: LibraryIntegrity?
    var metadataResult: LibraryMetadataBatch.Result?
    var editDraft: ArchiveEditDraft? = nil
    var metadataEditorPackage: Int?
    var preferLibrary = false
    var restoringHistory = false
    var levelEstimate: (snapshot: UUID, result: ZstandardLevelEstimate)?

    var outcome: JobOutcome {
        if let sourceRepair, !sourceRepair.complete { return .warning }
        if let libraryCopy { return libraryCopy.outcome }
        if duplicateFailures > 0 { return .warning }
        if let report = integrityReport { return report.outcome }
        if let report = namingReport {
            if report.cancelled { return .cancelled }
            if report.changes.count < report.rows.count { return report.changes.isEmpty ? .failed : .warning }
        }
        if let batch = metadataResult?.batch {
            if batch.cancelled { return .cancelled }
            if batch.items.allSatisfy({ $0.state == .failed }) { return .failed }
            if batch.issues > 0 || batch.readyCount > 0 { return .warning }
        }
        if let report = conversionReport {
            if report.cancelled { return .cancelled }
            if report.interrupted && report.errorCount == 0 { return .warning }
            if report.errorCount > 0 {
                return report.items.contains { $0.output != nil } ? .warning : .failed
            }
        }
        if let report = repairReport {
            if report.originalError != nil || !report.blockers.isEmpty || (report.fileCheck?.failed ?? 0) > 0 { return .failed }
            if report.canRepair || !report.warnings.isEmpty { return .warning }
        }
        return .success
    }
}

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published var section: WorkspaceSection? = .archive
    @Published var archive: NUPArchive? {
        didSet {
            if archive?.snapshotID != oldValue?.snapshotID {
                levelEstimate = nil
                showingArchiveMetadata = false
            }
        }
    }
    @Published private(set) var levelEstimate: ZstandardLevelEstimate?
    @Published var editDraft: ArchiveEditDraft?
    @Published var pendingNavigation: EditorNavigation?
    var afterApply: EditorNavigation?
    @Published var library: LibrarySnapshot?
    let libraryMetadata: LibraryMetadataStore
    @Published var libraryCoverDraft: LibraryCoverDraft?
    @Published var libraryCoverError: String?
    @Published var namingPlan: LibraryNaming.Plan?
    @Published var namingReport: LibraryNaming.Report?
    @Published var integrityReport: LibraryIntegrity?
    @Published var showingJobs = false { didSet { coordinateLibraryReads() } }
    @Published var historyFilter: URL?
    @Published var jobNotice: String?
    var startAfterJobs: Bool?
    @Published var startedJob: (date: Date, title: AppMessage)?
    let history: StudioHistory?
    @Published var showingInsights = false { didSet { coordinateLibraryReads() } }
    @Published var copyReport: LibraryCopy.Report?
    @Published var collection: LibraryCollection { didSet { collection.save(to: defaults) } }
    @Published private(set) var renameHistory: LibraryNaming.History
    @Published var metadataBatch: LibraryMetadataBatch?
    @Published var repairReport: ArchiveRepairReport? {
        didSet { if repairReport?.id != oldValue?.id { sourceRepair = nil } }
    }
    @Published private(set) var sourceRepair: ArchiveSourceRepair?
    var nextIntegrityInspection: URL?
    @Published var repairError: String?
    @Published var recoveryRequest: URL?
    func isProtected(_ url: URL) -> Bool {
        archive?.openedReadOnly == true && archive?.url.standardizedFileURL == url.standardizedFileURL
    }
    @Published var showingConversion = false {
        didSet {
            coordinateLibraryReads()
            if !showingConversion { batchEntries = []; batchReport = nil; resumedBatch = nil }
        }
    }
    let batchJournal: BatchJournal
    @Published var pendingBatch: SavedBatch?
    var resumedBatch: SavedBatch?
    @Published var batchEntries: [LibraryEntry] = []
    @Published private(set) var batchReport: ConversionReport?
    @Published var conversionError: String?
    @Published var fileSelection: ArchiveFileSelection?
    @Published var lastInspection: ArchiveRepairReport?
    @Published private(set) var libraryFolders: [URL] = []
    @Published private(set) var manualLibraryFolders = Set<URL>()
    @Published private(set) var lastLibraryScan = [String: Date]()
    @Published private(set) var libraryScans = [URL: JobContext]()
    @Published private(set) var loadingInventory = false
    private var initialRefresh = Set<URL>()
    var isRefreshingLibrary: Bool { loadingInventory || !libraryScans.isEmpty || !initialRefresh.isEmpty }
    var rememberedLibraryFolder: URL? { libraryFolders.first }
    @Published private(set) var libraryUnavailableMessage: AppMessage?
    @Published var packageIndex = 0
    @Published var showingArchiveMetadata = false
    let profile = MetadataProfile.specification
    private var polling = LibraryPolling()
    private var backgroundScan: JobContext?
    @Published private(set) var recovering = false
    @Published private(set) var cleanupPending = false
    private var deferredRecovery: OutputRecovery?
    private var readingSelection = false
    @Published var busy = false { didSet { coordinateLibraryReads() } }
    private func coordinateLibraryReads() {
        let active = busy || showingConversion || showingJobs || readingDumpMetadata
        if active { backgroundScan?.cancel() }
        libraryMetadata.setSuspended(active || recovering)
        if !active, !recovering, !showingInsights, !showingJobs, let recovery = deferredRecovery {
            deferredRecovery = nil
            Task { await recoverIncompleteOutputs(using: recovery) }
        }
    }
    @Published private(set) var paused = false
    @Published var fraction = 0.0
    @Published private(set) var outcome: JobOutcome = .idle
    @Published var status: AppMessage = .localized("Bereit") {
        didSet { if !busy { outcome = .idle } }
    }
    @Published var error: String?
    @Published var lastOutput: URL?
    @Published var recent: [String]
    @Published var sourceFolder: URL?
    @Published var options = PackOptions()
    @Published var packLanguages: [LocalizedEntry] = []
    @Published private(set) var readingDumpMetadata = false { didSet { coordinateLibraryReads() } }
    @Published private(set) var dumpMetadataNotice: AppMessage?
    private var dumpRead: JobContext?
    @Published var activity: [AppMessage] = []
    weak var workspaceWindow: NSWindow?
    var context: JobContext?
    private var jobID: UUID?
    let defaults: UserDefaults
    private var attemptedLibraryRestore = false
    private var restoringLibrary = false
    private var pendingOpenURL: URL?
    var hasPendingExternalOpen: Bool { pendingOpenURL != nil }
    var liveBatch: LiveBatch?

    init(defaults: UserDefaults = .standard, batchJournal: BatchJournal = .shared, libraryCacheURL: URL? = nil,
         history: StudioHistory? = nil) {
        self.history = history ?? (defaults === UserDefaults.standard && batchJournal.file == BatchJournal.shared.file ? .shared : nil)
        self.batchJournal = batchJournal
        pendingBatch = batchJournal.load()
        self.defaults = defaults
        libraryMetadata = LibraryMetadataStore(defaults: defaults, cacheURL: libraryCacheURL)
        recent = defaults.stringArray(forKey: "recentNUPFiles") ?? []
        collection = LibraryCollection.load(defaults)
        renameHistory = LibraryNaming.History.load(defaults)
        let paths = defaults.stringArray(forKey: "libraryFolderPaths") ?? [defaults.string(forKey: "libraryFolderPath")].compactMap { $0 }
        var seen = Set<String>()
        libraryFolders = paths.filter { $0.hasPrefix("/") && !$0.contains("\0") && seen.insert($0).inserted }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        let manual = Set(defaults.stringArray(forKey: "libraryManualFolders.v1") ?? [])
        for root in libraryFolders where manual.contains(root.path) {
            manualLibraryFolders.formUnion(linkedLibraryFolders(root))
        }
        lastLibraryScan = defaults.dictionary(forKey: "libraryLastScan.v1") as? [String: Date] ?? [:]
        libraryMetadata.manualFolders = manualLibraryFolders
    }

    private func remember(_ folders: [URL]) {
        libraryFolders = folders
        manualLibraryFolders.formIntersection(folders)
        for root in manualLibraryFolders { manualLibraryFolders.formUnion(linkedLibraryFolders(root)) }
        libraryMetadata.manualFolders = manualLibraryFolders
        defaults.set(manualLibraryFolders.map(\.path), forKey: "libraryManualFolders.v1")
        lastLibraryScan = lastLibraryScan.filter { key, _ in folders.contains { $0.path == key } }
        defaults.set(lastLibraryScan, forKey: "libraryLastScan.v1")
        defaults.set(folders.map(\.path), forKey: "libraryFolderPaths")
        defaults.set(folders.first?.path, forKey: "libraryFolderPath")
    }

    func recoverIncompleteOutputs(using recovery: OutputRecovery = .shared, includeManual: Bool = false) async {
        guard !busy, !recovering, !showingConversion, !showingInsights, !showingJobs, !readingDumpMetadata else {
            if !includeManual { deferredRecovery = recovery }
            return
        }
        recovering = true
        backgroundScan?.cancel()
        coordinateLibraryReads()
        defer { recovering = false; coordinateLibraryReads() }
        let manual = includeManual ? [] : manualLibraryFolders
        let (removed, pending) = await Task.detached(priority: .utility) {
            // Recovery keeps physical paths for safe removal. Match the
            // scanner's resolved root when refreshing the visible catalog.
            let removed = NASDiagnostics.measure(.recovery) { recovery.recover(excluding: manual).map(LibraryScanner.fileURL) }
            return (removed, recovery.hasPendingOutputs)
        }.value
        cleanupPending = pending
        guard !removed.isEmpty else { return }
        let message = AppMessage.localized("Unvollständige Ausgaben entfernt: \(String(removed.count))")
        activity = Array(([message] + activity).prefix(20))
        if !busy { status = message }
        // A share can reconnect after the library has already been displayed.
        if let library {
            let paths = Set(removed.map(\.path))
            let remaining = library.entries.filter { !paths.contains($0.url.path) }
            if remaining.count != library.entries.count {
                let refreshed = library.replacingEntries(remaining)
                self.library = refreshed
                libraryMetadata.load(refreshed)
            }
        }
    }

    func restoreLibraryIfNeeded() {
        guard !attemptedLibraryRestore else { return }
        attemptedLibraryRestore = true
        guard !busy, archive == nil, library == nil, !libraryFolders.isEmpty, canReceiveFiles else { return }
        section = .library
        let roots = libraryFolders
        let location = libraryMetadata.location
        loadingInventory = true
        Task { [weak self] in
            let cached = await Task.detached(priority: .userInitiated) {
                LibraryScanner.cached(roots, cache: location.connect())
            }.value
            guard let self else { return }
            self.loadingInventory = false
            guard let cached, roots == self.libraryFolders, self.library == nil else { return }
            self.library = cached
            self.libraryMetadata.load(cached)
            self.initialRefresh = Set(roots).subtracting(self.manualLibraryFolders)
            self.resumeInitialRefresh()
        }
    }

    /// Foreground jobs and startup recovery may suspend an initial scan. Keep
    /// only the still-unconfirmed roots queued. Once every queued root has a
    /// worker, stop waiting. That worker will reschedule if interrupted.
    private func resumeInitialRefresh() {
        initialRefresh.formIntersection(libraryFolders)
        initialRefresh.subtract(manualLibraryFolders)
        let needed = initialRefresh.subtracting(libraryScans.keys)
        guard !needed.isEmpty else { return }
        if scheduleRefresh(libraryFolders, only: needed) == nil {
            guard !initialRetryPending else { return }
            initialRetryPending = true
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                self?.initialRetryPending = false
                self?.resumeInitialRefresh()
            }
        }
    }

    private var initialRetryPending = false

    func openPanel() {
        guard !busy, let url = FilePanels.archive() else { return }
        open(url)
    }

    var canReceiveFiles: Bool { recoveryRequest == nil && pendingNavigation == nil && repairReport == nil && metadataBatch == nil && namingPlan == nil && integrityReport == nil && !showingInsights && !showingJobs && !showingConversion && (!busy || restoringLibrary) }

    /// Keep synchronous file APIs off the UI thread, including the first
    /// symlink resolution. Apply the result only after cancellation checks.
    func readSelection<Value: Sendable>(_ title: AppMessage,
                                        read: @escaping @Sendable () throws -> Value,
                                        apply: @escaping (Value) -> Void) {
        guard !busy else { return }
        let job = JobContext()
        context = job
        readingSelection = true
        outcome = .idle
        busy = true
        fraction = 0
        status = title
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try job.check(); return try read() }
            }.value
            guard context === job else { return }
            readingSelection = false
            context = nil
            busy = false
            status = .localized("Bereit")
            do {
                try job.check()
                apply(try result.get())
            } catch is CancellationError {
                status = .localized("Abgebrochen")
            } catch { self.error = error.localizedDescription }
            drainPendingOpenIfPossible()
        }
    }

    func loadIcon(_ url: URL, apply: @escaping (Data) -> Void) {
        readSelection(.localized("Bild auswählen …"), read: {
            try NASDiagnostics.measure(.image) { try LibraryCoverService.loadImage(url).data }
        }, apply: apply)
    }

    @discardableResult
    func receiveFileURLs(_ urls: [URL]) -> Bool {
        guard canReceiveFiles, libraryCoverDraft == nil else { return false }
        return receiveExternalFileURLs(urls, asDump: section == .pack)
    }

    /// Only the latest Finder request is buffered while a sheet or job owns the workspace.
    @discardableResult
    func receiveExternalFileURLs(_ urls: [URL], asDump: Bool = false) -> Bool {
        do {
            let input = try FileDropReader.input(urls)
            guard !busy, canReceiveFiles, libraryCoverDraft == nil else {
                pendingOpenURL = input
                if restoringLibrary { context?.cancel() }
                return true
            }
            readSelection(.localized("Container öffnen"), read: {
                try NASDiagnostics.measure(.open) { try FileDropReader.resolve(input) }
            }) { [weak self] url, directory in
                guard let self else { return }
                if directory {
                    if asDump { self.selectDump(url) }
                    else { self.scanFolders(self.libraryFolders + [url]) }
                } else { self.open(url) }
            }
            return true
        } catch { self.error = error.localizedDescription; return false }
    }

    func drainPendingOpenIfPossible() {
        guard !busy, canReceiveFiles, libraryCoverDraft == nil, let url = pendingOpenURL else { return }
        pendingOpenURL = nil
        receiveExternalFileURLs([url])
    }

    func receiveDrop(_ providers: [NSItemProvider]) -> Bool {
        guard canReceiveFiles, libraryCoverDraft == nil else { return false }
        guard providers.count == 1 else {
            error = L10n.text("Bitte eine NUP-Datei oder einen Ordner auf einmal ablegen.")
            return false
        }
        Task {
            do { receiveFileURLs([try await FileDropReader.url(from: providers[0])]) }
            catch { self.error = error.localizedDescription }
        }
        return true
    }

    func confirmRecovery(_ url: URL) {
        guard !busy, recoveryRequest == nil || recoveryRequest == url else { return }
        recoveryRequest = nil
        openArchive(url, confirmedRecovery: true)
    }

    func open(_ url: URL) { openArchive(url, confirmedRecovery: false) }

    private func openArchive(_ url: URL, confirmedRecovery: Bool) {
        // An explicit Finder open takes precedence over the automatic startup scan.
        if busy || recoveryRequest != nil || metadataBatch != nil || namingPlan != nil || integrityReport != nil || showingInsights || showingJobs {
            pendingOpenURL = url
            if restoringLibrary { context?.cancel() }
            return
        }
        if deferNavigation(.open(url)) { return }
        section = .archive
        let mode = ArchiveOpenMode.selected(in: defaults)
        let ask = mode == .ask || mode == .dlcOverlay
        let recover = mode == .automatic || (ask && confirmedRecovery)
        perform(.localized("Container öffnen")) { context in
            do {
                if !recover {
                    do { try ArchiveRepairJournal.requireNoPendingChanges(at: url) }
                    catch {
                        guard ask else {
                            throw NUPError(L10n.text("Wiederherstellung erforderlich. Öffne die Datei mit „Vor Reparaturen nachfragen“."))
                        }
                        return JobResult(message: .localized("Wiederherstellung erforderlich."), recoveryRequest: url)
                    }
                }
                let archive = try NASDiagnostics.measure(.open) {
                    try NUPArchive(url: url, context: context, recoverPendingMetadata: recover, validation: .browsing)
                }
                if mode == .readOnly {
                    return JobResult(message: .localized("Nur lesen"), archive: archive.readOnlySnapshot())
                }
                if !archive.hasCanonicalLayout && !archive.hasAppendedPackageTOC {
                    return JobResult(message: .localized("Nur Lesen · Containeraufbau weicht ab. Inhalte können geprüft und entpackt werden."), archive: archive)
                }
                var current = archive
                let structuralRepair = archive.hasAppendedPackageTOC || !archive.orderRepairs.isEmpty || !archive.hasCanonicalUUID
                let repairOverlay = mode == .dlcOverlay && archive.hasDLCOverlay &&
                    archive.hasCanonicalUUID && archive.orderRepairs.isEmpty
                do {
                    if ask && !repairOverlay {
                        let report = try structuralRepair
                            ? ArchiveDiagnosis.inspectUUID(url, context: context)
                            : ArchiveDiagnosis.inspectTitleIDs(archive, context: context)
                        // An inconclusive ID check alone has no repair to confirm.
                        if !structuralRepair, let blocker = report.blockers.first { throw NUPError(blocker) }
                        if report.canRepair || !report.blockers.isEmpty {
                            return JobResult(message: .localized("Diagnose abgeschlossen · Datei unverändert."),
                                             archive: archive, repairReport: report)
                        }
                    }
                    if (mode == .automatic || repairOverlay) && structuralRepair {
                        current = try ArchiveRepair.correctOnOpen(archive, context: context)
                    }
                    let updated = try mode == .automatic ? ArchiveRepair.correctTitleIDsOnOpen(current, context: context) : current
                    if let report = try ArchiveDiagnosis.metadataOnOpen(updated, context: context) {
                        return JobResult(message: .localized("Metadaten geprüft · Vorschau verfügbar."),
                                         archive: updated, repairReport: report)
                    }
                    let message: AppMessage
                    if updated.toc != current.toc {
                        message = .localized("Titel-ID anhand von main.npdm automatisch korrigiert · UUID aktualisiert.")
                    } else if archive.hasAppendedPackageTOC {
                        message = .localized("Containeraufbau repariert · Bearbeitung freigeschaltet. Vorhandene Spieldaten erhalten.")
                    } else if !structuralRepair {
                        message = .localized("\(String(describing: archive.packages.count)) Pakete · Struktur und TOC-Hash geprüft")
                    } else if archive.orderRepairs.isEmpty {
                        message = .localized("UUID automatisch korrigiert · Bearbeitung möglich.")
                    } else if archive.hasCanonicalUUID {
                        message = .localized("Sortierung automatisch korrigiert · Bearbeitung möglich.")
                    } else {
                        message = .localized("Sortierung und UUID automatisch korrigiert · Bearbeitung möglich.")
                    }
                    return JobResult(message: message, archive: updated, repaired: structuralRepair || updated.toc != current.toc)
                } catch is CancellationError { throw CancellationError() }
                catch {
                    // A structural repair may already have committed before the title check.
                    try ArchiveContentJournal.requireNoPendingChanges(at: url)
                    let intact = try NUPArchive(url: url, context: context, recoverPendingMetadata: false, validation: .browsing)
                    guard intact.header == current.header, intact.toc == current.toc,
                          intact.revision.inode == current.revision.inode,
                          intact.revision.device == current.revision.device else { throw error }
                    try intact.revision.requireCurrent(at: url)
                    let message: AppMessage = intact.permitsEditing
                        ? .localized("Titel-ID unverändert · \(error.localizedDescription)")
                        : .localized("Nur Lesen · Automatische Reparatur nicht möglich. \(error.localizedDescription)")
                    return JobResult(message: message, archive: intact, repaired: current.snapshotID != archive.snapshotID)
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                guard FileManager.default.isReadableFile(atPath: url.path) else {
                    throw NUPError(L10n.text("„\(url.lastPathComponent)“ ist am gespeicherten Ort nicht lesbar. Prüfe den Datenträger und die Zugriffsrechte oder öffne die Datei an ihrem neuen Ort."))
                }
                var report = try ArchiveDiagnosis.inspect(url, originalError: error.localizedDescription, context: context)
                if mode == .readOnly { report.blockers.append(L10n.text("Nur lesen")) }
                return JobResult(message: .localized("Öffnen fehlgeschlagen · Diagnose liegt vor · Datei unverändert."), repairReport: report)
            }
        }
    }
    func diagnosePanel() {
        guard !busy, let url = FilePanels.archive(forDiagnosis: true) else { return }
        diagnose(url)
    }
    func diagnose(_ url: URL, uuidOnly: Bool = false) {
        guard !busy, metadataBatch == nil, namingPlan == nil, integrityReport == nil, !showingInsights else { return }
        if deferNavigation(uuidOnly ? .diagnoseUUID(url) : .diagnose(url)) { return }
        repairError = nil
        perform(.localized("NUP diagnostizieren")) { context in
            let report = try uuidOnly ? ArchiveDiagnosis.inspectUUID(url, context: context) : ArchiveDiagnosis.inspect(url, context: context)
            return JobResult(message: .localized("Diagnose abgeschlossen · Datei unverändert."), repairReport: report)
        }
    }
    func finishIntegritySheet() {
        if let url = nextIntegrityInspection {
            nextIntegrityInspection = nil
            if !busy && !hasPendingEdits && !hasPendingExternalOpen {
                inspect(url, deep: true)
            }
        }
        drainPendingOpenIfPossible()
    }

    func checkRepairSource(_ report: ArchiveRepairReport, donor: URL) {
        guard !busy, !hasPendingEdits, repairReport?.id == report.id, report.deepInspection,
              let check = report.fileCheck, check.failed > 0 else { return }
        repairError = nil
        sourceRepair = nil
        perform(.localized("Zweite NUP prüfen"), transfer: true,
                reportFailure: { [weak self] in self?.repairError = $0 }) { context in
            let plan = try ArchiveSourceRepair.prepare(report, donorURL: donor, context: context)
            return JobResult(message: .localized("\(String(plan.matched)) von \(String(plan.total)) Ersatzdateien geprüft und passend."),
                             sourceRepair: plan)
        }
    }

    func saveRepairedCopy(_ report: ArchiveRepairReport, to destination: URL) {
        guard !busy, !hasPendingEdits, repairReport?.id == report.id, let plan = sourceRepair,
              plan.reportID == report.id, plan.complete else { return }
        repairError = nil
        let readOnly = isProtected(report.url) || ArchiveOpenMode.selected(in: defaults) == .readOnly
        perform(.localized("Reparierte Kopie erstellen"), transfer: true,
                reportFailure: { [weak self] in self?.repairError = $0 }) { context in
            let copy = try plan.save(report, to: destination, context: context)
            return JobResult(message: .localized("Reparierte Kopie gespeichert und vollständig per SHA-256 geprüft."),
                             archive: readOnly ? copy.readOnlySnapshot() : copy, reveal: copy.url, repaired: true)
        }
    }

    func repair(_ report: ArchiveRepairReport, selection: Set<ArchiveRepairTarget>? = nil) {
        guard !busy, !isProtected(report.url), repairReport?.id == report.id, report.canRepair else { return }
        guard !hasPendingEdits else {
            repairError = L10n.text("Bitte den Entwurf zuerst übernehmen oder verwerfen und danach erneut prüfen.")
            return
        }
        repairError = nil
        perform(.localized("NUP direkt reparieren"), reportFailure: { [weak self] in self?.repairError = $0 }) { context in
            let archive = try ArchiveRepair.apply(report, selection: selection, context: context)
            if !report.metadataRepairs.isEmpty {
                return JobResult(message: .localized("Metadaten repariert und geprüft · Spieldaten unverändert."),
                                 archive: archive, repaired: true)
            }
            if report.repairsOrder {
                return JobResult(message: .localized("Sortierung korrigiert und UUID geprüft · Bearbeitung möglich."),
                                 archive: archive, reveal: archive.url, repaired: true)
            }
            if report.layoutPlan != nil {
                return JobResult(message: .localized("Containeraufbau repariert · Bearbeitung freigeschaltet. Vorhandene Spieldaten erhalten."),
                                 archive: archive, reveal: archive.url, repaired: true)
            }
            if report.uuidOnly {
                return JobResult(message: .localized("UUID repariert · Container wieder zur Bearbeitung geöffnet. Dateiinhalte unverändert."),
                                 archive: archive, reveal: archive.url, repaired: true)
            }
            return JobResult(message: .localized("Ausgewählte Korrekturen gespeichert · Struktur, TOC-Hash und UUID geprüft. Dateiinhalte unverändert; gemeldete Inhaltsfehler bleiben bestehen."),
                             archive: archive, reveal: archive.url, repaired: true)
        }
    }
    func chooseLibrary() {
        guard !busy, canReceiveFiles else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.text("Bibliotheksordner hinzufügen …")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.begin { [weak self] response in
            guard response == .OK, let self, !self.busy else { return }
            self.scanFolders(self.libraryFolders + panel.urls)
        }
    }

    func forgetLibraryFolder(_ url: URL) {
        guard !busy, canReceiveFiles, libraryFolders.contains(url) else { return }
        initialRefresh.remove(url)
        libraryScans.removeValue(forKey: url)?.cancel()
        let remaining = libraryFolders.filter { $0 != url }
        remember(remaining)
        libraryUnavailableMessage = nil
        guard let first = remaining.first, let previous = library else {
            library = nil
            libraryMetadata.reset()
            status = .localized("Bereit")
            return
        }
        let kept = previous.entries.filter { entry in remaining.contains { LibrarySnapshot.contains(entry.url, in: $0) } }
        let current = LibrarySnapshot(folder: first, entries: kept,
            warnings: previous.warnings.filter { !$0.hasPrefix(url.path + " · ") },
            additionalFolders: Array(remaining.dropFirst()), offlineFolders: previous.offlineFolders.subtracting([url]),
            networkFolders: previous.networkFolders.subtracting([url]))
        library = current
        libraryMetadata.load(current, incremental: true)
    }

    func refreshLibrary() {
        guard !libraryFolders.isEmpty else { chooseLibrary(); return }
        _ = scheduleRefresh(libraryFolders, manual: true)
    }

    func refreshLibraryFolder(_ url: URL) {
        _ = scheduleRefresh(libraryFolders, only: [url], manual: true)
    }

    /// Nested libraries share a recursive scan. Apply the same restriction
    /// across the group so enumerating a parent never wakes a manual child.
    func linkedLibraryFolders(_ root: URL) -> Set<URL> {
        let group = libraryFolders.filter { $0 == root || LibrarySnapshot.contains(root, in: $0) }
        return Set(libraryFolders.filter { url in group.contains { $0 == url || LibrarySnapshot.contains(url, in: $0) } })
    }

    func setLibraryManual(_ manual: Bool, for url: URL) {
        guard !busy, canReceiveFiles, libraryFolders.contains(url) else { return }
        let group = linkedLibraryFolders(url)
        if manual { manualLibraryFolders.formUnion(group) }
        else { manualLibraryFolders.subtract(group) }
        defaults.set(manualLibraryFolders.map(\.path), forKey: "libraryManualFolders.v1")
        libraryMetadata.manualFolders = manualLibraryFolders
        guard manual else {
            initialRefresh.formUnion(group)
            resumeInitialRefresh()
            return
        }
        initialRefresh.subtract(group)
        for root in group { libraryScans.removeValue(forKey: root)?.cancel() }
        guard let previous = library else { return }
        let entries = previous.entries.map { item in
            var entry = item
            if group.contains(where: { LibrarySnapshot.contains(item.url, in: $0) }) { entry.isOffline = true }
            return entry
        }
        var current = previous.replacingEntries(entries)
        current.offlineFolders.formUnion(group)
        library = current
        libraryMetadata.load(current, incremental: true)
    }

    func scanLibrary(_ url: URL, restoring: Bool = false) {
        scanFolders([url], restoring: restoring)
    }

    func scanFolders(_ urls: [URL], restoring: Bool = false) {
        guard !busy, canReceiveFiles, libraryCoverDraft == nil, !urls.isEmpty else { return }
        // When adding new roots, reuse the existing catalog. A folder picker
        // or a Finder drop isn't permission to refresh a sleeping NAS.
        let adding = !libraryFolders.isEmpty && urls.count > libraryFolders.count && urls.starts(with: libraryFolders)
        let roots = adding ? Array(urls.dropFirst(libraryFolders.count)) : urls
        let previous = adding ? library : nil
        let saved = adding ? libraryFolders : []
        let location = libraryMetadata.location
        restoringLibrary = restoring
        libraryUnavailableMessage = nil
        section = .library
        let reportFailure: ((String) -> Void)? = restoring ? { [weak self] _ in
            self?.libraryUnavailableMessage = .localized("Der gespeicherte Ordner ist momentan nicht verfügbar. Datenträger verbinden und erneut versuchen oder einen anderen Ordner auswählen.")
        } : nil
        perform(.localized("NUP-Ordner durchsuchen"), reportFailure: reportFailure) { context in
            let cache = location.connect()
            var snapshot = try LibraryScanner.scanFolders(roots, cache: cache, context: context)
            if let known = previous ?? LibraryScanner.cached(saved, cache: cache) {
                snapshot = LibraryScanner.appending(snapshot, to: known)
            }
            let count = String(snapshot.entries.count)
            let message: AppMessage = snapshot.warnings.isEmpty
                ? .localized("\(count) NUP-Dateien gefunden")
                : .localized("\(count) NUP-Dateien gefunden · \(String(snapshot.warnings.count)) Hinweise")
            return JobResult(message: message, library: snapshot)
        }
    }

    private func recordScan(_ snapshot: LibrarySnapshot, roots: Set<URL>) {
        for root in roots where !snapshot.offlineFolders.contains(root) &&
            !snapshot.warnings.contains(where: { $0.hasPrefix(root.path + " · ") }) {
            lastLibraryScan[root.path] = Date()
        }
        defaults.set(lastLibraryScan, forKey: "libraryLastScan.v1")
    }

    /// One read per root at a time. Wake notifications, filesystem events,
    /// polling and startup share the same manual-only fence. Explicit refresh
    /// bypasses the retry delay but never starts a second read of a busy root.
    func scheduleRefresh(_ folders: [URL], only requested: Set<URL>? = nil, interval: Int? = nil,
                         manual: Bool = false) -> [Task<Void, Never>]? {
        guard !folders.isEmpty, folders == libraryFolders else { return [] }
        guard !busy, canReceiveFiles, libraryCoverDraft == nil, !loadingInventory,
              !readingDumpMetadata, !recovering else { return nil }
        let start = ProcessInfo.processInfo.systemUptime
        let delay = interval ?? LibraryPolling.seconds(defaults.integer(forKey: LibraryPolling.key))
        let targets = folders.filter { root in
            (requested?.contains(root) ?? true) && libraryScans[root] == nil &&
                (manual || (!manualLibraryFolders.contains(root) &&
                            (initialRefresh.contains(root) || polling.ready(root, now: start))))
        }
        guard !targets.isEmpty else { return [] }
        let parent: JobContext
        if let active = backgroundScan, (try? active.check()) != nil { parent = active }
        else { parent = JobContext(); backgroundScan = parent }
        return targets.map { root in
            let job = JobContext(parent: parent)
            libraryScans[root] = job
            return Task { [weak self] in
                let result = await LibraryScanner.readRoot(root, context: job)
                guard let self, self.libraryScans[root] === job else { return }
                defer {
                    if self.libraryScans[root] === job {
                        self.libraryScans[root] = nil
                        self.resumeInitialRefresh()
                    }
                }
                guard let result, (try? job.check()) != nil else { return }
                // A substituted symlink or a differently mounted volume must
                // never silently redirect a saved path to another directory.
                let part = result.folder.path == root.path ? result : LibrarySnapshot(
                    folder: root, entries: [], warnings: [root.path + " · " + L10n.text("Der Ordnerpfad hat sich geändert.")],
                    offlineFolders: [root])
                await self.applyLibraryScan(part, job: job, manual: manual, start: start, interval: delay)
            }
        }
    }

    private func applyLibraryScan(_ part: LibrarySnapshot, job: JobContext, manual: Bool, start: Double, interval: Int) async {
        let root = part.folder
        // Two roots may finish simultaneously. Re-merge on the worker after
        // another publication instead of discarding the faster volume.
        while libraryScans[root] === job, (try? job.check()) != nil, libraryFolders.contains(root),
              manual || !manualLibraryFolders.contains(root), !busy, canReceiveFiles, libraryCoverDraft == nil {
            let before = library, folders = libraryFolders
            let current = await Task.detached(priority: .utility) {
                let base = before ?? LibrarySnapshot(folder: folders[0], entries: [], warnings: [],
                    additionalFolders: Array(folders.dropFirst()), offlineFolders: Set(folders))
                return LibraryScanner.merging(part, into: base)
            }.value
            guard libraryScans[root] === job, (try? job.check()) != nil, !busy, canReceiveFiles,
                  libraryCoverDraft == nil else { return }
            guard library?.id == before?.id, folders == libraryFolders else { continue }
            initialRefresh.remove(root)
            let end = ProcessInfo.processInfo.systemUptime
            let delayed = part.networkFolders.contains(root) && end - start >= 10
            let failed = !part.offlineFolders.isEmpty || !part.warnings.isEmpty
            polling.record(root, failed: failed || delayed, interval: interval, now: end)
            recordScan(current, roots: [root])
            if current.entries.isEmpty && current.offlineFolders == Set(folders) &&
                libraryScans.count == 1 && manualLibraryFolders.isEmpty {
                library = nil
                libraryMetadata.reset()
                libraryUnavailableMessage = .localized("Der gespeicherte Ordner ist momentan nicht verfügbar. Datenträger verbinden und erneut versuchen oder einen anderen Ordner auswählen.")
                return
            }
            libraryUnavailableMessage = nil
            guard manual || before?.entries != current.entries || before?.warnings != current.warnings ||
                  before?.offlineFolders != current.offlineFolders || before?.networkFolders != current.networkFolders
            else { return }
            library = current
            libraryMetadata.load(current, incremental: true, refreshed: manual ? [root] : [])
            return
        }
    }

    func refreshFromDisk(_ folders: [URL], only requested: Set<URL>? = nil, interval: Int = 600) async -> Bool {
        guard let tasks = scheduleRefresh(folders, only: requested, interval: interval) else { return false }
        for task in tasks { await task.value }
        return true
    }
    func chooseSource() {
        Task {
            if let url = await FilePanels.folder(title: L10n.text("Dump-Quellordner auswählen")) { selectDump(url) }
        }
    }

    func prepareNames(_ entries: [LibraryEntry], folders: Bool = false, undo: LibraryNaming.Batch? = nil) {
        guard !busy, !entries.isEmpty || undo != nil, let library, canReceiveFiles, libraryCoverDraft == nil else { return }
        let known = Set(library.entries.filter { !$0.isOffline }.map(\.url))
        guard entries.allSatisfy({ known.contains($0.url) }) else { return }
        var reservations = pendingBatch?.items.flatMap { [$0.source, $0.destination] } ?? []
        reservations += editDraft?.additions.map(\.url) ?? []
        reservations += [archive?.url, sourceFolder].compactMap { $0 }
        let protected = Set(reservations)
        let title: AppMessage = undo != nil ? .localized("Umbenennung rückgängig machen") :
            (folders ? .localized("Spielordner umbenennen") : .localized("Vorschau der Dateinamen"))
        namingReport = nil
        perform(.localized("Dateinamen vorbereiten")) { context in
            let plan: LibraryNaming.Plan
            if let undo {
                plan = try LibraryNaming.prepareUndo(undo, catalog: library, protected: protected, context: context)
            } else if folders {
                plan = try LibraryNaming.prepareFolders(entries, catalog: library, protected: protected, context: context)
            } else {
                plan = try LibraryNaming.prepare(entries, catalog: library, protected: protected, context: context)
            }
            return JobResult(message: title, namingPlan: plan)
        }
    }

    func applyNames(template: String, excluding: Set<URL>) {
        guard !busy, let namingPlan, namingReport == nil else { return }
        let rows = namingPlan.rows(template: template).filter { $0.destination != nil && !excluding.contains($0.id) }
        guard !rows.isEmpty else { return }
        if namingPlan.proposed == nil { defaults.set(template, forKey: LibraryNaming.templateKey) }
        perform(.localized("Umbenennen …")) { context in
            let report = LibraryNaming.apply(rows, context: context)
            let message: AppMessage = report.cancelled ? .localized("Umbenennen abgebrochen")
                : namingPlan.folders ? .localized("Ordner umbenannt: \(String(report.changes.count)) von \(String(rows.count))")
                : .localized("Dateien umbenannt: \(String(report.changes.count)) von \(String(rows.count))")
            return JobResult(message: message, namingReport: report)
        }
    }

    private var dumpTitleID = ""
    private var dumpDLCs = 0

    func selectDump(_ url: URL) {
        guard !busy else { return }
        dumpRead?.cancel()
        if sourceFolder != nil {
            // Compression preferences belong to the user. Game-specific
            // metadata and title-ID overrides belong to the selected dump.
            options = PackOptions(codec: options.codec, level: options.level, keepListings: options.keepListings)
            packLanguages = []
        }
        dumpTitleID = ""
        dumpDLCs = 0
        sourceFolder = url
        status = .localized("Dump-Quellordner ausgewählt: \(String(describing: url.lastPathComponent))")
        dumpMetadataNotice = nil
        readingDumpMetadata = true
        let context = JobContext()
        dumpRead = context
        let settings = PackOptions(keepListings: options.keepListings)
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try DumpDiscovery.discover(url, options: settings, context: context) }
            }.value
            guard let self, self.dumpRead === context else { return }
            self.dumpRead = nil
            self.readingDumpMetadata = false
            do {
                let packages = try result.get()
                guard let package = packages.first else { return }
                self.dumpTitleID = package.record.titleID == 0 ? "" : package.record.titleIDString
                self.dumpDLCs = packages.count { $0.record.kind == 2 }
                self.applyDumpMetadata(package)
            } catch {
                self.dumpMetadataNotice = .verbatim(error.localizedDescription)
            }
        }
    }

    private func applyDumpMetadata(_ package: DumpPackage) {
        let draft = ArchivePackageDraft(package.record)
        if options.name.isEmpty { options.name = draft.name }
        if options.publisher.isEmpty { options.publisher = draft.publisher }
        if options.displayVersion.isEmpty { options.displayVersion = draft.displayVersion }
        if options.icon == nil { options.icon = draft.icon }
        for row in draft.localized {
            if let i = packLanguages.firstIndex(where: { $0.tag == row.tag }) {
                if packLanguages[i].title.isEmpty { packLanguages[i].title = row.title }
                if packLanguages[i].icon == nil { packLanguages[i].icon = row.icon }
            } else {
                packLanguages.append(row)
            }
        }
        options.reviewedSources = package.metadataSources
        if package.invalidApplicationData {
            dumpMetadataNotice = .localized("Einige NACP- oder Icon-Dateien konnten nicht übernommen werden. Bitte prüfe die Metadaten.")
        } else if package.record.metadata[2] != nil || draft.icon != nil {
            let covers = draft.localized.count { $0.icon != nil }
            dumpMetadataNotice = .localized("Aus dem Dump übernommen · \(String(draft.localized.count)) Sprachen · \(String(covers)) Sprachcover")
        }
    }

    func packSettings() throws -> PackOptions {
        if let message = LocalizedEntry.validationError(in: packLanguages) { throw NUPError(message) }
        var settings = options
        settings.profile = .specification
        settings.localizedTitles = [:]
        settings.localizedIcons = [:]
        for entry in packLanguages {
            if !entry.title.isEmpty { settings.localizedTitles[entry.tag] = entry.title }
            if let icon = entry.icon { settings.localizedIcons[entry.tag] = icon }
        }
        return settings
    }
    func pack() {
        guard !busy, !readingDumpMetadata else { return }
        let capturedSettings: PackOptions
        do { capturedSettings = try packSettings() }
        catch { self.error = error.localizedDescription; return }
        if deferNavigation(.create) { return }
        guard let source = sourceFolder else { return }
        let titleID = capturedSettings.titleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = LibraryNaming.Values(title: capturedSettings.name,
            id: titleID.isEmpty ? dumpTitleID : titleID.uppercased(),
            version: capturedSettings.displayVersion, dlcs: dumpDLCs, codec: capturedSettings.codec.shortName)
        let template = defaults.string(forKey: LibraryNaming.templateKey) ?? LibraryNaming.standard
        let proposed = defaults.bool(forKey: LibraryNaming.useFolderKey) ? nil : try? fields.filename(template)
        guard let target = FilePanels.save(name: proposed ?? source.lastPathComponent + ".nup", title: L10n.text("NUP-Container erstellen")) else { return }
        perform(.localized("Container erstellen"), transfer: true) { context in
            let archive = try NUPWriter.packVerified(source: source, destination: target, options: capturedSettings, context: context)
            LibraryIntegrity.recordCreated(archive)
            return JobResult(message: .localized("Container erstellt und alle Dateien per SHA-256 geprüft."), archive: archive, reveal: target)
        }
    }
    func estimateZstandardLevel() {
        guard !busy, let archive, archive.compression.count(.zstandard) > 0 else { return }
        levelEstimate = nil
        perform(.localized("Zstandard-Stufe ermitteln")) { context in
            let result = try archive.estimateZstandardLevel(context: context)
            return JobResult(message: result.details, levelEstimate: (archive.snapshotID, result))
        }
    }

    func verify(deep: Bool) {
        guard !busy, let archive else { return }
        inspect(archive.url, deep: deep)
    }
    func inspect(_ url: URL, deep: Bool) {
        guard !busy else { return }
        repairError = nil
        perform(deep ? .localized("Dateien per SHA-256 prüfen") : .localized("Struktur prüfen")) { context in
            let report = try ArchiveInspection.inspect(url, deep: deep, context: context)
            if deep { LibraryIntegrity.record(report) }
            let message = report.fileCheck.map {
                AppMessage.localized("\(String($0.checked)) Dateien geprüft · \(String($0.failed)) Dateifehler · Ergebnis liegt vor.")
            } ?? .localized("Strukturdiagnose abgeschlossen · Ergebnis liegt vor. Dateiinhalte nicht vollständig geprüft.")
            return JobResult(message: message, repairReport: report)
        }
    }

    func canSelectFailedFiles(_ report: ArchiveRepairReport) -> Bool {
        guard let archive, let source = report.source else { return false }
        return archive.url.standardizedFileURL == report.url.standardizedFileURL &&
            archive.revision == source.revision && archive.header == source.header && archive.toc == source.toc
    }
    func selectFailedFiles(_ report: ArchiveRepairReport, files: Set<Int>) {
        guard !busy, canSelectFailedFiles(report), let archive else { return }
        let failures = report.fileCheck?.failures.filter { files.contains($0.id) } ?? []
        guard !failures.isEmpty, Set(failures.map(\.id)) == files, Set(failures.map(\.package)).count == 1,
              let package = failures.first?.package else { return }
        do { try archive.revision.requireCurrent(at: archive.url) }
        catch { repairError = error.localizedDescription; return }
        packageIndex = package; section = .archive
        fileSelection = ArchiveFileSelection(snapshot: archive.snapshotID, package: package,
            nodes: Set(files.map { archive.directories.count + $0 }))
        repairReport = nil; repairError = nil
    }
    func addFiles(directory: Int) {
        guard !busy, let archive,
              let location = archive.fileLocation(node: directory, package: packageIndex) else { return }
        let urls = FilePanels.filesToAdd(target: location.path)
        guard !urls.isEmpty else { return }
        editFiles(directory: directory, adding: urls)
    }
    func editFiles(directory: Int, adding: [URL] = [], removing: Set<Int> = []) {
        guard !busy, var draft = editDraft, !adding.isEmpty || !removing.isEmpty else { return }
        if !adding.isEmpty {
            let package = packageIndex
            perform(.localized("Dateien zur NUP hinzufügen")) { [draft] context in
                var staged = draft
                try NASDiagnostics.measure(.files) {
                    try staged.stageFiles(package: package, directory: directory, urls: adding, removing: removing)
                }
                try context.check()
                return JobResult(message: staged.summary, editDraft: staged)
            }
            return
        }
        do {
            try draft.stageFiles(package: packageIndex, directory: directory, urls: [], removing: removing)
            editDraft = draft; status = draft.summary
        } catch { self.error = error.localizedDescription }
    }
    func extractAll() {
        guard !busy, let archive else { return }
        let name = archive.url.deletingPathExtension().lastPathComponent + "-Dump"
        let title = L10n.text("Gesamte NUP entpacken") + " · " + archive.compression.unpackedSize
        guard let target = FilePanels.save(name: name, title: title, folder: true,
            detail: L10n.text("Alle Pakete werden getrennt entpackt. Entpackte Größe: \(archive.compression.unpackedSize)")) else { return }
        perform(.localized("Gesamte NUP entpacken")) { context in
            try archive.extractAll(destination: target, context: context)
            return JobResult(message: .localized("Gesamte NUP entpackt · \(String(archive.files.count)) Dateien per SHA-256 geprüft."), reveal: target)
        }
    }

    func extractSelection(_ selection: Set<Int>) {
        guard !busy, let archive, archive.packages.indices.contains(packageIndex),
              !selection.isEmpty, selection.allSatisfy({ archive.owns(node: $0, package: packageIndex) }) else { return }
        let index = packageIndex
        let name = archive.url.deletingPathExtension().lastPathComponent + "-" + L10n.text("Auswahl")
        let detail = L10n.text("Die Auswahl wird mit ihren Paketpfaden in einem neuen Ordner gespeichert. Ordner enthalten alle Unterordner. Vorgemerkte Änderungen bleiben unberücksichtigt.")
        guard let target = FilePanels.save(name: name, title: L10n.text("Auswahl entpacken"), folder: true, detail: detail) else { return }
        perform(.localized("Auswahl entpacken")) { context in
            try archive.extract(package: index, selection: selection, destination: target, context: context)
            return JobResult(message: .localized("Auswahl entpackt und per SHA-256 geprüft."), reveal: target)
        }
    }

    func extract(subtree: String? = nil) {
        guard !busy, let archive, archive.packages.indices.contains(packageIndex) else { return }
        let index = packageIndex
        let kind = archive.packages[index].kindName(in: L10n.language)
        let name = archive.url.deletingPathExtension().lastPathComponent + "-" + kind + (subtree.map { "-" + $0 } ?? "")
        let detail = subtree == nil
            ? L10n.text("Nur das ausgewählte Paket wird entpackt: \(kind) · \(archive.compression(package: index).unpackedSize)")
            : nil
        guard let target = FilePanels.save(name: name, title: L10n.text("Paket entpacken"), folder: true, detail: detail) else { return }
        perform(.localized("Paket entpacken")) { context in
            try archive.extract(package: index, subtree: subtree, destination: target, context: context)
            return JobResult(message: .localized("Paket entpackt und alle geschriebenen Dateien per SHA-256 geprüft."), reveal: target)
        }
    }
    // Kept as a form API: replacingOriginal now stages changes for the shared Apply action.
    func save(changes: MetadataEdit, replacingOriginal: Bool = false) {
        guard !busy, var draft = editDraft, draft.packages.indices.contains(packageIndex) else { return }
        var package = draft.packages[packageIndex]
        package.name = changes.name; package.publisher = changes.publisher; package.displayVersion = changes.displayVersion
        if changes.removeIcon { package.icon = nil } else if let icon = changes.icon { package.icon = icon }
        package.localized = Set(changes.localizedTitles.keys).union(changes.localizedIcons.keys).sorted().map {
            LocalizedEntry(language: $0, title: changes.localizedTitles[$0] ?? "", icon: changes.localizedIcons[$0])
        }
        draft.packages[packageIndex] = package; editDraft = draft; status = draft.summary
        if !replacingOriginal { saveDraftAs() }
    }
    func requestLibraryCover(_ url: URL) {
        guard !busy else { return }
        if archive?.url.standardizedFileURL != url.standardizedFileURL && deferNavigation(.cover(url)) { return }
        libraryCoverError = nil
        if let archive, archive.url.standardizedFileURL == url.standardizedFileURL {
            guard archive.permitsEditing else { diagnose(url); return }
            libraryCoverDraft = LibraryCoverDraft(archive: archive, packageIndex: archive.packages.first(where: { $0.kind == 0 })?.id ?? 0)
            return
        }
        let stayInLibrary = section == .library
        perform(.localized("Cover-Metadaten laden")) { context in
            let current = try NUPArchive(url: url, context: context)
            let index = current.packages.first(where: { $0.kind == 0 })?.id ?? 0
            return JobResult(message: .localized("Cover auswählen und vormerken; Übernehmen speichert den gesamten Entwurf."),
                archive: current, coverDraft: LibraryCoverDraft(archive: current, packageIndex: index), preferLibrary: stayInLibrary)
        }
    }
    func saveLibraryCover(_ coverDraft: LibraryCoverDraft, package: Int, cover: Data) {
        guard !busy, var draft = editDraft, draft.archive.snapshotID == coverDraft.archive.snapshotID,
              draft.packages.indices.contains(package) else { return }
        draft.packages[package].icon = cover
        editDraft = draft; libraryCoverDraft = nil; libraryCoverError = nil
        status = .localized("Cover vorgemerkt · Mit Übernehmen gemeinsam speichern.")
    }

    func togglePause() {
        guard busy, let context, context.meter != nil else { return }
        paused.toggle()
        context.setPaused(paused)
    }

    func cancel() {
        paused = false
        context?.cancel()
        if readingSelection {
            // A late read may finish after an SMB reconnect. Its token will
            // no longer match. Never detach a job that can modify files.
            readingSelection = false
            context = nil
            busy = false
            status = .localized("Abgebrochen")
            drainPendingOpenIfPossible()
        } else {
            status = .localized("Wird abgebrochen …")
        }
    }
    func reveal() { if let lastOutput { NSWorkspace.shared.activateFileViewerSelecting([lastOutput]) } }

    func perform(_ title: AppMessage, transfer: Bool = false, reportFailure: ((String) -> Void)? = nil,
                         operation: @escaping @Sendable (JobContext) throws -> JobResult) {
        guard !busy else { return }
        busy = true; fraction = 0; status = title; outcome = .idle; lastOutput = nil
        let identifier = UUID()
        let started = Date(), clock = ProcessInfo.processInfo.systemUptime
        startedJob = (started, title)
        jobID = identifier
        let keepAwake = transfer && (defaults.object(forKey: TransferActivity.preference) as? Bool ?? true)
        let workers = ZstandardWorkers.configured(defaults)
        let network = NetworkBudget(megabytes: defaults.integer(forKey: NetworkBudget.preference))
        let job = JobContext(workers: workers, meter: transfer ? TransferMeter() : nil, network: network, history: history) { [weak self] progress, message in
            Task { @MainActor [weak self] in
                guard let self, self.busy, self.jobID == identifier else { return }
                self.fraction = progress; self.status = message
            }
        }
        context = job
        Task {
            var completedNavigation: EditorNavigation?
            do {
                let catalog = library
                let (result, updatedEntry, deleted) = try await Task.detached(priority: .userInitiated) {
                    var result = try TransferActivity.run(enabled: keepAwake) { try operation(job) }
                    // Prepare the first immutable tree off the main thread; later view updates reuse it.
                    if let opened = result.archive {
                        _ = opened.browserNodes(package: 0)
                        if !opened.permitsEditing { result.editDraft = nil }
                        else if result.editDraft?.archive.snapshotID != opened.snapshotID {
                            result.editDraft = ArchiveEditDraft(archive: opened)
                        }
                    }
                    // Resolving paths on a network share can block for seconds.
                    let entry = result.metadataResult == nil ? result.archive.flatMap { catalog?.updatingFile($0) } : nil
                    let deleted = result.conversionReport?.deleted ?? []
                    return (result, entry, deleted)
                }.value
                if let scanned = result.library {
                    polling = LibraryPolling()
                    library = scanned; section = .library
                    let added = Set(scanned.folders).subtracting(libraryFolders)
                    let refreshed = added.isEmpty ? Set(scanned.folders) : added
                    remember(scanned.folders)
                    recordScan(scanned, roots: refreshed)
                    libraryUnavailableMessage = nil
                    libraryMetadata.load(scanned, incremental: true, refreshed: refreshed)
                }
                if let report = result.libraryCopy {
                    copyReport = report
                    if let current = library, !report.copied.isEmpty {
                        let updated = current.addingCopies(report.copied)
                        library = updated
                        libraryMetadata.load(updated, incremental: true)
                    }
                }
                if let report = result.integrityReport { integrityReport = report }
                if let plan = result.namingPlan { namingPlan = plan }
                if let report = result.namingReport {
                    namingReport = report
                    if !report.changes.isEmpty, let library {
                        renameHistory.update(report, undoID: namingPlan?.undoID, defaults: defaults)
                        collection.move(report.changes)
                        let updated = library.renaming(report.changes)
                        self.library = updated
                        libraryMetadata.load(updated)
                        recent = recent.map { report.changes[URL(fileURLWithPath: $0, isDirectory: false)]?.path ?? $0 }
                        defaults.set(recent, forKey: "recentNUPFiles")
                        if let pendingOpenURL, let new = report.changes[pendingOpenURL] { self.pendingOpenURL = new }
                        lastInspection = nil
                    }
                }
                if let draft = result.coverDraft { libraryCoverDraft = draft }
                if let changes = result.metadataResult {
                    metadataBatch = changes.batch
                    if !changes.updates.isEmpty, let current = library, current.folder == catalog?.folder {
                        let updated = current.updatingMetadata(changes.updates)
                        library = updated
                        libraryMetadata.update(changes.updates, in: updated)
                        lastInspection = nil
                    }
                }
                if let url = result.recoveryRequest { recoveryRequest = url }
                if let report = result.repairReport { self.error = nil; repairError = nil; repairReport = report; lastInspection = report }
                if let plan = result.sourceRepair, plan.reportID == repairReport?.id { sourceRepair = plan }
                if result.repaired { repairReport = nil; repairError = nil }
                if result.converted { showingConversion = false; conversionError = nil }
                if let report = result.conversionReport {
                    batchReport = report
                    if !deleted.isEmpty {
                        var moves = [URL: URL]()
                        for item in report.items where item.deleted { moves[item.id] = item.output }
                        collection.move(moves)
                        // Snapshot after the transfer so Finder opens received
                        // during a long batch are included. Never resolve aliases
                        // on the UI thread or apply a stale result to a new URL.
                        let candidates = recent + [pendingOpenURL?.path, archive?.url.path].compactMap { $0 }
                        let removed = await Task.detached(priority: .utility) {
                            ConversionTask.deletedReferences(deleted, among: candidates)
                        }.value
                        recent.removeAll { removed.contains($0) }
                        defaults.set(recent, forKey: "recentNUPFiles")
                        if let pendingOpenURL, removed.contains(pendingOpenURL.path) {
                            self.pendingOpenURL = nil
                        }
                        if let archive, removed.contains(archive.url.path) {
                            self.archive = nil; editDraft = nil; fileSelection = nil; packageIndex = 0
                        }
                        lastInspection = nil
                    }
                }
                if let estimate = result.levelEstimate, estimate.snapshot == archive?.snapshotID {
                    levelEstimate = estimate.result
                }
                if result.restoringHistory, let restored = result.archive,
                   archive?.url.standardizedFileURL != restored.url.standardizedFileURL {
                    if let updatedEntry, library?.id == catalog?.id {
                        library = updatedEntry.snapshot
                        libraryMetadata.update(restored, in: updatedEntry)
                    }
                } else if let opened = result.archive {
                    fileSelection = nil
                    lastInspection = result.repairReport
                    let sameFile = archive?.url.standardizedFileURL == opened.url.standardizedFileURL
                    archive = opened
                    editDraft = result.editDraft
                    if let updatedEntry, library?.id == catalog?.id {
                        library = updatedEntry.snapshot
                        libraryMetadata.update(opened, in: updatedEntry)
                    }
                    if let index = result.metadataEditorPackage {
                        showMetadataEditor(package: index)
                    } else {
                        packageIndex = sameFile ? min(packageIndex, opened.packages.count - 1) : 0
                        if !result.preferLibrary && !result.restoringHistory { section = .archive }
                    }
                    recent.removeAll { $0 == opened.url.path }
                    recent.insert(opened.url.path, at: 0)
                    recent = Array(recent.prefix(8))
                    defaults.set(recent, forKey: "recentNUPFiles")
                } else if let staged = result.editDraft, staged.archive.snapshotID == editDraft?.archive.snapshotID {
                    editDraft = staged
                }
                if result.preferLibrary { section = .library }
                lastOutput = result.reveal
                status = result.message; outcome = result.outcome
                if outcome == .success || outcome == .warning { fraction = 1 }
                activity.insert(result.message, at: 0)
                if let action = afterApply { afterApply = nil; completedNavigation = action }
            } catch let failure as ArchiveEditFailure {
                afterApply = nil
                outcome = failure.underlying is CancellationError ? .cancelled : .failed
                if var draft = editDraft, (try? draft.rebase(on: failure.recovered)) != nil {
                    archive = failure.recovered; editDraft = draft
                }
                if failure.underlying is CancellationError { status = .localized("Abgebrochen · Entwurf bleibt zum Bearbeiten erhalten.") }
                else {
                    if let reportFailure { reportFailure(failure.localizedDescription) }
                    else { self.error = failure.localizedDescription }
                    status = .localized("Speichern fehlgeschlagen · Entwurf bleibt erhalten.")
                }
                activity.insert(status, at: 0)
            } catch is CancellationError {
                afterApply = nil
                outcome = .cancelled
                status = .localized("Abgebrochen")
                activity.insert(status, at: 0)
            } catch {
                afterApply = nil
                outcome = .failed
                if let reportFailure { reportFailure(error.localizedDescription) }
                else { self.error = error.localizedDescription }
                if restoringLibrary, let libraryUnavailableMessage { status = libraryUnavailableMessage }
                else { status = .localized("Vorgang fehlgeschlagen") }
                activity.insert(.verbatim(error.localizedDescription), at: 0)
            }
            activity = Array(activity.prefix(20))
            if outcome == .cancelled || outcome == .failed || outcome == .warning || cleanupPending {
                cleanupPending = await Task.detached(priority: .utility) { OutputRecovery.shared.hasPendingOutputs }.value
            }
            if !batchEntries.isEmpty { pendingBatch = batchJournal.load() }
            if let history {
                let entry = StudioHistory.Event(date: started, kind: .job, url: lastOutput,
                    title: title.text(in: L10n.language),
                    detail: (activity.first ?? status).text(in: L10n.language), outcome: outcome,
                    seconds: ProcessInfo.processInfo.systemUptime - clock, bytes: job.meter?.transferred)
                _ = await Task.detached(priority: .utility) { history.record(entry) }.value
            }
            startedJob = nil
            liveBatch = nil
            busy = false; paused = false; context = nil; jobID = nil
            restoringLibrary = false
            if let action = completedNavigation { continueNavigation(action) }
            drainPendingOpenIfPossible()
        }
    }
}
