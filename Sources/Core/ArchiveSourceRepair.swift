import Foundation

/// A source is evidence for individual file contents only. The damaged
/// container's verified TOC remains authoritative for every logical hash.
struct ArchiveSourceRepair: Sendable {
    enum Issue: Sendable {
        case package, ambiguous, path, size, digest, unreadable

        func title(in language: AppLanguage) -> String {
            switch self {
            case .package: language.text("Paket mit gleicher Titel-ID, Art und Version fehlt")
            case .ambiguous: language.text("Paket nicht eindeutig")
            case .path: language.text("Interner Pfad fehlt")
            case .size: language.text("Dateigröße weicht ab")
            case .digest: language.text("SHA-256 weicht ab")
            case .unreadable: language.text("Quelldaten beschädigt oder nicht lesbar")
            }
        }
    }

    private struct PackageKey: Hashable {
        let title: UInt64
        let kind: UInt8
        let version: UInt32
        init(_ package: NUPPackage) {
            title = package.titleID
            kind = package.kind
            version = package.version
        }
    }

    let reportID: UUID
    let donorURL: URL
    private let donorRevision: FileRevision
    private let donorHeader: Data
    private let replacements: [Int: Int]
    let issues: [Int: Issue]
    let total: Int
    var matched: Int { replacements.count }
    var complete: Bool { total > 0 && total == matched }

    private static var stale: NUPError {
        NUPError(L10n.text("Datei oder Prüfergebnis geändert. Bitte beide NUPs erneut prüfen."))
    }

    private static func checkedSource(_ report: ArchiveRepairReport, context: JobContext) throws -> NUPArchive {
        try context.check()
        guard report.deepInspection, let original = report.source, original.url == report.url,
              let check = report.fileCheck, check.checked == original.files.count,
              check.failed > 0, check.failedIndices.count == check.failed,
              let last = check.failedIndices.last, original.files.indices.contains(last) else { throw stale }
        try ArchiveContentJournal.requireNoPendingChanges(at: original.url)
        let observed = try FileRevision(at: original.url)
        guard observed == original.revision ||
              (original.revision.smbContentID != nil && observed.isSMBRefreshCandidate(from: original.revision))
        else { throw stale }
        // Diagnosis also understands malformed package tables. Never copy one
        // of those permissive snapshots without independently validating it.
        let current = try NUPArchive(url: original.url, context: context,
                                     recoverPendingMetadata: false, validation: .browsing)
        guard current.matchesMetadataSnapshot(original), current.layoutTOC == original.layoutTOC else { throw stale }
        try require(current.hasCanonicalUUID, L10n.text("Bitte zuerst die Container-UUID reparieren und erneut vollständig prüfen."))
        try current.revision.requireCurrent(at: current.url)
        if current.revision != original.revision {
            // This input is known to be damaged. A clean readback is not
            // possible, so confirm exactly the same set of broken files.
            guard current.revision.matchesSMBArchive(original.revision) else { throw stale }
            let input = try regularFile(current.url)
            defer { try? input.close() }
            let fresh = try ArchiveInspection.verifyFiles(in: current, input: input, context: context)
            guard fresh.checked == check.checked, fresh.failedIndices == check.failedIndices else { throw stale }
        }
        return current
    }

    private static func openDonor(_ url: URL, original: NUPArchive, context: JobContext) throws -> NUPArchive {
        try ArchiveContentJournal.requireNoPendingChanges(at: url)
        let other = try FileRevision(at: url)
        try require(original.revision.device != other.device || original.revision.inode != other.inode,
                    L10n.text("Bitte eine andere NUP als Quelle auswählen."))
        let donor = try NUPArchive(url: url, context: context, recoverPendingMetadata: false, validation: .browsing)
        // SMB can refresh cached modification times on first open. Bind the
        // preview to the opened file's revision, keeping the pre-open identity
        // check and requiring an exact revision at every subsequent step.
        guard donor.revision.device == other.device, donor.revision.inode == other.inode else { throw stale }
        try donor.revision.requireCurrent(at: url)
        try require(donor.hasCanonicalUUID, L10n.text("Die Paket-UUID der zweiten NUP ist ungültig."))
        return donor
    }

