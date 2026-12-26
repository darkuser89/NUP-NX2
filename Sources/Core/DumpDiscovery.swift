import Foundation
import Darwin

struct DumpPackage {
    var url: URL
    var record: NUPPackage
    var metadataSources: [URL: FileRevision] = [:]
    var excludedRoots: Set<String> = []
    var invalidApplicationData = false
}

enum DumpDiscovery {
    // The UI only needs a hint. The writer must distinguish missing optional
    // paths from a failed lookup, including on a still mounted share.
    static func isDirectory(_ url: URL) -> Bool {
        (try? fileType(url)) == S_IFDIR
    }

    static func fileType(_ url: URL) throws -> mode_t? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            let code = errno
            if code == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return info.st_mode & S_IFMT
    }

    static func listedDirectory(_ url: URL) throws -> Bool {
        guard let type = try fileType(url) else { throw POSIXError(.ENOENT) }
        try require(type != S_IFLNK, L10n.text("Symbolische Links werden nicht gepackt: \(String(describing: url.path))"))
        return type == S_IFDIR
    }

    static func entries(_ url: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            .sorted { Array($0.lastPathComponent.utf8).lexicographicallyPrecedes(Array($1.lastPathComponent.utf8)) }
    }
    static func skip(_ name: String, keepListings: Bool) -> Bool {
        name == ".DS_Store" || (!keepListings && name == ".listing")
    }

    static func hasFiles(_ url: URL, excluding roots: Set<String> = [], keepListings: Bool, context: JobContext) throws -> Bool {
        guard try listedDirectory(url) else { return false }
        var stack = [url]
        while let directory = stack.popLast() {
            try context.check()
            for entry in try entries(directory) {
                if skip(entry.lastPathComponent, keepListings: keepListings) { continue }
                if directory == url && roots.contains(entry.lastPathComponent) { continue }
                if try listedDirectory(entry) { stack.append(entry) } else { return true }
            }
        }
        return false
    }
    static func resolve(_ url: URL, kind: UInt8, version: UInt32 = 0, titleID: UInt64 = 0,
                        override: UInt64? = nil, profile: MetadataProfile) throws -> DumpPackage {
        var record = NUPPackage(id: 0, titleID: titleID, version: version, kind: kind)
        var metadataSources: [URL: FileRevision] = [:]
        let exefs = url.appendingPathComponent("exefs")
        try require(try fileType(exefs) != S_IFLNK, L10n.text("Symbolische Links werden nicht gepackt: \(String(describing: exefs.path))"))
        if kind != 2 {
            for path in ["exefs/main.npdm", "main.npdm"] {
                let source = url.appendingPathComponent(path)
                if try fileType(source) != nil {
                    let input = try regularFile(source)
                    defer { try? input.close() }
                    metadataSources[source] = try FileRevision(handle: input)
                    let size = try input.seekToEnd()
                    try require(size <= 32 * 1024 * 1024, L10n.text("NPDM ist größer als 32 MB."))
                    try input.seek(toOffset: 0)
                    let data = try readExactly(input, integer(size))
                    record.metadata[profile.type(1)] = data
                    if let range = data.range(of: Data("ACI0".utf8)), range.lowerBound + 24 <= data.count {
                        let value = try data.uint(range.lowerBound + 16, 8)
                        if value != 0 { record.titleID = value }
                    }
                    break
                }
            }
        }
        for path in ["exefs/main", "main"] {
            let source = url.appendingPathComponent(path)
            if try fileType(source) != nil {
                let input = try regularFile(source)
                defer { try? input.close() }
                let revision = try FileRevision(handle: input)
                metadataSources[source] = revision
                let data = try readExactly(input, Int(min(96, revision.size)))
                if data.count == 96 && (data.prefix(4) == Data("NSO0".utf8) || data.subdata(in: 16..<20) == Data("NRO0".utf8)) {
                    record.metadata[profile.type(7)] = data.subdata(in: 64..<96)
                }
                break
            }
        }
        if let override { record.titleID = override }
        return DumpPackage(url: url, record: record, metadataSources: metadataSources)
    }

    static func discover(_ source: URL, options: PackOptions, context: JobContext,
                         lookup: (URL) throws -> mode_t? = fileType) throws -> [DumpPackage] {
        try require(try lookup(source) == S_IFDIR, L10n.text("Bitte einen regulären Dump-Ordner auswählen."))
        let title = options.titleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let override: UInt64?
        if title.isEmpty { override = nil }
        else {
            try require(title.utf8.count == 16 && UInt64(title, radix: 16) != nil, L10n.text("Titel-ID muss genau 16 Hex-Zeichen enthalten."))
            override = UInt64(title, radix: 16)
        }
        let base = source.appendingPathComponent("base")
        let listed = Set(try entries(source).map(\.lastPathComponent))
        func containsFolder(_ url: URL) throws -> Bool {
            guard let type = try lookup(url) else {
                if listed.contains(url.lastPathComponent) { throw POSIXError(.ENOENT) }
                return false
            }
            try require(type != S_IFLNK, L10n.text("Symbolische Links werden nicht gepackt: \(String(describing: url.path))"))
            return type == S_IFDIR
        }
        // A direct dump may share its root with package directories. Only
        // exclude siblings of romfs/exefs, never similarly named game data.
        let grouped: [(String, UInt8)] = [("dlc", 2), ("dlc-updates", 3), ("system", 4)]
        let containers = ["updates"] + grouped.map(\.0)
        var folders: [String: URL] = [:]
        for name in containers {
            let url = source.appendingPathComponent(name)
            if try containsFolder(url) { folders[name] = url }
        }
        let hasBase = try containsFolder(base)
        var packages: [DumpPackage] = []
        func populated(_ folder: URL, excluding roots: Set<String> = []) throws -> Bool {
            try hasFiles(folder, excluding: roots, keepListings: options.keepListings, context: context)
        }
        if hasBase, try populated(base) {
            packages.append(try resolve(base, kind: 0, override: override, profile: options.profile))
        } else if try containsFolder(source.appendingPathComponent("exefs")) || containsFolder(source.appendingPathComponent("romfs")) {
            // A case-insensitive volume can resolve "dlc" to a folder that
            // enumeration reports as "DLC". Exclude its actual spelling.
            let reserved = Array(folders.keys) + (hasBase ? ["base"] : [])
            let excluded = Set(reserved.map { name in
                listed.contains(name) ? name : listed.first { $0.lowercased() == name } ?? name
            })
            if try populated(source, excluding: excluded) {
                var package = try resolve(source, kind: 0, override: override, profile: options.profile)
                package.excludedRoots = excluded
                packages.append(package)
            }
        }
        let hasApplication = !packages.isEmpty
        let baseID = packages.first?.record.titleID ?? override ?? 0

        // extractAll disambiguates repeated versions as 7, 7-2, 7-3, …
        func appendVersions(in directory: URL, kind: UInt8, titleID: UInt64) throws {
            var versionFolders = Set<String>()
            for entry in try entries(directory) where try listedDirectory(entry) {
                let name = entry.lastPathComponent
                let version = String(name.prefix { $0 != "-" })
                guard !version.isEmpty && version.utf8.allSatisfy({ (48...57).contains($0) }) else { continue }
                if version != name {
                    guard versionFolders.contains(version), let index = Int(name.dropFirst(version.count + 1)),
                          index >= 2, name == "\(version)-\(index)" else { continue }
                }
                guard let number = UInt32(version) else { throw NUPError(L10n.text("Update-Version liegt außerhalb des 32-Bit-Bereichs.")) }
                versionFolders.insert(version)
                guard try populated(entry) else { continue }
                var package = try resolve(entry, kind: kind, version: number, titleID: titleID,
                                          override: kind == 1 ? nil : titleID, profile: options.profile)
                if kind == 1 && !hasApplication { package.record.flags = 1 }
                packages.append(package)
            }
        }
        if let updates = folders["updates"] {
            try appendVersions(in: updates, kind: 1, titleID: baseID)
        }
        for (name, kind) in grouped {
            guard let folder = folders[name] else { continue }
            for titleDir in try entries(folder) where try listedDirectory(titleDir) {
                guard titleDir.lastPathComponent.utf8.count == 16,
                      let id = UInt64(titleDir.lastPathComponent, radix: 16) else { continue }
                if kind == 2 {
                    for entry in try entries(titleDir) where try listedDirectory(entry) {
                        if try populated(entry) {
                            packages.append(try resolve(entry, kind: kind, titleID: id, profile: options.profile))
                        }
                    }
                } else {
                    try appendVersions(in: titleDir, kind: kind, titleID: id)
                }
            }
        }
        try require(!packages.isEmpty, L10n.text("Keine Pakete gefunden. Erwartet: base/, updates/<Version>/, dlc/<Titel-ID>/<Index>/ oder exefs/ und romfs/."))
        let appIndex = packages.firstIndex { $0.record.kind == 0 } ?? 0
        for index in packages.indices {
            try context.check()
            packages[index].record.id = index
            packages[index].record.metadata[options.profile.type(8)] = Data(source.lastPathComponent.utf8)
            let settings = index == appIndex ? options : nil
            let variant = ApplicationControlVariant.preferred(for: packages[index].record, baseID: baseID)
            var data = try DumpApplicationData.read(in: packages[index].url, preferredVariant: variant, context: context)
            if index == appIndex, packages[index].url != source, !data.hasContent && !data.invalidControl {
                data = try DumpApplicationData.read(in: source, preferredVariant: variant, context: context)
            }
            try packages[index].apply(data, settings: settings)
        }
        return packages
    }
}

