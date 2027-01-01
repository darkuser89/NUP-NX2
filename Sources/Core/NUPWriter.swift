import Foundation

enum NUPWriter {
    static func pack(source: URL, destination: URL, options: PackOptions, context: JobContext) throws {
        _ = try packVerified(source: source, destination: destination, options: options, context: context)
    }

    static func packVerified(source: URL, destination: URL, options: PackOptions, context: JobContext) throws -> NUPArchive {
        var planned: Plan?
        return try TransferRetry.run(source: source, target: destination, context: context) { _ in
            try requireNewDestination(destination)
            // Never silently build a different set of packages on retry.
            let layout = try planned ?? plan(source: source, options: options, context: context)
            planned = layout
            return try write(layout, source: source, destination: destination, options: options, context: context)
        }
    }

    private static func write(_ layout: Plan, source: URL, destination: URL,
                              options: PackOptions, context: JobContext) throws -> NUPArchive {
        let canonicalSource = source.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let canonicalDestination = destination.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(destination.lastPathComponent).path
        try require(!canonicalDestination.hasPrefix(canonicalSource), L10n.text("Die NUP-Zieldatei muss außerhalb des Quellordners liegen."))
        var records = layout.records, dirs = layout.dirs
        let paths = layout.paths
        var counts = [Int](repeating: 0, count: dirs.count)
        for index in dirs.indices.reversed() {
            counts[index] = dirs[index].children.reduce(0) { $0 + ($1 < 0 ? 1 : counts[$1]) }
        }
        for index in records.indices {
            for child in dirs[records[index].root].children where child >= 0 && counts[child] > 0 {
                if dirs[child].name == "exefs" { records[index].exefs = child }
                if dirs[child].name == "romfs" { records[index].romfs = child }
            }
        }
        let dirCount = dirs.count
        for index in dirs.indices { dirs[index].children = dirs[index].children.map { $0 < 0 ? dirCount + (-$0 - 1) : $0 } }
        var pool = Data()
        var strings: [String: Int] = [:]
        func intern(_ name: String) {
            if strings[name] == nil { strings[name] = pool.count; pool.append(Data(name.utf8)) }
        }
        dirs.forEach { intern($0.name) }
        paths.forEach { intern($0.url.lastPathComponent.precomposedStringWithCanonicalMapping) }
        let childCount = dirs.reduce(0) { $0 + $1.children.count }
        let tocSize = 48 + records.count * 64 + dirs.count * 24 + paths.count * 80 + childCount * 4 + pool.count
        try require(tocSize <= 256 * 1024 * 1024, L10n.text("Inhaltsverzeichnis ist größer als 256 MB."))
        let blobOffset = try aligned(128 + UInt64(tocSize))
        let metadata = try records.map { record in
            let data = try MetadataCodec.serialize(record.metadata)
            try require(data.count <= 64 * 1024 * 1024, L10n.text("Paketmetadaten sind größer als 64 MB."))
            return data
        }
        let total = paths.reduce(0.0) { $0 + Double($1.size) }
        let space = try OutputSpace(prefix: blobOffset, metadata: metadata.reduce(0) { $0 + UInt64($1.count) },
                                    payloads: paths.map { ($0.size, $0.codec == .raw) })
        let monitor = try space.prepare(target: destination, bytes: total, verification: true, context: context)
        try context.check()
        let writer = try NUPOutput(target: destination)
        defer { writer.close() }
        let output = writer.output
        try writer.reservePrefix(blobOffset)
        var files: [NUPFile] = []
        var seen: [NUPFile.ContentKey: NUPFile] = [:]
        var completed = 0.0
        for source in paths {
            let path = source.url
            let message = AppMessage.localized("Packe \(String(describing: path.lastPathComponent))")
            try context.report(0.85 * completed / max(1, total), message)
            let cursor = try output.offset()
            let start = try aligned(cursor)
            try output.write(contentsOf: Data(count: Int(start - cursor)))
            var file = try StreamCodec.encode(path, output: output, codec: source.codec, level: options.level, planned: source.revision, context: context) { count in
                completed += Double(count)
                context.meter?.record(count)
                try monitor?.advance(count)
                try context.report(0.85 * completed / max(1, total), message)
            }
            try require(file.size == source.size, L10n.text("Quelldatei wurde beim Packen verändert."))
            file.name = path.lastPathComponent.precomposedStringWithCanonicalMapping
            let key = NUPFile.ContentKey(size: file.size, digest: file.hash, target: source.codec)
            if let shared = seen[key], file.size > 0 {
                try output.truncate(atOffset: cursor); try output.seek(toOffset: cursor)
                file.offset = shared.offset; file.storedSize = shared.storedSize; file.codec = shared.codec
            } else { seen[key] = file }
            files.append(file)
        }
        try monitor?.checkMetadata()
        for index in records.indices {
            let data = metadata[index]
            records[index].metaOffset = data.isEmpty ? 0 : try output.offset()
            records[index].metaSize = data.count
            try context.check()
            try context.write(data, to: output)
        }
        let fileSize = try output.offset()
        var toc = Data(count: tocSize)
        toc.put(Data([84, 79, 67, 1]), at: 0)
        toc.put(UInt64(records.count), at: 4, width: 4)
        toc.put(UInt64(dirs.count), at: 8, width: 8)
        toc.put(UInt64(files.count), at: 16, width: 8)
        var position = 48
        for record in records {
            putPackage(record, into: &toc, at: position); position += 64
        }
        var first = 0
        for dir in dirs {
            toc.put(UInt64(strings[dir.name]!), at: position, width: 4)
            toc.put(UInt64(dir.name.utf8.count), at: position + 4, width: 4)
            toc.put(UInt64(first), at: position + 8, width: 4)
            toc.put(UInt64(dir.children.count), at: position + 12, width: 4)
            first += dir.children.count; position += 24
        }
        for file in files {
            toc.put(UInt64(strings[file.name]!), at: position, width: 4)
            toc.put(UInt64(file.name.utf8.count), at: position + 4, width: 4)
            toc.put(file.size, at: position + 8, width: 8)
            toc.put(file.offset, at: position + 16, width: 8)
            toc.put(file.storedSize, at: position + 24, width: 8)
            toc.put(file.hash, at: position + 32)
            toc.put(UInt64(file.codec), at: position + 64, width: 1)
            position += 80
        }
        for dir in dirs {
            for child in dir.children { toc.put(UInt64(child), at: position, width: 4); position += 4 }
        }
        toc.put(UInt64(position), at: 24, width: 8)
        toc.put(UInt64(pool.count), at: 32, width: 8)
        toc.put(pool, at: position)
        var identity = Data()
        for record in records {
            identity.appendLE(record.titleID, width: 8)
            identity.appendLE(UInt64(record.version), width: 4)
            identity.append(record.kind)
        }
        var header = Data(count: 128)
        header.put(Data([78, 85, 80, 1]), at: 0)
        header.put(128, at: 4, width: 2); header.put(1, at: 6, width: 2)
        header.put(128, at: 8, width: 8); header.put(UInt64(tocSize), at: 16, width: 8)
        header.put(toc.sha256, at: 24)
        header.put(blobOffset, at: 56, width: 8); header.put(fileSize, at: 64, width: 8)
        header.put(UInt64(records.count), at: 72, width: 4)
        header.put(Data(identity.sha256.prefix(16)), at: 80)
        let result = try writer.preview(header: header, toc: toc, context: context)
        try require(result.packages.count == records.count && result.files.count == files.count &&
                    zip(records, result.packages).allSatisfy { $0.metadata == $1.metadata },
                    L10n.text("Die Ausgabe stimmt nicht mit den geprüften Daten überein."))
        _ = try ArchiveInspection.verifyFiles(in: result, input: output, context: context, creating: writer)
        let published = try writer.publish(result, context: context)
        try? context.report(1, .localized("Container erstellt."))
        return published
    }

