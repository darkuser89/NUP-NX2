import Foundation
import Darwin

/// Write to a sibling first. Neither a cancelled export nor an existing file
/// (including the source NUP) may be replaced by a partial report or image.
enum ExchangeOutput {
    static func write(to destination: URL, _ body: (FileHandle) throws -> Void) throws {
        try requireNewDestination(destination)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".nup-export-\(UUID().uuidString).partial")
        let fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try body(handle)
            try handle.synchronize()
            try handle.close()
            try publishFile(temporary, to: destination)
        } catch {
            try? handle.close()
            unlink(temporary.path)
            throw error
        }
    }
}

/// A portable, editable description of one package. Never serialize raw
/// control records, payload data, unknown TLVs or artwork into the JSON.
struct MetadataExchange: Codable, Sendable {
    struct Title: Codable, Sendable {
        let language: String
        let title: String
    }

    let format: Int
    let titleID: String
    let packageKind: UInt8
    let internalVersion: UInt32
    let title: String
    let publisher: String
    let displayVersion: String
    let source: String
    let buildID: String
    let titles: [Title]

    private static let limit = 1024 * 1024

    init(_ draft: ArchivePackageDraft) throws {
        if let error = draft.validationError ?? draft.decodingNotice { throw NUPError(error) }
        format = 1
        titleID = draft.original.titleIDString
        packageKind = draft.original.kind
        internalVersion = draft.original.version
        title = draft.name
        publisher = draft.publisher
        displayVersion = draft.displayVersion
        source = draft.source
        buildID = draft.buildID
        titles = draft.localized.compactMap { $0.title.isEmpty ? nil : Title(language: $0.tag, title: $0.title) }
        try validate()
    }

    private func validate() throws {
        try require(format == 1 && titles.count <= 256, L10n.text("Unbekanntes Metadatenformat oder mehr als 256 Sprachen."))
        let all = [title, publisher, displayVersion, source, buildID] + titles.map(\.title)
        try require(all.allSatisfy { $0.utf8.count <= 65536 && !$0.utf8.contains(0) },
                    L10n.text("Ein Textfeld ist ungültig oder größer als 64 KiB."))
        var tags = Set<String>()
        for title in titles {
            let tag = title.language
            try require(!title.title.isEmpty && (1...255).contains(tag.utf8.count) &&
                        tag.utf8.allSatisfy { (33...126).contains($0) } && tags.insert(tag.lowercased()).inserted,
                        L10n.text("Sprachkürzel dürfen nicht leer, doppelt oder ungültig sein."))
        }
    }

    func export(to url: URL, context: JobContext) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        try require(data.count <= Self.limit, L10n.text("Die JSON-Datei darf höchstens 1 MiB groß sein."))
        try ExchangeOutput.write(to: url) { file in
            try file.write(contentsOf: data)
            try context.check()
        }
    }

    static func read(_ url: URL) throws -> Self {
        let input = try regularFile(url)
        defer { try? input.close() }
        let revision = try FileRevision(handle: input)
        try require(revision.size >= 0 && revision.size <= limit, L10n.text("Die JSON-Datei darf höchstens 1 MiB groß sein."))
        let data = try readExactly(input, Int(revision.size))
        try revision.requireCurrent(at: url)
        guard let metadata = try? JSONDecoder().decode(Self.self, from: data) else {
            throw NUPError(L10n.text("Keine gültige Metadatendatei von NUP Studio."))
        }
        try metadata.validate()
        return metadata
    }

    func applying(to original: ArchivePackageDraft) throws -> ArchivePackageDraft {
        try validate()
        let package = original.original
        try require(titleID == package.titleIDString && packageKind == package.kind && internalVersion == package.version,
                    L10n.text("Titel-ID, Paketart oder interne Version stimmen nicht mit dem gewählten Paket überein."))
        if !titles.isEmpty, let error = original.decodingNotice ?? original.validationError { throw NUPError(error) }
        var draft = original
        if !title.isEmpty { draft.name = title }
        if !publisher.isEmpty { draft.publisher = publisher }
        if !displayVersion.isEmpty { draft.displayVersion = displayVersion }
        if !source.isEmpty { draft.source = source }
        if !buildID.isEmpty { draft.buildID = buildID }
        for entry in titles {
            let tag = entry.language.lowercased()
            if let index = draft.localized.firstIndex(where: { $0.tag == tag }) {
                draft.localized[index].title = entry.title
            } else {
                draft.localized.append(LocalizedEntry(language: tag, title: entry.title))
            }
        }
        let bytes = try draft.metadata().values.reduce(0) { $0 + 8 + $1.count }
        try require(bytes <= MetadataTransaction.metadataLimit, L10n.text("Metadaten überschreiten das Paketlimit."))
        return draft
    }

    static func exportCover(_ data: Data, to url: URL, context: JobContext) throws {
        try require(LibraryMetadataReader.makeThumbnail(data) != nil,
                    L10n.text("Das Cover ist kein unterstütztes PNG-/JPEG-Bild oder überschreitet die Bildgrenzen."))
        try ExchangeOutput.write(to: url) { file in
            try file.write(contentsOf: data)
            try context.check()
        }
    }
}
