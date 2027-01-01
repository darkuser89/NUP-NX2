import Foundation
import SQLite3

/// Local history is independent of the optional thumbnail cache. Only a full,
/// successful verification may create a reusable stamp. A failed recheck
/// invalidates the stamp but keeps the last successful date for the report.
final class IntegrityHistory {
    struct Stamp: Codable, Sendable {
        /// Last successful check, including when the latest check failed.
        var date: Date?
        var revision: FileRevision
        let header: Data
        let files: Int
        var valid = true
        var failedFiles: Int?
        var repairable: Bool?

        // The view may reuse a mode-only correction without touching the NAS.
        // A changed clock still requires a complete verification of the bytes.
        func covers(_ current: FileRevision) -> Bool {
            if let expected = revision.smbContentID, let observed = current.smbContentID, expected != observed { return false }
            return revision == current || (current.matchesSMBArchive(revision) &&
                current.modifiedSeconds == revision.modifiedSeconds &&
                current.modifiedNanoseconds == revision.modifiedNanoseconds)
        }

        func matches(_ url: URL) throws -> Bool {
            try validatedRevision(at: url, context: JobContext()) != nil
        }

        func validatedRevision(at url: URL, context: JobContext) throws -> FileRevision? {
            guard valid, date != nil, failedFiles == nil, repairable != true, files >= 0, header.count == 128 else { return nil }
            let observed = try FileRevision(at: url)
            try ArchiveRepairJournal.requireNoPendingChanges(at: url)
            var current = revision
            if observed != revision {
                guard revision.smbContentID != nil, observed.isSMBRefreshCandidate(from: revision) else { return nil }
                do {
                    let changedTime = observed.modifiedSeconds != revision.modifiedSeconds ||
                        observed.modifiedNanoseconds != revision.modifiedNanoseconds
                    current = try revision.revalidated(at: url, context: context, verifyPayload: changedTime)
                    guard current == observed else { return nil }
                } catch is CancellationError { throw CancellationError() }
                catch { return nil } // Run the regular inspection to report the actual issue.
            }
            let input = try regularFile(url)
            defer { try? input.close() }
            guard try FileRevision(handle: input) == current, try readExactly(input, 128) == header else { return nil }
            try current.requireCurrent(at: url)
            return current
        }
    }

    private var db: OpaquePointer?