    // Children are validated and sorted bytewise by the archive reader.
    // Swift String equality alone would also accept Unicode-normalized aliases.
    private static func lookup(_ path: String, in package: NUPPackage, donor: NUPArchive) -> Int? {
        var node = package.root
        for part in path.utf8.split(separator: 47) {
            guard donor.directories.indices.contains(node) else { return nil }
            let children = donor.directories[node].children
            func name(_ child: Int) -> String {
                child < donor.directories.count ? donor.directories[child].name :
                    donor.files[child - donor.directories.count].name
            }
            var lo = 0, hi = children.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if name(children[mid]).utf8.lexicographicallyPrecedes(part) { lo = mid + 1 }
                else { hi = mid }
            }
            guard lo < children.count, name(children[lo]).utf8.elementsEqual(part) else { return nil }
            node = children[lo]
        }
        return node < donor.directories.count ? nil : node - donor.directories.count
    }

    static func prepare(_ report: ArchiveRepairReport, donorURL: URL, context: JobContext) throws -> Self {
        let source = try checkedSource(report, context: context)
        guard let check = report.fileCheck else { throw stale }
        let donor = try openDonor(donorURL, original: source, context: context)
        let input = try regularFile(donorURL)
        defer { try? input.close() }
        guard try FileRevision(handle: input) == donor.revision else { throw stale }
        let packages = Dictionary(grouping: donor.packages, by: PackageKey.init)
        var replacements = [Int: Int](), issues = [Int: Issue]()
        var verified = [UInt64: Bool]()
        let bytes = max(1, check.failedIndices.reduce(0.0) { $0 + Double(source.files[$1].size) })
        context.meter?.begin(bytes: bytes, verification: false, followingBytes: nil, spaceNotice: nil)
        var processed = 0.0
        for (position, index) in check.failedIndices.enumerated() {
            try context.check()
            let file = source.files[index], node = source.directories.count + index
            let message = AppMessage.localized("Prüfe Ersatzdatei \(String(position + 1))/\(String(check.failed)): \(file.name)")
            try context.report(processed / bytes, message)
            defer { processed += Double(file.size) }
            guard let owner = source.packageForNode(node),
                  let parent = source.fileLocation(node: node, package: owner)?.path else { throw stale }
            guard let candidates = packages[PackageKey(source.packages[owner])] else {
                issues[index] = .package
                continue
            }
            guard candidates.count == 1 else { issues[index] = .ambiguous; continue }
            let path = (parent == "/" ? "" : parent) + "/" + file.name
            guard let other = lookup(path, in: candidates[0], donor: donor) else { issues[index] = .path; continue }
            let candidate = donor.files[other]
            guard file.size == candidate.size else { issues[index] = .size; continue }
            guard file.hash == candidate.hash else { issues[index] = .digest; continue }
            // Matching tables are insufficient. Read and hash the actual
            // logical payload, once per physical extent, before offering Save.
            if verified[candidate.offset] == nil {
                var consumed = 0.0
                do {
                    try StreamCodec.consume(candidate, input: input, context: context) { chunk in
                        consumed += Double(chunk.count)
                        context.meter?.record(chunk.count)
                        try context.report((processed + consumed) / bytes, message)
                    }
                    verified[candidate.offset] = true
                } catch is CancellationError { throw CancellationError() }
                catch {
                    if TransferRetry.transient(error, paths: [donorURL]) { throw error }
                    verified[candidate.offset] = false
                }
            }
            if verified[candidate.offset] == true { replacements[index] = other }
            else { issues[index] = .unreadable }
        }
        try context.check()
        try source.revision.requireCurrent(at: source.url)
        try donor.revision.requireCurrent(at: donorURL)
        guard try FileRevision(handle: input) == donor.revision else { throw stale }
        return Self(reportID: report.id, donorURL: donorURL, donorRevision: donor.revision,
                    donorHeader: donor.header, replacements: replacements, issues: issues, total: check.failed)
    }

    /// Write an independent NUP. Intact compressed blocks are copied verbatim.
    /// Only a replacement stored using a different codec needs re-encoding.
    func save(_ report: ArchiveRepairReport, to destination: URL, context: JobContext,
              publication: ConversionPublication? = nil) throws -> NUPArchive {
        guard report.id == reportID, complete else { throw Self.stale }
        try require(destination.isFileURL && destination.pathExtension.lowercased() == "nup",
                    L10n.text("Bitte einen neuen Dateinamen mit der Endung .nup wählen."))
        try requireNewDestination(destination)
        try ArchiveContentJournal.requireNoPendingChanges(at: destination)
        let source = try Self.checkedSource(report, context: context)
        let donor = try Self.openDonor(donorURL, original: source, context: context)
        guard donor.revision == donorRevision || donor.revision.matchesSMBArchive(donorRevision),
              donor.header == donorHeader,
              let check = report.fileCheck, check.failedIndices == IndexSet(replacements.keys) else { throw Self.stale }
        let input = try regularFile(source.url)
        defer { try? input.close() }
        let other = try regularFile(donorURL)
        defer { try? other.close() }
        func validateInputs() throws {
            try context.check()
            try ArchiveContentJournal.requireNoPendingChanges(at: source.url)
            try ArchiveContentJournal.requireNoPendingChanges(at: donorURL)
            try source.revision.requireCurrent(at: source.url)
            try donor.revision.requireCurrent(at: donorURL)
            guard try FileRevision(handle: input) == source.revision,
                  try FileRevision(handle: other) == donor.revision else { throw Self.stale }
        }
        try validateInputs()
        if donor.revision != donorRevision {
            // Only the approved replacement extents are evidence. A second
            // NUP can itself contain unrelated broken files.
            var verified = Set<UInt64>()
            for (position, index) in check.failedIndices.enumerated() {
                try context.check()
                guard let replacement = replacements[index], donor.files.indices.contains(replacement) else { throw Self.stale }
                let file = donor.files[replacement]
                if file.size > 0 && !verified.insert(file.offset).inserted { continue }
                try context.report(0, .localized("Prüfe Ersatzdatei \(String(position + 1))/\(String(check.failed)): \(file.name)"))
                try StreamCodec.consume(file, input: other, context: context)
            }
            try validateInputs()
        }
        var toc = try source.orderedTOC(context: context)
        let blob = try aligned(128 + UInt64(toc.count))
        let fileStart = 48 + source.packages.count * 64 + source.directories.count * 24
        let metadata = source.packages.reduce(UInt64(0)) { $0 + UInt64($1.metaSize) }
        var allocations = [(UInt64, Bool)]()
        var offsets = Set<UInt64>()
        for (index, file) in source.files.enumerated() {
            if index % 4096 == 0 { try context.check() }
            if file.size > 0 && !offsets.insert(file.offset).inserted { continue }
            if let replacement = replacements[index] {
                guard donor.files.indices.contains(replacement) else { throw Self.stale }
                let from = donor.files[replacement]
                guard file.size == from.size && file.hash == from.hash else { throw Self.stale }
                allocations.append(file.codec == from.codec ? (from.storedSize, true) : (file.size, file.codec == 0))
            } else { allocations.append((file.storedSize, true)) }
        }
        let space = try OutputSpace(prefix: blob, metadata: metadata, payloads: allocations)
        let bytes = max(1, allocations.reduce(0.0) { $0 + Double($1.0) })
        let monitor = try space.prepare(target: destination, bytes: bytes, verification: true, context: context)
        let writer = try NUPOutput(target: destination, publication: publication)
        defer { writer.close() }
        try writer.reservePrefix(blob)
        let output = writer.output
        var written = [UInt64: NUPFile]()
        var processed = 0.0
        for (index, file) in source.files.enumerated() {
            try context.check()
            guard file.size > 0 else { continue }
            let encoded: NUPFile
            if let shared = written[file.offset] {
                encoded = shared
            } else {
                let replacement = replacements[index]
                let handle = replacement == nil ? input : other
                let from = replacement.map { donor.files[$0] } ?? file
                let message = replacement == nil ? AppMessage.localized("Kopiere intakte Datei \(file.name)") :
                    .localized("Ersetze beschädigte Datei \(file.name)")
                func advance(_ count: Int) throws {
                    processed += Double(count)
                    context.meter?.record(count)
                    try monitor?.advance(count)
                    try context.report(0.85 * processed / bytes, message)
                }
                let cursor = try output.offset(), start = try aligned(cursor)
                try context.write(Data(count: Int(start - cursor)), to: output)
                if from.codec == file.codec {
                    try handle.seek(toOffset: from.offset)
                    var remaining = from.storedSize
                    while remaining > 0 {
                        try context.check()
                        let count = Int(min(remaining, UInt64(StreamCodec.chunkSize)))
                        try autoreleasepool {
                            let data = try readExactly(handle, count)
                            try context.network?.charge(handle, count: count, context: context)
                            try context.write(data, to: output)
                        }
                        remaining -= UInt64(count)
                        try advance(count)
                    }
                    var copied = from
                    copied.offset = start
                    encoded = copied
                } else {
                    guard let codec = NUPCompressionCodec(rawValue: file.codec) else { throw Self.stale }
                    encoded = try ArchiveFileCompressor.encode(from, input: handle, output: output,
                        codec: codec, level: 3, context: context, progress: advance)
                }
                written[file.offset] = encoded
            }
            let at = fileStart + index * 80
            // Keep the original logical length, digest, name and package.
            toc.put(encoded.offset, at: at + 16, width: 8)
            toc.put(encoded.storedSize, at: at + 24, width: 8)
            toc.put(UInt64(encoded.codec), at: at + 64, width: 1)
        }
        try monitor?.checkMetadata()
        try validateInputs()
        let result = try source.previewCopy(input: input, writer: writer, toc: &toc, blob: blob, context: context)
        try require(result.files.count == source.files.count && result.packages.count == source.packages.count &&
                    zip(result.files, source.files).allSatisfy { $0.size == $1.size && $0.hash == $1.hash },
                    L10n.text("Die Ausgabe stimmt nicht mit den geprüften Daten überein."))
        _ = try ArchiveInspection.verifyFiles(in: result, input: output, context: context, creating: writer)
        try validateInputs()
        let published = try writer.publish(result, context: context, recheck: validateInputs)
        if let history = context.history {
            let detail = L10n.text("Aus zweiter NUP wiederhergestellte Dateien · \(String(matched))") +
                " · " + source.url.lastPathComponent + " ← " + donorURL.lastPathComponent
            history.record(.init(kind: .repair, url: published.url, detail: detail))
            history.record(.init(kind: .verified, url: published.url, detail: "SHA-256"))
        }
        return published
    }
}
