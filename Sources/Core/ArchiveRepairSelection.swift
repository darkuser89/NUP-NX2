import Foundation

enum ArchiveRepairTarget: Hashable, Sendable {
    case package(Int), metadata(Int), romfs(Int), uuid, layout
}

extension ArchiveRepairReport {
    var repairTargets: Set<ArchiveRepairTarget> {
        if layoutPlan != nil { return [.layout] }
        var targets = Set(packages.filter(\.changed).map { ArchiveRepairTarget.package($0.id) })
        targets.formUnion(metadataRepairs.keys.map(ArchiveRepairTarget.metadata))
        targets.formUnion(romfs.map { .romfs($0.id) })
        // A UUID update caused by selected package edits is automatic, not an
        // independent switch that could leave inconsistent container metadata.
        if let source, !source.hasCanonicalUUID {
            targets.insert(.uuid)
        }
        return targets
    }

    func selectedMetadata(_ selection: Set<ArchiveRepairTarget>, current: NUPArchive? = nil) throws -> [Int: [UInt16: Data]] {
        let changes = metadataRepairs.filter { selection.contains(.metadata($0.key)) }
        try require(scope == .full && canRepair && !changes.isEmpty && changes.count == selection.count,
                    L10n.text("Bitte sicher reparierbare Befunde auswählen."))
        guard let source else { throw NUPError(L10n.text("Reparaturvorschau fehlt.")) }
        if let current {
            try require(current.matchesMetadataSnapshot(source), L10n.text("Die Reparaturvorschau ist veraltet. Bitte erneut prüfen."))
            try current.revision.requireCurrent(at: url)
        } else if try FileRevision(at: url) != source.revision {
            // The selection can be validated again while the sheet is open.
            // Use the editor's read-only recheck before enabling the button.
            let input = try regularFile(url)
            defer { try? input.close() }
            _ = try source.metadataSaveRevision(file: input, context: JobContext())
        }
        return changes
    }

    func selectedLayout(_ selection: Set<ArchiveRepairTarget>, context: JobContext = JobContext()) throws -> ArchiveRepairLayout {
        try require(metadataRepairs.isEmpty && canRepair && !selection.isEmpty && selection.isSubset(of: repairTargets), L10n.text("Bitte sicher reparierbare Befunde auswählen."))
        guard let source = try source?.refreshedSMBSource(context: context) else {
            throw NUPError(L10n.text("Reparaturvorschau fehlt."))
        }
        if let layoutPlan {
            try require(selection == [.layout], L10n.text("Containeraufbau muss als vollständige Korrektur ausgewählt werden."))
            try source.revision.requireCurrent(at: url)
            return ArchiveRepairLayout(header: layoutPlan.header, toc: layoutPlan.toc)
        }
        var toc = source.toc
        for finding in packages where selection.contains(.package(finding.id)) {
            finding.proposed.put(into: &toc, package: finding.id)
        }
        for finding in romfs where selection.contains(.romfs(finding.id)) {
            finding.put(into: &toc, packages: source.packages.count)
        }
        var header = source.header
        header.put(toc.sha256, at: 24); header.put(try ArchiveDiagnosis.uuid(toc: toc), at: 80)
        let layout = ArchiveRepairLayout(header: header, toc: toc)
        do {
            _ = try NUPArchive(url: url, context: context, recoverPendingMetadata: false, repairLayout: layout)
        } catch is CancellationError { throw CancellationError() }
        catch { throw NUPError(L10n.text("Diese Befunde müssen zusammen repariert werden. Auswahl ergänzen: \(String(describing: error.localizedDescription))")) }
        try source.revision.requireCurrent(at: url)
        return layout
    }
}
