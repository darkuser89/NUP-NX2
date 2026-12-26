import Foundation

/// Older writers started at tag 0. Some editors then rewrote only the three
/// display strings at 4...6. Never infer the layout from tag 0 alone.
enum ArchiveMetadataEvidence {
    static func isCandidate(_ package: NUPPackage) -> Bool {
        let fields = package.metadata
        guard let first = fields[0], let second = fields[1], second.count == ApplicationControl.size,
              first.starts(with: "META".utf8) else { return false }
        return (try? ArchivePackageEvidence.programID(first)) != nil &&
            (try? ArchivePackageEvidence.programID(second)) == nil
    }

    static func supplement(_ old: ArchivePackageDraft, from control: ApplicationControl) throws
        -> ([UInt16: Data], ApplicationMetadataChanges)? {
        // Never interpret an unverified legacy layout as standard records.
        let package = old.original
        guard !isCandidate(package) else { return nil }
        var draft = old
        guard draft.importApplicationData(control, fromPackage: true) else { return nil }
        let fields = try draft.metadata()
        guard fields != package.metadata else { return nil }
        var changes = ApplicationMetadataChanges()
        if old.icon != draft.icon {
            changes.oldCover = old.icon.flatMap(LibraryMetadataReader.imageSize)
            changes.newCover = draft.icon.flatMap(LibraryMetadataReader.imageSize)
        }
        let previous = Dictionary(uniqueKeysWithValues: old.localized.map { ($0.language, $0) })
        for entry in draft.localized {
            let prior = previous[entry.language]
            if !entry.title.isEmpty && (prior?.title.isEmpty ?? true) { changes.titlesAdded += 1 }
            if entry.icon != prior?.icon { changes.iconsChanged += 1 }
        }
        return (fields, changes)
    }

    /// The caller has verified the package's own main.npdm and its program ID.
    static func corrected(_ package: NUPPackage, npdm: Data, context: JobContext) throws -> [UInt16: Data] {
        let fields = package.metadata
        let unclear = L10n.text("Die Metadaten lassen sich nicht eindeutig zuordnen. Die Originalwerte bleiben erhalten.")
        guard fields[0] == npdm, let nacp = fields[1], fields[10] == nil else { throw NUPError(unclear) }
        let control = try ApplicationControl(nacp, preferredLanguages: [])
        let text = LibraryMetadataReader.readableText
        let fourth = text(fields[4])
        let duplicateVersion = fields[3] != nil && fields[3] == fields[4]
        let hybrid = duplicateVersion || (fields[3] == nil && fourth == control.displayVersion)
        if hybrid {
            try require(fourth != nil && (fourth == control.displayVersion ||
                text(fields[5]).map(control.titles.values.contains) == true), unclear)
            try require(fields[6] == nil || text(fields[6]) != nil, unclear)
        } else {
            // A different value at 4 could also be a conflicting version.
            // Only move it to the title slot when corroborated by the NACP.
            if fields[4] != nil {
                try require(fourth.map(control.titles.values.contains) == true, unclear)
            } else if fields[5] != nil {
                try require(text(fields[5]) == control.publisher, unclear)
            }
            try require(fields[6] == nil || fields[6]?.count == 32, unclear)
        }
        try require(fields[3] == nil || text(fields[3]) != nil, unclear)
        try require(fields[5] == nil || text(fields[5]) != nil, unclear)
        // A 32-byte field at 7 may already be a build ID.
        try require(fields[7] == nil || (fields[7]?.count != 32 && text(fields[7]) != nil), unclear)

        if let cover = fields[2] {
            try require(LibraryMetadataReader.makeThumbnail(cover) != nil, unclear)
        }
        if let titles = fields[8] {
            for value in try MetadataCodec.localized(titles).values {
                try context.check()
                try require(text(value) != nil, unclear)
            }
        }
        if let icons = fields[9] {
            for value in try MetadataCodec.localized(icons).values {
                try context.check()
                try require(LibraryMetadataReader.makeThumbnail(value) != nil, unclear)
            }
        }

        // Copy payloads byte for byte, including unknown extension records.
        // Only the duplicate version is redundant in the mixed layout.
        var result = fields.filter { $0.key > 10 }
        result[1] = npdm
        result[2] = nacp
        result[3] = fields[2]
        result[4] = hybrid ? fields[4] : fields[3]
        result[5] = hybrid ? fields[5] : fields[4]
        result[6] = hybrid ? fields[6] : fields[5]
        if !hybrid { result[7] = fields[6] }
        result[8] = fields[7]
        result[9] = fields[8]
        result[10] = fields[9]
        return result
    }
}

