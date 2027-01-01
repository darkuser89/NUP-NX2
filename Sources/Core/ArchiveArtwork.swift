import Foundation

/// Images are retained only during a user-requested preview. The empty tag
/// denotes the package cover, never a file-system path or a language.
struct ArchiveArtwork: Sendable {
    struct Picture: Identifiable, Sendable {
        enum Source: Sendable { case draft, game, donor }
        let tag: String
        let bytes: Data
        let thumbnail: Data
        let dimensions: String
        let source: Source
        var id: String { "\(source)-\(tag)" }
    }

    let snapshot: UUID
    let package: Int
    let pictures: [Picture]
    let notice: String?
    private let baseline: [UInt16: Data]?

    private static var mismatch: String {
        L10n.text("Die Titel-ID stimmt nicht eindeutig überein. Wähle einen Dump desselben Spiels mit derselben Titel-ID.")
    }

    /// Trust exact nonzero program IDs only. A shared name, a family ID, the
    /// DLC's parent ID or a guessed ID in a folder name is not sufficient.
    private static func matching(_ packages: [NUPPackage], target: NUPPackage) throws -> NUPPackage {
        var options = packages.filter { $0.titleID == target.titleID && $0.kind <= 1 }
        if options.contains(where: { $0.kind == target.kind }) { options.removeAll { $0.kind != target.kind } }
        guard let package = options.max(by: { $0.version < $1.version }),
              options.count(where: { $0.version == package.version }) == 1,
              !ArchiveMetadataEvidence.isCandidate(package) else { throw NUPError(mismatch) }
        return package
    }

    private static func verifyID(_ package: NUPPackage, in archive: NUPArchive, context: JobContext) throws {
        try require(package.kind <= 1 && package.titleID != 0 && !ArchiveMetadataEvidence.isCandidate(package), mismatch)
        if let npdm = package.metadata[1] {
            try require(try ArchivePackageEvidence.programID(npdm) == package.titleID, mismatch)
        }
        let directory = package.exefs ?? package.root
        for node in archive.directories[directory].children where node >= archive.directories.count {
            let file = archive.files[node - archive.directories.count]
            guard file.name == "main.npdm" else { continue }
            try require(file.size <= 4 << 20 && file.storedSize <= 8 << 20, mismatch)
            let input = try regularFile(archive.url)
            defer { try? input.close() }
            try require(try FileRevision(handle: input) == archive.revision, mismatch)
            var data = Data()
            try StreamCodec.consume(file, input: input, context: context) { data.append($0) }
            try require(try ArchivePackageEvidence.programID(data) == package.titleID, mismatch)
            if let embedded = package.metadata[1] {
                try require(embedded == data, L10n.text("NPDM im Dateibaum und Metadaten-TLV widersprechen sich."))
            }
        }
    }

    private static func originals(_ package: NUPPackage, in archive: NUPArchive, context: JobContext) throws -> [String: Data] {
        let sources = try ArchiveApplicationSource.index(in: archive, context: context, only: package.id)
        guard let source = sources[package.id] else { return [:] }
        let input = try regularFile(archive.url)
        defer { try? input.close() }
        try require(try FileRevision(handle: input) == archive.revision, L10n.text("Die NUP wurde verändert. Bitte erneut öffnen."))
        var budget = ArchiveApplicationSource.readLimit
        let (control, _) = try source.read(archive, package: package, input: input, budget: &budget, context: context)
        var icons = control.icons.localized
        icons[""] = control.icons.cover(for: control.primaryLanguage)
        return icons
    }

    private static func stored(_ draft: ArchivePackageDraft) -> [String: Data] {
        var icons = [String: Data]()
        if let icon = draft.icon, !icon.isEmpty { icons[""] = icon }
        for entry in draft.localized where !entry.tag.isEmpty {
            if let data = entry.icon, !data.isEmpty { icons[entry.tag] = data }
        }
        return icons
    }

    private static func donated(_ url: URL, archive: NUPArchive, target: NUPPackage, context: JobContext) throws -> [String: Data] {
        try context.check()
        if DumpDiscovery.isDirectory(url) {
            let dump = try DumpDiscovery.discover(url, options: .init(), context: context)
            let package = try matching(dump.map(\.record), target: target)
            guard let npdm = package.metadata[1], try ArchivePackageEvidence.programID(npdm) == target.titleID
            else { throw NUPError(mismatch) }
            for (path, revision) in dump[package.id].metadataSources { try revision.requireCurrent(at: path) }
            return stored(ArchivePackageDraft(package))
        }
        try ArchiveRepairJournal.requireNoPendingChanges(at: url)
        let other = try NUPArchive(url: url, context: context, recoverPendingMetadata: false)
        try require(other.revision.device != archive.revision.device || other.revision.inode != archive.revision.inode,
                    L10n.text("Bitte eine andere NUP auswählen."))
        let package = try matching(other.packages, target: target)
        try verifyID(package, in: other, context: context)
        let game = try originals(package, in: other, context: context)
        let draft = ArchivePackageDraft(package)
        if let notice = draft.decodingNotice { throw NUPError(notice) }
        try require(draft.localized.allSatisfy { $0.language == $0.tag },
                    L10n.text("Ungültiges Sprachkürzel."))
        var images = stored(draft)
        images.merge(game) { _, original in original }
        try other.revision.requireCurrent(at: url)
        return images
    }