    init(url: URL = URL.applicationSupportDirectory.appending(path: "de.local.nupstudio/Integrity-v1.sqlite")) {
        let parent = url.deletingLastPathComponent()
        do { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true) }
        catch { return }
        guard let physical = realpath(parent.path, nil) else { return }
        defer { free(physical) }
        let path = String(cString: physical) + "/" + url.lastPathComponent
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        var connection: OpaquePointer?
        guard sqlite3_open_v2(path, &connection, flags, nil) == SQLITE_OK, let connection else {
            sqlite3_close(connection)
            return
        }
        sqlite3_busy_timeout(connection, 1000)
        sqlite3_limit(connection, SQLITE_LIMIT_LENGTH, 8192)
        let schema = """
        PRAGMA trusted_schema=OFF;
        CREATE TABLE IF NOT EXISTS checks (key BLOB PRIMARY KEY, data BLOB NOT NULL);
        """
        guard sqlite3_exec(connection, schema, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(connection)
            return
        }
        db = connection
    }

    deinit { sqlite3_close(db) }

    // Hash paths so a local history does not disclose the user's file names.
    private func statement(_ sql: String, url: URL) -> OpaquePointer? {
        guard let db else { return nil }
        var result: OpaquePointer?
        let key = Data(url.standardizedFileURL.path.utf8).sha256
        guard sqlite3_prepare_v2(db, sql, -1, &result, nil) == SQLITE_OK,
              key.withUnsafeBytes({ sqlite3_bind_blob(result, 1, $0.baseAddress, Int32($0.count),
                                                      unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }) == SQLITE_OK
        else { sqlite3_finalize(result); return nil }
        return result
    }

    func last(_ url: URL) -> Stamp? {
        guard let query = statement("SELECT data FROM checks WHERE key=?", url: url) else { return nil }
        defer { sqlite3_finalize(query) }
        guard sqlite3_step(query) == SQLITE_ROW, let bytes = sqlite3_column_blob(query, 0) else { return nil }
        let size = Int(sqlite3_column_bytes(query, 0))
        return try? PropertyListDecoder().decode(Stamp.self, from: Data(bytes: bytes, count: size))
    }

    @discardableResult
    func save(_ stamp: Stamp, for url: URL) -> Bool {
        guard let data = try? PropertyListEncoder().encode(stamp),
              let query = statement("INSERT OR REPLACE INTO checks(key,data) VALUES(?,?)", url: url)
        else { return false }
        defer { sqlite3_finalize(query) }
        return data.withUnsafeBytes {
            sqlite3_bind_blob(query, 2, $0.baseAddress, Int32($0.count),
                              unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
                && sqlite3_step(query) == SQLITE_DONE
        }
    }

    func invalidate(_ url: URL) {
        guard var old = last(url), old.valid else { return }
        old.valid = false
        save(old, for: url)
    }

    /// Only completed file checks can establish a file error. An unavailable
    /// share, unreadable header or metadata proposal is not evidence of one.
    func recordIssue(_ report: ArchiveRepairReport, previous: Date?) {
        guard let source = report.source, let check = report.fileCheck,
              check.checked == source.files.count, check.failed > 0 || report.canRepair else {
            invalidate(report.url)
            return
        }
        let failure = Stamp(date: previous, revision: source.revision, header: source.header,
                            files: check.checked, valid: false, failedFiles: check.failed > 0 ? check.failed : nil,
                            repairable: report.canRepair && check.failed == 0)
        if !save(failure, for: report.url) { invalidate(report.url) }
    }
}

struct LibraryIntegrity: Identifiable, Sendable {
    enum State: Sendable {
        case passed, skipped, review, failed

        func title(in language: AppLanguage) -> String {
            switch self {
            case .passed: language.text("SHA-256 bestanden")
            case .skipped: language.text("Unverändert · übersprungen")
            case .review: language.text("Korrektur möglich")
            case .failed: language.text("Fehler")
            }
        }
    }

    struct Item: Identifiable, Sendable {
        let entry: LibraryEntry
        var id: URL { entry.url }
        let state: State
        let lastSuccess: Date?
        var checked = 0
        var failed = 0
        var details: [String] = []
        var failures: [ArchiveFileFailure] = []
        var hasIssue: Bool { state == .failed || state == .review || !details.isEmpty }
    }

    var id = UUID()
    let entries: [LibraryEntry]
    var items: [Item] = []
    var cancelled = false

    var outcome: JobOutcome {
        if cancelled { return .cancelled }
        if !items.isEmpty && items.allSatisfy({ $0.state == .failed }) { return .failed }
        if items.contains(where: \.hasIssue) { return .warning }
        return .success
    }

    var summary: AppMessage {
        let skipped = items.count { $0.state == .skipped }
        let issues = items.count(where: \.hasIssue)
        return .localized("\(String(items.count))/\(String(entries.count)) NUPs · \(String(skipped)) übersprungen · \(String(issues)) auffällig")
    }

    static func stamp(_ report: ArchiveRepairReport) -> IntegrityHistory.Stamp? {
        guard report.deepInspection, report.originalError == nil, report.blockers.isEmpty, !report.canRepair,
              let source = report.source, let check = report.fileCheck,
              check.checked == source.files.count, check.failed == 0 else { return nil }
        return .init(date: Date(), revision: source.revision, header: source.header, files: check.checked)
    }

    static func record(_ report: ArchiveRepairReport, history: IntegrityHistory = IntegrityHistory()) {
        guard report.deepInspection else { return }
        if let result = stamp(report) { history.save(result, for: report.url) }
        else { history.recordIssue(report, previous: history.last(report.url)?.date) }
    }

    /// Called only for a freshly packed archive after the full readback and
    /// exclusive publication. Record the final name and the post-rename ctime.
    static func recordCreated(_ archive: NUPArchive, history: IntegrityHistory = IntegrityHistory()) {
        history.save(.init(date: Date(), revision: archive.revision, header: archive.header,
                           files: archive.files.count), for: archive.url)
    }

    private static func item(_ entry: LibraryEntry, previous: Date?, report: ArchiveRepairReport,
                             history: IntegrityHistory, remaining: inout Int) -> Item {
        let check = report.fileCheck
        let passed = stamp(report)
        var details = report.blockers
        let state: State
        if let passed {
            state = .passed
            if !history.save(passed, for: entry.url) {
                details.append(L10n.text("Das Prüfdatum konnte nicht gespeichert werden."))
            }
        } else {
            history.recordIssue(report, previous: previous)
            state = check?.failed == 0 && report.canRepair ? .review : .failed
            if report.canRepair { details.append(L10n.text("Korrekturen sind über „Diagnose / Reparatur“ verfügbar.")) }
        }
        // Missing CNMT evidence is not a failed payload hash. Show actionable
        // application-data warnings separately from actual file errors.
        if report.canRepair || !report.blockers.isEmpty { details += report.warnings }
        var known = Set(details)
        details += report.applicationWarnings.filter { known.insert($0).inserted }
        let failures = Array((check?.failures ?? []).prefix(remaining))
        remaining -= failures.count
        if failures.count < (check?.failed ?? 0) {
            details.append(L10n.text("Das Detail-Limit ist erreicht. Öffne die Einzelprüfung für weitere Fehlerpfade."))
        }
        return Item(entry: entry, state: state, lastSuccess: passed?.date ?? previous,
                    checked: check?.checked ?? 0, failed: check?.failed ?? 0,
                    details: details, failures: failures)
    }

    static func check(_ input: [LibraryEntry], force: Bool = false,
                      history: IntegrityHistory = IntegrityHistory(), context: JobContext) -> Self {
        var seen = Set<URL>()
        let entries = input.filter { seen.insert($0.url.standardizedFileURL).inserted }
        var batch = Self(entries: entries)
        var remaining = ArchiveFileCheck.detailLimit
        for (index, entry) in entries.enumerated() {
            let previous = history.last(entry.url)
            do {
                let title = AppMessage.localized("Datei \(String(index + 1))/\(String(entries.count)): \(entry.name)")
                try context.report(Double(index) / Double(entries.count), title, force: index == 0)
                if entry.isOffline {
                    batch.items.append(Item(entry: entry, state: .failed, lastSuccess: previous?.date,
                                            details: [L10n.text("Bibliothek offline. Verbinde das Laufwerk und lies die Bibliothek erneut ein.")]))
                    continue
                }
                if !force, var previous, let current = try previous.validatedRevision(at: entry.url, context: context) {
                    try context.check()
                    let skipped = previous.covers(current)
                    var details = [String]()
                    if current != previous.revision {
                        previous.revision = current
                        if !skipped { previous.date = Date() }
                        if !history.save(previous, for: entry.url) {
                            details.append(L10n.text("Das Prüfdatum konnte nicht gespeichert werden."))
                        }
                    }
                    batch.items.append(Item(entry: entry, state: skipped ? .skipped : .passed, lastSuccess: previous.date,
                                            checked: skipped ? 0 : previous.files, details: details))
                    continue
                }
                let job = JobContext(parent: context) { fraction, _ in
                    try? context.report((Double(index) + fraction) / Double(entries.count), title)
                }
                let result = try autoreleasepool {
                    let report = try ArchiveInspection.inspect(entry.url, deep: true, context: job)
                    try context.check()
                    return item(entry, previous: previous?.date, report: report, history: history, remaining: &remaining)
                }
                batch.items.append(result)
            } catch is CancellationError {
                batch.cancelled = true
                break
            } catch {
                history.invalidate(entry.url)
                batch.items.append(Item(entry: entry, state: .failed, lastSuccess: previous?.date,
                                        details: [error.localizedDescription]))
            }
        }
        return batch
    }
}

extension WorkspaceStore {
    func checkLibraryIntegrity(_ entries: [LibraryEntry], force: Bool = false) {
        guard integrityReport == nil else { return }
        runIntegrityCheck(entries, force: force, existingSheet: nil)
    }

    func repeatLibraryIntegrity() {
        guard let report = integrityReport else { return }
        runIntegrityCheck(report.entries, force: true, existingSheet: report.id)
    }

    private func runIntegrityCheck(_ entries: [LibraryEntry], force: Bool, existingSheet: UUID?) {
        guard !busy, !entries.isEmpty, metadataBatch == nil, namingPlan == nil, !showingInsights,
              !showingConversion, pendingNavigation == nil, libraryCoverDraft == nil, repairReport == nil else { return }
        perform(.localized("Dateien per SHA-256 prüfen"), transfer: true) { context in
            var batch = LibraryIntegrity.check(entries, force: force, context: context)
            if let existingSheet { batch.id = existingSheet }
            return JobResult(message: batch.summary, integrityReport: batch)
        }
    }
}

extension LibraryIntegrity {
    enum Format: String { case csv, html }

    private static func html(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func csv(_ value: String) -> String {
        // Double quotes alone do not prevent spreadsheets from evaluating formulas.
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        let escape = trimmed.first.map { "=+-@＝＋－＠".contains($0) } ?? false
        return "\"" + (escape ? "'" : "") + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    func export(_ format: Format, to url: URL, language: AppLanguage, context: JobContext = JobContext()) throws {
        try requireNewDestination(url)
        // Count the exact UTF-8 length without retaining the complete report in memory.
        func render(_ append: (String) throws -> Void) throws {
            func row(_ fields: [String], header: Bool = false) throws {
                if format == .csv {
                    try append(fields.map(Self.csv).joined(separator: ",") + "\r\n")
                } else {
                    let tag = header ? "th" : "td"
                    try append("<tr>" + fields.map { "<\(tag)>" + Self.html($0) + "</\(tag)>" }.joined() + "</tr>\n")
                }
            }
            let title = language.text("Integritätsprüfung")
            let subtitle = summary.text(in: language) + (cancelled ? " · " + language.text("Abgebrochen") : "")
            if format == .html {
                try append("""
                <!doctype html><html lang="\(language.rawValue)"><head><meta charset="utf-8">
                <meta name="viewport" content="width=device-width,initial-scale=1">
                <title>NUP Studio · \(Self.html(title))</title>
                <style>
                :root { color-scheme: light dark } body { font: 15px/1.5 system-ui; padding: 2vw }
                table { width: 100%; border-collapse: collapse; text-align: left }
                td, th { padding: .65rem; vertical-align: top; border-bottom: 1px solid #8886 }
                th { color: white; background: #bb1221; position: sticky; top: 0 }
                td { white-space: pre-wrap; overflow-wrap: anywhere; min-width: 5rem }
                tr:nth-child(even) { background: #8881 }
                </style></head><body><h1>NUP Studio · \(Self.html(title))</h1><p>\(Self.html(subtitle))</p><table><thead>
                """)
            } else {
                try append("\u{feff}")
            }
            var headings = [language.text("NUP-Datei"), language.text("Status"), language.text("Letzte erfolgreiche Prüfung"),
                            language.text("Dateien geprüft"), language.text("Dateifehler"), language.text("Paket"),
                            language.text("Dateipfad"), language.text("Details")]
            if format == .csv { headings.append(title) }
            try row(headings, header: true)
            if format == .html { try append("</thead><tbody>") }
            for item in items {
                let common = [item.id.path, item.state.title(in: language), item.lastSuccess?.ISO8601Format() ?? "",
                              String(item.checked), String(item.failed)]
                let summaryField = format == .csv ? [subtitle] : []
                try row(common + ["", "", item.details.joined(separator: "\n")] + summaryField)
                for failure in item.failures {
                    try row([item.id.path, language.text("Dateifehler"), "", "", "", String(failure.package + 1),
                             failure.path, failure.message] + summaryField)
                }
            }
            if format == .html { try append("</tbody></table></body></html>\n") }
        }
        var bytes: UInt64 = 0
        try render { value in
            try context.check()
            bytes += UInt64(value.utf8.count)
        }
        try ExchangeOutput.write(to: url, bytes: bytes, context: context) { file in
            try render { value in
                try context.check()
                try file.write(contentsOf: Data(value.utf8))
            }
        }
    }
}