enum ArchiveValidation: Sendable { case strict, browsing, packageDiagnosis }

/// Preview a repair or a pending network conversion before committing the header.
/// The parser still validates the hash, all bounds, trees, metadata and data regions.
struct ArchiveRepairLayout: Sendable {
    let header: Data
    let toc: Data
}

struct ArchivePackageIdentity: Equatable, Sendable {
    var titleID: UInt64
    var version: UInt32
    var kind: UInt8
    var flags: UInt8
    init(_ package: NUPPackage) {
        titleID = package.titleID; version = package.version; kind = package.kind; flags = package.flags
    }
    var title: String { String(format: "%016llX", titleID) }
    func kindName(in language: AppLanguage) -> String { NUPPackage.kindName(kind, in: language) }
    var versionText: String { "\(version) (\(version >> 16).\((version >> 8) & 255).\(version & 255))" }
    func put(into toc: inout Data, package: Int) {
        let at = 48 + package * 64
        toc.put(titleID, at: at, width: 8); toc.put(UInt64(version), at: at + 20, width: 4)
        toc.put(UInt64(kind), at: at + 24, width: 1); toc.put(UInt64(flags), at: at + 25, width: 1)
    }
}

enum ArchivePackageEvidence {
    struct CNMT: Equatable {
        let id: UInt64
        let version: UInt32
        let kind: UInt8
        let application: UInt64?
    }

    static func programID(_ data: Data) throws -> UInt64 {
        try require(data.count >= 128 && data.prefix(4) == Data("META".utf8), L10n.text("NPDM hat keinen gültigen META-Header."))
        let offset = try integer(data.uint(0x70, 4)), size = try integer(data.uint(0x74, 4))
        try require(offset >= 128 && size >= 0x40 && offset <= data.count && size <= data.count - offset,
                    L10n.text("ACI0-Bereich der NPDM ist ungültig."))
        try require(try data.bytes(offset, 4) == Data("ACI0".utf8), L10n.text("ACI0-Kennung fehlt am deklarierten NPDM-Offset."))
        let id = try data.uint(offset + 16, 8)
        try require(id != 0, L10n.text("Die NPDM enthält keine Programm-ID."))
        return id
    }

    static func cnmt(_ data: Data) throws -> CNMT {
        try require(data.count >= 32, L10n.text("CNMT-Header ist abgeschnitten."))
        let id = try data.uint(0, 8), version = UInt32(try data.uint(8, 4)), type = try data.uint(12, 1)
        let extended = try integer(data.uint(14, 2)), contents = try integer(data.uint(16, 2)), metas = try integer(data.uint(18, 2))
        try require(id != 0 && extended <= data.count - 32, L10n.text("Ungültiger CNMT-Erweiterungsheader."))
        let minimum = 32 + extended + contents * 56 + metas * 16
        try require(minimum <= data.count, L10n.text("CNMT-Inhaltstabelle ist abgeschnitten."))
        let kind: UInt8, application: UInt64?
        switch type {
        case 0x80:
            try require(extended >= 16, L10n.text("Application-CNMT-Erweiterung fehlt."))
            kind = 0; application = id
        case 0x81:
            try require(extended >= 24, L10n.text("Patch-CNMT-Erweiterung fehlt."))
            kind = 1; application = try data.uint(32, 8)
            let extra = try integer(data.uint(44, 4))
            try require(extra <= data.count - minimum, L10n.text("CNMT-Patchdaten sind abgeschnitten."))
            let (patch, overflow) = application!.addingReportingOverflow(0x800)
            try require(application != 0 && !overflow && id == patch, L10n.text("Patch-ID und Anwendungs-ID widersprechen sich."))
        case 0x82:
            try require(extended >= 16, L10n.text("DLC-CNMT-Erweiterung fehlt."))
            kind = 2; application = try data.uint(32, 8)
            try require(application != 0, L10n.text("DLC-Anwendungs-ID fehlt."))
        default: throw NUPError(L10n.text("CNMT-Typ \(String(describing: type)) wird nicht automatisch umgedeutet."))
        }
        return CNMT(id: id, version: version, kind: kind, application: application)
    }
}