extension DumpPackage {
    mutating func apply(_ data: DumpApplicationData, settings: PackOptions?) throws {
        invalidApplicationData = data.invalidControl || data.icons.ignoredInvalidImage
        metadataSources.merge(data.revisions) { _, new in new }
        if let reviewed = settings?.reviewedSources {
            try require(reviewed == metadataSources, L10n.text("Die Quelldaten haben sich geändert. Bitte den Dump-Ordner erneut auswählen."))
        }
        // Retain the original control record separately from editable fields.
        record.metadata[2] = data.rawControl
        let reviewed = settings?.reviewedSources != nil
        let control = reviewed ? nil : data.control
        for (type, manual, detected) in [(UInt16(5), settings?.name, control?.name),
                                         (6, settings?.publisher, control?.publisher),
                                         (4, settings?.displayVersion, control?.displayVersion)] {
            let text = manual?.isEmpty == false ? manual : detected
            if let text, !text.isEmpty { record.metadata[type] = Data(text.utf8) }
        }
        record.metadata[3] = settings?.icon ?? (reviewed ? nil : data.cover)
        var titles = control?.titles ?? [:]
        var icons = reviewed ? [:] : data.icons.localized
        if let settings {
            titles.merge(settings.localizedTitles) { _, user in user }
            icons.merge(settings.localizedIcons) { _, user in user }
        }
        if !titles.isEmpty { record.metadata[9] = try MetadataCodec.localizedData(titles.mapValues { Data($0.utf8) }) }
        if !icons.isEmpty { record.metadata[10] = try MetadataCodec.localizedData(icons) }
    }
}
