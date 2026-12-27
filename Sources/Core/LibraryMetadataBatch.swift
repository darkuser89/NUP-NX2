import Foundation
import CryptoKit

/// Only keep a small description of each preview. Even a single archive's
/// file table and language artwork can occupy hundreds of megabytes.
struct LibraryMetadataBatch: Sendable {
    enum State: Sendable {
        case current, unavailable, ready, repaired, failed
    }

    struct Item: Identifiable, Sendable {
        let entry: LibraryEntry
        var id: URL { entry.url }
        var state: State
        var detail: String
        fileprivate var approval: Approval?
    }

    fileprivate struct Approval: Sendable {
        let revision: FileRevision
        let digest: Data

        init(_ source: NUPArchive, changes: [Int: [UInt16: Data]]) throws {
            revision = source.revision
            // The header covers the TOC, but not the metadata payloads. Bind
            // the confirmation to both the original records and the proposal.
            var hash = SHA256()
            hash.update(data: source.header)
            for package in source.packages {
                hash.update(data: try MetadataCodec.serialize(package.metadata).sha256)
                if let fields = changes[package.id] {
                    hash.update(data: try MetadataCodec.serialize(fields).sha256)
                } else {
                    hash.update(data: Data(count: 32))
                }
            }
            digest = Data(hash.finalize())
        }

        func matches(_ previous: Self) -> Bool {
            (revision == previous.revision || revision.differsOnlyInChangeTime(from: previous.revision))
                && digest == previous.digest
        }
    }

    private(set) var items: [Item] = []
    private(set) var cancelled = false
    let total: Int
    var readyCount: Int { items.count { $0.state == .ready } }
    var repairedCount: Int { items.count { $0.state == .repaired } }
    var issues: Int { items.count { $0.state == .unavailable || $0.state == .failed } }
    var summary: AppMessage {
        .localized("\(String(items.count))/\(String(total)) geprüft · \(String(readyCount)) reparierbar · \(String(repairedCount)) repariert · \(String(issues)) zu prüfen")
    }

    private static func missingEvidence(_ source: NUPArchive) -> String {
        if source.packages.allSatisfy({ $0.kind > 1 }) {
            return L10n.text("Nur Zusatz- oder Systempakete. Für den Vergleich fehlen die Anwendungsdaten von Basis oder Update.")
        }
        if source.files.contains(where: { $0.name.lowercased().hasSuffix(".nacp") }) {
            return L10n.text("Eine NACP-Datei ist vorhanden, aber keine zugeordnete control.nacp. Wähle die Datei im Metadaten-Editor separat aus.")
        }
        if source.files.contains(where: { $0.name.lowercased().hasPrefix("icon") && $0.name.lowercased().hasSuffix(".dat") }) {
            return L10n.text("Icon-Dateien ohne zugeordnete control.nacp. Prüfe Dateinamen und Ablage im Paketstamm, unter /control oder /romfs/control.")
        }
        return L10n.text("Weder control.nacp noch eingebettete NACP oder Original-Icons gefunden. Titel und Cover allein reichen für einen Vergleich nicht aus.")
    }

    private static func structuralIssue(_ report: ArchiveRepairReport) -> String {
        var problems: [String] = []
        if report.repairsOrder { problems.append(L10n.text("Dateisortierung")) }
        else if report.layoutPlan != nil { problems.append(L10n.text("Containeraufbau")) }
        if !report.romfs.isEmpty { problems.append("RomFS") }
        if report.packages.contains(where: \.changed) { problems.append(L10n.text("Paketidentität")) }
        if report.source?.hasCanonicalUUID == false { problems.append("UUID") }
        if problems.isEmpty { return report.originalError ?? L10n.text("Reparaturvorschau fehlt.") }
        return L10n.text("Bitte zuerst einzeln unter „NUP prüfen und reparieren“ korrigieren.") + " " + problems.joined(separator: ", ")
    }

