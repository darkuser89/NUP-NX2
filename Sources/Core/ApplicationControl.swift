import Foundation
import Darwin
import zlib

struct ApplicationControl: Sendable {
    static let size = 0x4000

    let rawData: Data?
    let name: String
    let publisher: String
    let displayVersion: String
    let titles: [String: String]
    let primaryLanguage: String?
    var icons = ApplicationIcons()

    // NACP language slot order from libnx and the Switchbrew format notes.
    static let languages = [
        "en-us", "en-gb", "ja", "fr", "de", "es-419", "es", "it",
        "nl", "fr-ca", "pt", "ru", "ko", "zh-hant", "zh-hans", "pt-br", "pl", "th"
    ]

    init(_ data: Data, preferredLanguages: [String] = Locale.preferredLanguages) throws {
        try require(data.count == Self.size, L10n.text("Eine control.nacp muss genau 16 KiB groß sein."))
        rawData = data
        let entries: Data
        switch try data.uint(0x3215, 1) {
        case 0: entries = try data.bytes(0, 0x3000)
        case 1: entries = try Self.inflateTitles(data)
        default: throw NUPError(L10n.text("Dieses NACP-Sprachformat wird nicht unterstützt."))
        }
        var records: [(language: String, name: String, publisher: String)] = []
        for (index, language) in Self.languages.prefix(entries.count / 0x300).enumerated() {
            let offset = index * 0x300
            let name = try Self.text(entries, offset, 0x200)
            let publisher = try Self.text(entries, offset + 0x200, 0x100)
            if !name.isEmpty || !publisher.isEmpty { records.append((language, name, publisher)) }
        }
        var primary = records.first
        for preferred in preferredLanguages {
            let tag = preferred.replacingOccurrences(of: "_", with: "-").lowercased()
            let language = tag.split(separator: "-").first
            if let match = records.first(where: { $0.language == tag })
                ?? records.first(where: { $0.language.split(separator: "-").first == language }) {
                primary = match
                break
            }
        }
        primaryLanguage = primary?.language
        name = primary?.name ?? ""
        publisher = primary?.publisher ?? ""
        displayVersion = try Self.text(data, 0x3060, 0x10)
        titles = Dictionary(uniqueKeysWithValues: records.filter { !$0.name.isEmpty }.map { ($0.language, $0.name) })
        try require(!name.isEmpty || !publisher.isEmpty || !displayVersion.isEmpty || !titles.isEmpty,
                    L10n.text("Die control.nacp enthält keine lesbaren Anwendungsdaten."))
    }

