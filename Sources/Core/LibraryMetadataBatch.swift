import Foundation
import CryptoKit

/// Only keep a small description of each preview. Even a single archive's
/// file table and language artwork can occupy hundreds of megabytes.
struct LibraryMetadataBatch: Sendable {
    enum Field: CaseIterable, Hashable, Sendable {
        case title, publisher, version, cover, nacp

        func label(_ language: AppLanguage) -> String {
            switch self {
            case .title: language.text("Titel")
            case .publisher: language.text("Publisher")
            case .version: language.text("Angezeigte Version")
            case .cover: language.text("Cover")
            case .nacp: "NACP"
            }
        }

        fileprivate var tags: [UInt16] {
            switch self {
            case .title: [5, 9]
            case .publisher: [6]
            case .version: [4]
            case .cover: [3, 10]
            case .nacp: [2]
            }
        }
    }

    enum Policy: Sendable, Equatable {
        case missing(Set<Field>)
        case full
        static let standard = Self.missing(Set(Field.allCases))

        /// Project the verified proposal onto the original records, never the
        /// reverse. A legacy field mapping is indivisible and requires opt-in.
        func projected(_ report: ArchiveRepairReport) throws -> ArchiveRepairReport {
            guard case let .missing(fields) = self, let source = report.source else { return report }
            var result = report
            result.metadataRepairs = [:]
            guard !fields.isEmpty, !source.packages.contains(where: ArchiveMetadataEvidence.isCandidate) else {
                return result
            }
            // A new base icon could hide a custom update or language icon.
            let hasArtwork = source.packages.contains {
                $0.metadata[3]?.isEmpty == false || $0.metadata[10]?.isEmpty == false
            }
            let tags = fields.filter { $0 != .cover || !hasArtwork }.flatMap(\.tags)
            for (index, proposal) in report.metadataRepairs {
                let old = source.packages[index].metadata
                var next = old
                for key in tags {
                    guard let bytes = proposal[key], !bytes.isEmpty, bytes != old[key] else { continue }
                    if old[key]?.isEmpty != false {
                        next[key] = bytes
                    } else if key == 9, let existing = old[key] {
                        let titles = try MetadataCodec.localized(existing)
                        let additions = try MetadataCodec.localized(bytes).filter { titles[$0.key] == nil }
                        // Keep the original language bytes (including tag spelling) intact.
                        if !additions.isEmpty { next[key] = existing + (try MetadataCodec.localizedData(additions)) }
                    }
                }
                if next != old { result.metadataRepairs[index] = next }
            }
            return result
        }
    }

    enum State: Sendable {
        case current, unavailable, ready, repaired, failed
    }

    struct Item: Identifiable, Sendable {
        let entry: LibraryEntry
        var id: URL { entry.url }
        var state: State
        var detail: String
        fileprivate var approval: Approval?
        fileprivate var missing: Set<Field> = []
        fileprivate var advice = ""

        func eligible(for policy: Policy) -> Bool {
            guard state == .ready else { return false }
            if case let .missing(fields) = policy { return !fields.isDisjoint(with: missing) }
            return true
        }

        func detail(for policy: Policy, language: AppLanguage) -> String {
            guard state == .ready, case let .missing(fields) = policy else { return detail }
            let names = Field.allCases.filter { missing.contains($0) && fields.contains($0) }
                .map { $0.label(language) }.joined(separator: ", ")
            let summary = if !names.isEmpty { names }
                else if missing.isEmpty { language.text("Nur bei vollständiger Reparatur ändern.") }
                else { language.text("Keine der gewählten Angaben fehlt.") }
            return advice.isEmpty ? summary : summary + " · " + advice
        }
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
            (revision == previous.revision || revision.differsOnlyInChangeTime(from: previous.revision) ||
                revision.matchesSMBArchive(previous.revision))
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
        let additions = try Policy.standard.projected(report).metadataRepairs
        let missing = Set(Field.allCases.filter { field in
            additions.contains { index, records in
                field.tags.contains { records[$0] != source.packages[index].metadata[$0] }
            }
        })
        var advice: [String] = []
        let paths = Set(findings.flatMap(\.evidence).filter { $0.hasPrefix("/") })
        if paths.count == 1, let path = paths.first { advice.append(path) }
        if !notice.isEmpty { advice.append(notice) }
        let details = [L10n.text("\(String(changes.count)) Paket(e)"), fields.joined(separator: ", ")] + advice
        return Item(entry: entry, state: .ready, detail: details.filter { !$0.isEmpty }.joined(separator: " · "),
                    approval: try Approval(source, changes: changes), missing: missing, advice: advice.joined(separator: " · "))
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
    static func validatedReport(_ item: Item, policy: Policy = .standard, context: JobContext) throws -> ArchiveRepairReport {
        let report = try ArchiveDiagnosis.inspect(item.id, context: context)
        let fresh = try preview(item.entry, report)
        if fresh.state == .failed { throw NUPError(fresh.detail) }
        guard item.eligible(for: policy), let previous = item.approval,
              let approval = fresh.approval, approval.matches(previous) else {
            throw NUPError(L10n.text("Die Reparaturvorschau ist veraltet. Bitte erneut prüfen."))
        }
        if approval.revision != previous.revision && approval.revision.matchesSMBArchive(previous.revision) {
            let verified = try previous.revision.revalidated(at: item.id, context: context)
            try require(verified == approval.revision, L10n.text("Die Reparaturvorschau ist veraltet. Bitte erneut prüfen."))
        }
        let projected = try policy.projected(report)
        try require(!projected.metadataRepairs.isEmpty, L10n.text("Keine Änderung"))
        return projected
    }

    func repair(opened: NUPArchive?, selected: Set<URL>? = nil, policy: Policy = .standard, context: JobContext) -> Result {
        var result = Result(batch: self)
        let candidates = items.indices.filter { items[$0].eligible(for: policy) && selected?.contains(items[$0].id) != false }
        result.batch.cancelled = false
        for (i, index) in candidates.enumerated() {
            let item = items[index]
            do {
                try context.report(Double(i) / Double(candidates.count),
                                   .localized("Datei \(String(i + 1))/\(String(candidates.count)): \(item.entry.name)"), force: true)
                try autoreleasepool {
                    let job = JobContext(parent: context)
                    let report = try Self.validatedReport(item, policy: policy, context: job)
                    // Do not run any structural, UUID or title-ID repairs here.
                    let targets = Set(report.metadataRepairs.keys.map(ArchiveRepairTarget.metadata))
                    let updated = try ArchiveRepair.apply(report, selection: targets, metadataPolicy: policy, context: job)
                    var metadata = LibraryMetadataReader.metadata(from: updated.packages, compression: updated.compression)
                    metadata.item.revision = updated.revision
                    metadata.item.archiveHeader = updated.header
                    result.updates[item.id] = metadata
                    if let opened, opened.url.standardizedFileURL == item.id.standardizedFileURL ||
                        (opened.revision.device == updated.revision.device && opened.revision.inode == updated.revision.inode) {
                        result.opened = updated
                    }
                }
                result.batch.items[index].detail = item.detail(for: policy, language: L10n.language)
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