    static func preview(archive: NUPArchive, draft: ArchivePackageDraft, donor: URL?,
                        context: JobContext = JobContext()) throws -> Self {
        let package = draft.original
        try context.check()
        let archive = try archive.refreshedSMBSource(context: context)
        try require(archive.packages.indices.contains(package.id) &&
                    ArchivePackageIdentity(archive.packages[package.id]) == ArchivePackageIdentity(package) &&
                    archive.packages[package.id].metadata == package.metadata, mismatch)
        let existing = stored(draft)
        var local = [String: Data]()
        var notice = draft.decodingNotice
        do {
            try ArchiveRepairJournal.requireNoPendingChanges(at: archive.url)
            try archive.revision.requireCurrent(at: archive.url)
            local = try originals(package, in: archive, context: context)
        } catch is CancellationError { throw CancellationError() }
        catch {
            if donor != nil { throw error }
            notice = error.localizedDescription
        }
        var images: [Picture] = []
        func add(_ tag: String, _ bytes: Data, _ source: Picture.Source) throws {
            try context.check()
            guard let size = LibraryMetadataReader.imageSize(bytes),
                  let thumbnail = LibraryMetadataReader.makeThumbnail(bytes) else {
                notice = L10n.text("Einige Original-Icons sind nicht lesbar.")
                return
            }
            images.append(Picture(tag: tag, bytes: bytes, thumbnail: thumbnail, dimensions: size.label, source: source))
        }
        var baseline: [UInt16: Data]?
        if let donor {
            try verifyID(package, in: archive, context: context)
            if let warning = draft.decodingNotice ?? draft.validationError { throw NUPError(warning) }
            baseline = try draft.metadata()
            let external = try donated(donor, archive: archive, target: package, context: context)
            let tags = Set(external.keys).union(local.keys).subtracting(existing.keys)
            for tag in tags.sorted() {
                if let original = local[tag] { try add(tag, original, .game) }
                else if let image = external[tag] { try add(tag, image, .donor) }
            }
            try archive.revision.requireCurrent(at: archive.url)
        } else {
            for tag in Set(existing.keys).union(local.keys).sorted() {
                if let image = existing[tag] { try add(tag, image, .draft) }
                if let image = local[tag], existing[tag] != image { try add(tag, image, .game) }
            }
        }
        return Self(snapshot: archive.snapshotID, package: package.id, pictures: images, notice: notice, baseline: baseline)
    }

    func apply(_ selected: Set<String>, to draft: inout ArchiveEditDraft) throws {
        guard snapshot == draft.archive.snapshotID, draft.archive.permitsEditing, draft.packages.indices.contains(package),
              let baseline, try draft.packages[package].metadata() == baseline else {
            throw NUPError(L10n.text("Die Reparaturvorschau ist veraltet. Bitte erneut prüfen."))
        }
        var candidate = draft.packages[package]
        let before = Self.stored(candidate)
        var budget = MetadataTransaction.metadataLimit
        for item in pictures where selected.contains(item.tag) && before[item.tag] == nil {
            budget -= item.bytes.count
            try require(budget >= 0, L10n.text("Metadaten überschreiten das Paketlimit."))
            if item.tag.isEmpty { candidate.icon = item.bytes }
            else if let i = candidate.localized.firstIndex(where: { $0.tag == item.tag }) {
                candidate.localized[i].icon = item.bytes
            } else { candidate.localized.append(LocalizedEntry(language: item.tag, icon: item.bytes)) }
        }
        let fields = try candidate.metadata()
        // Serializing a language list must never normalize unrelated text
        // records as a side effect of importing artwork.
        try require(fields.filter { $0.key != 3 && $0.key != 10 } ==
                    baseline.filter { $0.key != 3 && $0.key != 10 },
                    L10n.text("Ungültiges Sprachkürzel."))
        try require(fields.values.reduce(0) { $0 + 8 + $1.count } <= MetadataTransaction.metadataLimit,
                    L10n.text("Metadaten überschreiten das Paketlimit."))
        draft.packages[package] = candidate
    }
}