    private static func text(_ data: Data, _ offset: Int, _ size: Int) throws -> String {
        let bytes = try data.bytes(offset, size).prefix { $0 != 0 }
        guard let text = String(bytes: bytes, encoding: .utf8) else {
            throw NUPError(L10n.text("Ungültiger UTF-8-Text in control.nacp."))
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func inflateTitles(_ data: Data) throws -> Data {
        let size = try integer(data.uint(0, 2))
        try require((1...0x2ffe).contains(size), L10n.text("Ungültige Länge der komprimierten NACP-Sprachdaten."))
        var compressed = try data.bytes(2, size)
        var output = Data(count: 0x6000)
        var stream = z_stream()
        try require(inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK,
                    L10n.text("NACP-Dekompression konnte nicht gestartet werden."))
        defer { inflateEnd(&stream) }
        let result = compressed.withUnsafeMutableBytes { input in
            output.withUnsafeMutableBytes { destination in
                stream.next_in = input.bindMemory(to: UInt8.self).baseAddress
                stream.avail_in = uInt(input.count)
                stream.next_out = destination.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = uInt(destination.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        try require(result == Z_STREAM_END && stream.avail_in == 0 && stream.total_out == 0x6000,
                    L10n.text("Komprimierte NACP-Sprachdaten sind beschädigt."))
        return output
    }

    fileprivate init(icons: ApplicationIcons) {
        rawData = nil
        name = ""; publisher = ""; displayVersion = ""
        titles = [:]; primaryLanguage = nil
        self.icons = icons
    }

    static func read(from archive: NUPArchive, package: Int, context: JobContext) throws -> (ApplicationControl, String) {
        try context.check()
        let archive = try archive.refreshedSMBSource(context: context)
        try require(archive.packages.indices.contains(package), L10n.text("Paket existiert nicht."))
        let input = try regularFile(archive.url)
        defer { try? input.close() }
        try require(FileRevision(handle: input) == archive.revision, L10n.text("Die NUP wurde verändert. Bitte erneut öffnen."))
        let sources = try ArchiveApplicationSource.index(in: archive, context: context, only: package)
        var budget = ArchiveApplicationSource.readLimit
        let result = try (sources[package] ?? ArchiveApplicationSource()).read(
            archive, package: archive.packages[package], input: input, budget: &budget, context: context)
        try archive.revision.requireCurrent(at: archive.url)
        return result
    }

    static func read(from url: URL, context: JobContext = JobContext()) throws -> ApplicationControl {
        let input = try regularFile(url)
        defer { try? input.close() }
        let revision = try FileRevision(handle: input)
        try require(revision.size == Self.size, L10n.text("Eine control.nacp muss genau 16 KiB groß sein."))
        let data = try readExactly(input, Self.size)
        try revision.requireCurrent(at: url)
        var control = try ApplicationControl(data)
        let folder = url.deletingLastPathComponent()
        var sources: [URL: FileRevision] = [:]
        control.icons = try ApplicationIcons.readFiles(try DumpDiscovery.entries(folder), context: context, sources: &sources)
        return control
    }
}

/// A control directory may contain a default edition and numbered Acd_N
/// variants. The number selects a directory, never a different package's files.
enum ApplicationControlVariant {
    static func number(_ name: String) -> Int? {
        let value = name.lowercased()
        guard value.hasPrefix("acd_"), let index = Int(value.dropFirst(4)),
              (1...15).contains(index), value == "acd_\(index)" else { return nil }
        return index
    }

    static func select<T>(_ candidates: [Int: T], preferred: Int?) -> T? {
        if candidates.count == 1 { return candidates.values.first }
        return preferred.flatMap { candidates[$0] }
    }

    static func preferred(for package: NUPPackage, baseID: UInt64?, baseVariant: Int? = nil) -> Int? {
        guard package.kind <= 1, package.titleID != 0 else { return nil }
        let id = package.titleID
        // A Switch 2 base can be bundled with a Switch update for the same
        // application. Match the application bits before sharing its edition.
        let applicationMask: UInt64 = 0x00ff_ffff_ffff_fff0
        if package.kind == 1, let baseID, baseID != 0,
           (baseID & applicationMask) == (id & applicationMask),
           (baseID >> 56 == id >> 56 || (baseID >> 56 == 4 && id >> 56 == 1)) {
            return baseVariant ?? Int(baseID & 0xf)
        }
        return Int(id & 0xf)
    }
}

/// Package-local NACP and icon locations. Build this index once per diagnosis,
/// even when the archive contains hundreds of update or DLC packages.
struct ArchiveApplicationSource {
    static let readLimit = 64 * 1024 * 1024
    private var controls: [Int] = []
    private var preferredVariant: Int?
    private var iconFolders: Set<Int> = []

    static func index(in archive: NUPArchive, context: JobContext, only package: Int? = nil) throws -> [Int: Self] {
        var result: [Int: Self] = [:]
        let base = archive.packages.first { $0.kind == 0 }
        for (i, file) in archive.files.enumerated() {
            if i % 1024 == 0 { try context.check() }
            let name = file.name.lowercased()
            let isControl = name == "control.nacp"
            guard isControl || (name.hasPrefix("icon") && ApplicationIcons.tag(for: name) != nil) else { continue }
            let node = archive.directories.count + i
            guard let owner = archive.packageForNode(node),
                  package == nil || package == owner || (isControl && owner == base?.id),
                  let location = archive.fileLocation(node: node, package: owner) else { continue }
            if isControl {
                result[owner, default: Self()].controls.append(i)
            } else if ["/", "/control", "/romfs/control"].contains(location.path.lowercased()) {
                result[owner, default: Self()].iconFolders.insert(location.directory)
            }
        }
        // A previously embedded edition is stronger evidence than the ID
        // alone. Pass only its number to related updates, even on manual import.
        var baseVariant: Int?
        if let base, let source = result[base.id], source.controls.count > 1 {
            let embedded = base.metadata[ArchiveMetadataEvidence.isCandidate(base) ? 1 : 2]
            if let embedded, embedded.count == ApplicationControl.size,
               let index = try? source.selectedControl(in: archive, package: base.id, embedded: embedded),
               let folder = archive.fileLocation(node: archive.directories.count + index, package: base.id) {
                baseVariant = ApplicationControlVariant.number(archive.directories[folder.directory].name) ?? 0
            }
        }
        if let package, let base, package != base.id { result[base.id] = nil }
        for owner in result.keys {
            result[owner]?.preferredVariant = ApplicationControlVariant.preferred(
                for: archive.packages[owner], baseID: base?.titleID, baseVariant: baseVariant)
        }
        return result
    }

    func selectedControl(in archive: NUPArchive, package: Int, embedded: Data?) throws -> Int? {
        guard controls.count > 1 else { return controls.first }
        let ambiguous = L10n.text("Mehrere control.nacp im Paket. Bitte die gewünschte NACP-Datei separat auswählen.")
        try require(controls.count <= 16, ambiguous)
        var variants: [Int: Int] = [:]
        var parent: String?
        for index in controls {
            guard let location = archive.fileLocation(node: archive.directories.count + index, package: package)
            else { throw NUPError(ambiguous) }
            var components = location.path.split(separator: "/").map(String.init)
            let variant = components.last.flatMap(ApplicationControlVariant.number) ?? 0
            if variant != 0 { components.removeLast() }
            let path = components.joined(separator: "/")
            try require(["", "control", "romfs", "romfs/control", "control/romfs"].contains(path.lowercased()) &&
                        (parent == nil || parent == path) && variants[variant] == nil, ambiguous)
            parent = path
            variants[variant] = index
        }
        // The digest only narrows the candidates. The caller still reads,
        // verifies and compares the selected file byte for byte.
        if let embedded {
            let digest = embedded.sha256
            variants = variants.filter { archive.files[$0.value].hash == digest }
            try require(!variants.isEmpty, L10n.text("Die control.nacp im Paket widerspricht den eingebetteten Metadaten."))
        }
        guard let index = ApplicationControlVariant.select(variants, preferred: preferredVariant) else {
            throw NUPError(ambiguous)
        }
        return index
    }

    func read(_ archive: NUPArchive, package: NUPPackage, input: FileHandle,
              budget: inout Int, context: JobContext) throws -> (ApplicationControl, String) {
        func load(_ file: NUPFile) throws -> Data {
            try context.check()
            try require(file.size + file.storedSize <= UInt64(budget), L10n.text("Belegdateien überschreiten das Diagnose-Limit."))
            budget -= Int(file.size + file.storedSize)
            var bytes = Data()
            try StreamCodec.consume(file, input: input, context: context) { bytes.append($0) }
            return bytes
        }

        let embedded = package.metadata[2]
        var data = embedded
        var directory = package.root
        var controlPath: String?
        if let index = try selectedControl(in: archive, package: package.id, embedded: embedded) {
            let file = archive.files[index]
            try require(file.size == UInt64(ApplicationControl.size) && file.storedSize <= UInt64(ApplicationControl.size * 2),
                        L10n.text("Die control.nacp im Paket hat eine ungültige Größe."))
            let bytes = try load(file)
            try require(embedded == nil || embedded == bytes,
                        L10n.text("Die control.nacp im Paket widerspricht den eingebetteten Metadaten."))
            data = bytes
            if let location = archive.fileLocation(node: archive.directories.count + index, package: package.id) {
                directory = location.directory
                if controls.count > 1 || ApplicationControlVariant.number(archive.directories[directory].name) != nil {
                    controlPath = (location.path == "/" ? "" : location.path) + "/" + file.name
                }
            }
        } else if iconFolders.count == 1, let folder = iconFolders.first {
            directory = folder
        }

        func readIcons(_ directory: Int) throws -> ApplicationIcons {
            let first = archive.directories.count
            let indices = archive.directories[directory].children.lazy.filter { $0 >= first }.map { $0 - first }
            // Shared offsets have identical size, codec and digest after region validation.
            // A game may reference a single image from every language slot.
            var verified: [UInt64: Data] = [:]
            return try ApplicationIcons.read(indices, name: { archive.files[$0].name }, context: context) { index, limit in
                let file = archive.files[index]
                guard file.size > 0, file.size <= UInt64(limit), file.storedSize <= UInt64(limit * 2) else { return nil }
                if let bytes = verified[file.offset] { return bytes }
                let bytes = try load(file)
                verified[file.offset] = bytes
                return bytes
            }
        }
        var icons = try readIcons(directory)
        if controlPath == nil, directory != package.root, icons.localized.isEmpty, icons.generic == nil {
            icons = try readIcons(package.root)
        }
        if let data {
            var control = try ApplicationControl(data)
            control.icons = icons
            return (control, controlPath ?? (embedded == nil ? L10n.text("control.nacp im Paket") : L10n.text("NACP-Metadaten")))
        }
        guard !icons.localized.isEmpty || icons.generic != nil else {
            throw NUPError(L10n.text("Dieses Paket enthält keine control.nacp. Du kannst eine separate NACP-Datei auswählen oder Titel und Publisher aus einem anderen Paket ergänzen."))
        }
        return (ApplicationControl(icons: icons), L10n.text("Original-Icons im Paket"))
    }
}

/// Only the known control-file names are artwork. Other .dat files can be
/// large chunks of game data and must never be loaded as images.
struct ApplicationIcons: Sendable {
    private static let tags = [
        "americanenglish": "en-us", "britishenglish": "en-gb", "japanese": "ja",
        "french": "fr", "german": "de", "latinamericanspanish": "es-419",
        "spanish": "es", "italian": "it", "dutch": "nl", "canadianfrench": "fr-ca",
        "portuguese": "pt", "russian": "ru", "korean": "ko", "taiwanese": "zh-hant",
        "traditionalchinese": "zh-hant", "chinese": "zh-hans", "simplifiedchinese": "zh-hans",
        "brazilianportuguese": "pt-br", "polish": "pl", "thai": "th"
    ]

    var localized: [String: Data] = [:]
    var generic: Data?
    var ignoredInvalidImage = false

    func cover(for language: String?) -> Data? {
        if let language, let match = localized[language] { return match }
        if let generic { return generic }
        if let language, let primary = language.split(separator: "-").first,
           let tag = ApplicationControl.languages.first(where: {
               $0.split(separator: "-").first == primary && localized[$0] != nil
           }) { return localized[tag] }
        return ApplicationControl.languages.lazy.compactMap { localized[$0] }.first
    }

    static func tag(for filename: String) -> String? {
        let name = filename.lowercased()
        if name == "icon.dat" { return "" }
        guard name.hasPrefix("icon_"), name.hasSuffix(".dat") else { return nil }
        let code = String(name.dropFirst(5).dropLast(4))
        return tags[code] ?? (ApplicationControl.languages.contains(code) ? code : nil)
    }

    static func read<Items: Sequence>(_ items: Items, name: (Items.Element) -> String, context: JobContext,
                                      load: (Items.Element, Int) throws -> Data?) throws -> Self {
        var icons = Self()
        var remaining = 16 * 1024 * 1024
        for item in items {
            try context.check()
            guard let tag = tag(for: name(item)) else { continue }
            guard remaining > 0, let bytes = try load(item, remaining) else {
                icons.ignoredInvalidImage = true
                continue
            }
            remaining -= bytes.count
            guard LibraryMetadataReader.makeThumbnail(bytes) != nil else {
                icons.ignoredInvalidImage = true
                continue
            }
            if tag.isEmpty { icons.generic = bytes }
            else if icons.localized[tag] == nil { icons.localized[tag] = bytes }
        }
        return icons
    }

    static func readFiles(_ entries: [URL], context: JobContext, sources: inout [URL: FileRevision]) throws -> Self {
        try read(entries, name: { $0.lastPathComponent }, context: context) { url, limit in
            guard try DumpDiscovery.fileType(url) == S_IFREG else { return nil }
            let input = try regularFile(url)
            defer { try? input.close() }
            let revision = try FileRevision(handle: input)
            guard revision.size > 0, revision.size <= limit else { return nil }
            let data = try readExactly(input, Int(revision.size))
            try revision.requireCurrent(at: url)
            sources[url] = revision
            return data
        }
    }
}

struct DumpApplicationData: Sendable {
    var control: ApplicationControl?
    var rawControl: Data?
    var icons = ApplicationIcons()
    var revisions: [URL: FileRevision] = [:]
    var invalidControl = false

    var cover: Data? { icons.cover(for: control?.primaryLanguage) }
    var hasContent: Bool { control != nil || cover != nil }

    /// Restrict discovery to the package and its control directories. Do not
    /// recursively inspect arbitrary files in RomFS or follow directory links.
    static func read(in package: URL, preferredVariant: Int? = nil, context: JobContext) throws -> Self {
        var result = Self()
        var folders = [package]
        for name in ["control", "romfs"] {
            let folder = package.appendingPathComponent(name)
            guard try DumpDiscovery.fileType(folder) == S_IFDIR else { continue }
            folders.append(folder)
            let nested = folder.appendingPathComponent(name == "control" ? "romfs" : "control")
            if try DumpDiscovery.fileType(nested) == S_IFDIR { folders.append(nested) }
        }
        for folder in folders {
            try context.check()
            var entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            var variants: [Int: [URL]] = [:]
            for child in entries {
                guard let number = ApplicationControlVariant.number(child.lastPathComponent),
                      try DumpDiscovery.fileType(child) == S_IFDIR else { continue }
                try context.check()
                let files = try FileManager.default.contentsOfDirectory(at: child, includingPropertiesForKeys: nil)
                guard files.contains(where: { $0.lastPathComponent.lowercased() == "control.nacp" }) else { continue }
                guard variants[number] == nil else { return Self(invalidControl: true) }
                variants[number] = files
            }
            if !variants.isEmpty {
                if entries.contains(where: { $0.pathExtension.lowercased() == "nacp" }) { variants[0] = entries }
                guard let selected = ApplicationControlVariant.select(variants, preferred: preferredVariant)
                else { return Self(invalidControl: true) }
                // Never carry artwork from the other edition into this one.
                result = Self()
                entries = selected
            }
            let candidates = entries.filter { $0.pathExtension.lowercased() == "nacp" }
            let standard = candidates.filter { $0.lastPathComponent.lowercased() == "control.nacp" }
            let controls = standard.isEmpty ? candidates : standard
            if controls.count > 1 { result.invalidControl = true; break }
            if let url = controls.first {
                guard try DumpDiscovery.fileType(url) == S_IFREG else { result.invalidControl = true; break }
                let input = try regularFile(url)
                defer { try? input.close() }
                let revision = try FileRevision(handle: input)
                if revision.size == ApplicationControl.size {
                    let bytes = try readExactly(input, ApplicationControl.size)
                    try revision.requireCurrent(at: url)
                    if let control = try? ApplicationControl(bytes) {
                        result.control = control
                        result.rawControl = bytes
                        result.revisions[url] = revision
                    }
                }
                result.invalidControl = result.control == nil
            }
            if !controls.isEmpty || folder == package || folder.lastPathComponent == "control" {
                let images = entries.filter { ApplicationIcons.tag(for: $0.lastPathComponent) != nil }
                if !images.isEmpty {
                    result.icons = try ApplicationIcons.readFiles(images.sorted { $0.lastPathComponent < $1.lastPathComponent },
                                                                 context: context, sources: &result.revisions)
                }
            }
            if !controls.isEmpty { break }
        }
        return result
    }
}