    private static func preview(_ entry: LibraryEntry, _ report: ArchiveRepairReport) throws -> Item {
        if let problem = report.blockers.first { return Item(entry: entry, state: .failed, detail: problem) }
        let targets = Set(report.metadataRepairs.keys.map(ArchiveRepairTarget.metadata))
        guard let source = report.source, report.repairTargets == targets else {
            return Item(entry: entry, state: .unavailable, detail: structuralIssue(report))
        }
        var notices: [String] = []
        for message in report.applicationWarnings where !notices.contains(message) {
            notices.append(message)
            if notices.count == 3 { break }
        }
        let notice = notices.joined(separator: "\n")
        guard !targets.isEmpty else {
            if !notice.isEmpty { return Item(entry: entry, state: .unavailable, detail: notice) }
            if !report.checkedApplicationData {
                return Item(entry: entry, state: .unavailable, detail: missingEvidence(source))
            }
            return Item(entry: entry, state: .current, detail: "")
        }
        let changes = try report.selectedMetadata(targets)
        try ArchiveEditRequest(metadata: changes).validateImages(in: source)
        let labels: [(UInt16, String.LocalizationValue)] = [
            (2, "NACP"), (3, "Cover"), (4, "Angezeigte Version"), (5, "Titel"),
            (6, "Publisher"), (9, "Sprachtitel"), (10, "Sprach-Cover")
        ]
        let findings = report.packages.filter { changes[$0.id] != nil }
        let fields = labels.compactMap { key, label -> String? in
            guard changes.contains(where: { source.packages[$0.key].metadata[key] != $0.value[key] }) else { return nil }
            let count = findings.reduce(0) { sum, finding in
                switch key {
                case 9: sum + (finding.applicationChanges?.titlesAdded ?? 0)
                case 10: sum + (finding.applicationChanges?.iconsChanged ?? 0)
                default: sum
                }
            }
            return (count > 0 ? "\(count) " : "") + L10n.text(label)
        }
        var details = [L10n.text("\(String(changes.count)) Paket(e)"), fields.joined(separator: ", ")]
        let paths = Set(findings.flatMap(\.evidence).filter { $0.hasPrefix("/") })
        if paths.count == 1, let path = paths.first { details.append(path) }
        if !notice.isEmpty { details.append(notice) }
        return Item(entry: entry, state: .ready, detail: details.filter { !$0.isEmpty }.joined(separator: " · "),
                    approval: try Approval(source, changes: changes))
    }

    static func check(_ entries: [LibraryEntry], context: JobContext) -> Self {
        var seen = Set<URL>()
        let unique = entries.filter { seen.insert($0.url).inserted }
        var batch = Self(total: unique.count)
        for (i, entry) in unique.enumerated() {
            do {
                try context.report(Double(i) / Double(unique.count),
                                   .localized("Datei \(String(i + 1))/\(String(unique.count)): \(entry.name)"), force: true)
                if entry.isOffline {
                    batch.items.append(Item(entry: entry, state: .unavailable, detail: L10n.text("Bibliothek offline. Verbinde das Laufwerk und lies die Bibliothek erneut ein.")))
                    continue
                }
                let item = try autoreleasepool {
                    let report = try ArchiveDiagnosis.inspect(entry.url, context: JobContext(parent: context))
                    return try preview(entry, report)
                }
                batch.items.append(item)
            } catch is CancellationError {
                batch.cancelled = true
                break
            } catch {
                batch.items.append(Item(entry: entry, state: .failed, detail: error.localizedDescription))
            }
        }
        return batch
    }

    struct Result: Sendable {
        var batch: LibraryMetadataBatch
        var updates: [URL: LibraryMetadataResult] = [:]
        var opened: NUPArchive?
    }

    /// Re-read just the requested item. A large library must never retain an
    /// archive and its covers for each row or display unapproved changes.
    static func validatedReport(_ item: Item, context: JobContext) throws -> ArchiveRepairReport {
        let report = try ArchiveDiagnosis.inspect(item.id, context: context)
        let fresh = try preview(item.entry, report)
        if fresh.state == .failed { throw NUPError(fresh.detail) }
        guard item.state == .ready, let previous = item.approval,
              let approval = fresh.approval, approval.matches(previous) else {
            throw NUPError(L10n.text("Die Reparaturvorschau ist veraltet. Bitte erneut prüfen."))
        }
        return report
    }

    func repair(opened: NUPArchive?, context: JobContext) -> Result {
        var result = Result(batch: self)
        let candidates = items.indices.filter { items[$0].state == .ready }
        result.batch.cancelled = false
        for (i, index) in candidates.enumerated() {
            let item = items[index]
            do {
                try context.report(Double(i) / Double(candidates.count),
                                   .localized("Datei \(String(i + 1))/\(String(candidates.count)): \(item.entry.name)"), force: true)
                try autoreleasepool {
                    let job = JobContext(parent: context)
                    let report = try Self.validatedReport(item, context: job)
                    // Do not run any structural, UUID or title-ID repairs here.
                    let targets = Set(report.metadataRepairs.keys.map(ArchiveRepairTarget.metadata))
                    let updated = try ArchiveRepair.apply(report, selection: targets, context: job)
                    var metadata = LibraryMetadataReader.metadata(from: updated.packages, compression: updated.compression)
                    metadata.item.revision = updated.revision
                    metadata.item.archiveHeader = updated.header
                    result.updates[item.id] = metadata
                    if let opened, opened.url.standardizedFileURL == item.id.standardizedFileURL ||
                        (opened.revision.device == updated.revision.device && opened.revision.inode == updated.revision.inode) {
                        result.opened = updated
                    }
                }
                result.batch.items[index].state = .repaired
            } catch {
                let cause = (error as? ArchiveEditFailure)?.underlying ?? error
                if cause is CancellationError {
                    result.batch.cancelled = true
                    break
                }
                result.batch.items[index].state = .failed
                result.batch.items[index].detail = cause.localizedDescription
            }
        }
        return result
    }
}