    static func putPackage(_ record: NUPPackage, into toc: inout Data, at position: Int) {
        toc.put(record.titleID, at: position, width: 8)
        toc.put(UInt64(record.root), at: position + 8, width: 4)
        toc.put(record.exefs.map(UInt64.init) ?? UInt64(UInt32.max), at: position + 12, width: 4)
        toc.put(record.romfs.map(UInt64.init) ?? UInt64(UInt32.max), at: position + 16, width: 4)
        toc.put(UInt64(record.version), at: position + 20, width: 4)
        toc.put(UInt64(record.kind), at: position + 24, width: 1)
        toc.put(UInt64(record.flags), at: position + 25, width: 1)
        toc.put(record.metaOffset, at: position + 32, width: 8)
        toc.put(UInt64(record.metaSize), at: position + 40, width: 4)
    }
}

extension NUPWriter {
    struct Payload {
        let url: URL
        let codec: NUPCompressionCodec
        let revision: FileRevision
        var size: UInt64 { UInt64(clamping: revision.size) }
    }

    typealias Plan = (records: [NUPPackage], dirs: [NUPDirectory], paths: [Payload])

    static func plan(source: URL, options: PackOptions, context: JobContext) throws -> Plan {
        let packages = try DumpDiscovery.discover(source, options: options, context: context)
        var records = packages.map(\.record)
        var dirs: [NUPDirectory] = []
        var paths: [Payload] = []
        func walk(_ url: URL, name: String, depth: Int, codec: NUPCompressionCodec,
                  excluding roots: Set<String> = []) throws -> Int {
            try context.check()
            try require(depth <= 256, L10n.text("Quellordner ist tiefer als 256 Ebenen."))
            let index = dirs.count
            dirs.append(NUPDirectory(name: name, children: []))
            var children: [Int] = []
            var names = Set<String>()
            let entries = try DumpDiscovery.entries(url).map {
                (url: $0, name: $0.lastPathComponent.precomposedStringWithCanonicalMapping)
            }.sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
            for (entry, name) in entries {
                try context.check()
                if roots.contains(name) || DumpDiscovery.skip(name, keepListings: options.keepListings) { continue }
                try safeName(name)
                try require(names.insert(name).inserted, L10n.text("Dateinamen kollidieren nach Unicode-Normalisierung: \(String(describing: name))"))
                let info = try entry.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey])
                try require(info.isSymbolicLink != true, L10n.text("Symbolische Links werden nicht gepackt: \(String(describing: entry.path))"))
                if info.isDirectory == true {
                    // Match LZ4B conversion for package-level ExeFS, including its subfolders.
                    let keepRaw = depth == 0 && name == "exefs" && codec == .lz4b
                    children.append(try walk(entry, name: name, depth: depth + 1, codec: keepRaw ? .raw : codec))
                } else {
                    try require(info.isRegularFile == true, L10n.text("Spezialdatei wird nicht gepackt: \(String(describing: entry.path))"))
                    let revision = try FileRevision(at: entry)
                    paths.append(Payload(url: entry, codec: codec, revision: revision))
                    children.append(-paths.count)
                }
            }
            dirs[index].children = children
            return index
        }
        for index in packages.indices {
            records[index].root = try walk(packages[index].url, name: "", depth: 0, codec: options.codec,
                                           excluding: packages[index].excludedRoots)
            for (url, revision) in packages[index].metadataSources { try revision.requireCurrent(at: url) }
        }
        return (records, dirs, paths)
    }
}
