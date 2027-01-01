import Foundation
import Darwin

enum LibraryNaming {
    static let useFolderKey = "packUseFolderName"
    static let templateKey = "libraryFilenameTemplate"
    static let standard = "{title} [{id}] [{version}]-{codec}"
    static let fields = ["{title}", "{id}", "{version}", "{dlc}", "{codec}"]
    static let example = Values(title: "Demo", id: "0400123456789000", version: "1.2.3", dlcs: 2, codec: "ZSTD")

    struct Values: Sendable {
        let title: String
        let id: String
        let version: String
        let dlcs: Int
        let codec: String

        func filename(_ template: String) throws -> String {
            var pattern = template.trimmingCharacters(in: .whitespacesAndNewlines)
            if pattern.lowercased().hasSuffix(".nup") { pattern.removeLast(4) }
            let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
            let error = NUPError(L10n.text("Ungültige Vorlage. Verwende mindestens einen bekannten Platzhalter und keine Pfade."))
            guard pattern.utf8.count <= 512, pattern.rangeOfCharacter(from: invalid) == nil,
                  LibraryNaming.fields.contains(where: { pattern.contains($0) }) else { throw error }
            let values = [title, id, version, String(dlcs), codec]
            // Expand only tokens in the template. A title that contains braces
            // cannot introduce new placeholders or directory components.
            var name = ""
            while let i = pattern.firstIndex(where: { $0 == "{" || $0 == "}" }) {
                name += pattern[..<i]
                let tail = pattern[i...]
                guard let index = LibraryNaming.fields.firstIndex(where: { tail.hasPrefix($0) }) else { throw error }
                let token = LibraryNaming.fields[index]
                let raw = values[index].components(separatedBy: invalid).joined(separator: " ")
                if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && index == 0 { throw NUPError(L10n.text("Kein Spieltitel in den Metadaten.")) }
                pattern = String(tail.dropFirst(token.count))
                if raw.isEmpty && ((name.last == "[" && pattern.first == "]") || (name.last == "(" && pattern.first == ")")) {
                    name.removeLast()
                    pattern.removeFirst()
                    if pattern.first == "-" {
                        while name.last == " " { name.removeLast() }
                    }
                } else {
                    name += raw
                }
            }
            name += pattern
            name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: ". -_"))
            guard !name.isEmpty, name.utf8.count <= 251 else {
                throw NUPError(L10n.text("Der erzeugte Dateiname ist leer oder zu lang."))
            }
            try safeName(name)
            return name + ".nup"
        }
    }

    struct Source: Sendable {
        let url: URL
        let revision: FileRevision?
        let values: Values?
        let problem: String?
    }

    struct Row: Identifiable, Sendable {
        let source: Source
        var id: URL { source.url }
        var destination: URL?
        var reason: String?
        var renamed = false
        var folder = false
        var from: URL { folder ? id.deletingLastPathComponent() : id }
        var to: URL? { folder ? destination?.deletingLastPathComponent() : destination }
    }

    struct Plan: Identifiable, Sendable {
        let id = UUID()
        let sources: [Source]
        let existing: Set<String>

        var proposed: [Row]?
        var undoID: UUID?
        var folders: Bool { proposed?.first?.folder == true }

        func rows(template: String) -> [Row] {
            if let proposed { return proposed }
            var targets = [String: Int]()
            var rows = sources.map { source -> Row in
                guard let values = source.values else { return Row(source: source, reason: source.problem) }
                do {
                    let name = try values.filename(template)
                    let url = source.url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
                    if name == source.url.lastPathComponent { return Row(source: source, reason: L10n.text("Keine Änderung")) }
                    let key = url.path.lowercased()
                    if existing.contains(key) { return Row(source: source, reason: L10n.text("Name bereits belegt.")) }
                    targets[key, default: 0] += 1
                    return Row(source: source, destination: url)
                } catch { return Row(source: source, reason: error.localizedDescription) }
            }
            for i in rows.indices {
                if let url = rows[i].destination, targets[url.path.lowercased(), default: 0] > 1 {
                    rows[i].reason = L10n.text("Mehrere Dateien hätten denselben Namen.")
                    rows[i].destination = nil
                }
            }
            return rows
        }
    }

    static func prepare(_ entries: [LibraryEntry], catalog: LibrarySnapshot, protected: Set<URL>,
                        context: JobContext) throws -> Plan {
        let locked = Set(protected.map { $0.resolvingSymlinksInPath().path.lowercased() })
        var sources: [Source] = []
        for (i, entry) in entries.enumerated() {
            try context.report(Double(i) / Double(entries.count), .verbatim(entry.name))
            do {
                guard !locked.contains(entry.url.resolvingSymlinksInPath().path.lowercased()) else {
                    throw NUPError(L10n.text("Datei geöffnet oder für einen Auftrag reserviert."))
                }
                let result = try autoreleasepool { try LibraryMetadataReader.read(entry.url, context: context).item }
                let values = Values(title: result.title ?? "", id: result.titleID.map { String(format: "%016llX", $0) } ?? "",
                                    version: result.displayVersion ?? "", dlcs: result.dlcCount,
                                    codec: result.compression?.filenameCodec ?? "")
                sources.append(Source(url: entry.url, revision: result.revision, values: values, problem: nil))
            } catch is CancellationError { throw CancellationError() }
            catch { sources.append(Source(url: entry.url, revision: nil, values: nil, problem: error.localizedDescription)) }
        }
        return Plan(sources: sources, existing: Set(catalog.entries.map { $0.url.path.lowercased() }).union(locked))
    }

    struct Report: Sendable {
        var rows: [Row]
        var changes = [URL: URL]()
        var cancelled = false
        var records: [Record] = []
    }

    static func apply(_ rows: [Row], context: JobContext) -> Report {
        var report = Report(rows: rows)
        for (i, row) in rows.enumerated() {
            guard let dest = row.destination, let selected = row.source.revision else { continue }
            do {
                try context.report(Double(i) / Double(rows.count), .verbatim(row.id.lastPathComponent))
                try validate(row)
                try context.check()
                let revision = try selected.revalidated(at: row.id, context: context)
                if revision != selected {
                    // A full SMB recheck can take a while. Reconfirm the folder
                    // contents, destination and journal right before the move.
                    try validate(row)
                    try revision.requireCurrent(at: row.id)
                }
                // Never use a copy/delete fallback or overwrite an existing name.
                guard let target = row.to else { continue }
                let recorded: FileRevision?
                do {
                    try TransactionJournal.nativeRename(row.from, target)
                    let now = try? FileRevision(at: dest)
                    recorded = now.flatMap { $0 == revision || $0.differsOnlyInChangeTime(from: revision) ? $0 : nil }
                } catch let failure as POSIXError where failure.code == .ENOTSUP {
                    recorded = try renameOnSMB(row, target: target, destination: dest,
                                               revision: revision, context: context)
                }
                report.changes[row.id] = dest
                report.rows[i].renamed = true
                var forUndo = recorded ?? revision
                forUndo.smbContentID = revision.smbContentID
                report.records.append(Record(before: row.id, after: dest, folder: row.folder, revision: forUndo))
            } catch is CancellationError { report.cancelled = true; break }
            catch { report.rows[i].reason = error.localizedDescription }
        }
        return report
    }

    private static func renameOnSMB(_ row: Row, target: URL, destination: URL,
                                    revision: FileRevision, context: JobContext) throws -> FileRevision? {
        let source = try regularFile(row.id)
        defer { try? source.close() }
        var volume = statfs()
        guard fstatfs(source.fileDescriptor, &volume) == 0,
              withUnsafeBytes(of: volume.f_fstypename, { $0.prefix(6).elementsEqual("smbfs\0".utf8) }) else {
            throw NUPError(L10n.text("Dieses Laufwerk unterstützt kein sicheres Umbenennen ohne Überschreiben."))
        }
        try context.check()
        try revision.requireCurrent(at: row.id)
        try renameWithReservation(row.from, to: target, folder: row.folder) {
            try validateContents(row, destination: destination)
            try require(try FileRevision(handle: source) == revision,
                        L10n.text("Die Originaldatei wurde inzwischen verändert. Bitte erneut öffnen, bevor du speicherst."))
            try revision.requireCurrent(at: row.id)
        }
        // SMB can derive the inode from the name. Only adopt the new revision
        // for undo if the still-open source descriptor proves its identity.
        guard let moved = try? FileRevision(handle: source), moved == (try? FileRevision(at: destination)),
              moved.device == revision.device, moved.size == revision.size, moved.permissions == revision.permissions,
              moved.modifiedSeconds == revision.modifiedSeconds,
              moved.modifiedNanoseconds == revision.modifiedNanoseconds else { return nil }
        return moved
    }

    /// Some SMB servers support neither RENAME_EXCL nor hard links. Claim
    /// the name first, then replace only our own empty reservation. This
    /// prevents competing creators, but isn't atomic against an external
    /// client deliberately replacing the reservation during the final rename.
    static func renameWithReservation(_ source: URL, to target: URL, folder: Bool,
                                      recheck: () throws -> Void) throws {
        let parent = source.deletingLastPathComponent()
        try require(parent.path == target.deletingLastPathComponent().path, L10n.text("Ungültiger Zielordner."))
        let directory = Darwin.open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(directory) }
        let name = target.lastPathComponent
        let flags = O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let fd: Int32
        if folder {
            guard mkdirat(directory, name, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            fd = openat(directory, name, flags | O_RDONLY | O_DIRECTORY)
        } else {
            fd = openat(directory, name, flags | O_RDWR | O_CREAT | O_EXCL, 0o600)
        }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(fd) }
        var initial = stat()
        guard fstat(fd, &initial) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        func sameTime(_ a: timespec, _ b: timespec) -> Bool {
            a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec
        }
        func sameTimes(_ a: stat, _ b: stat) -> Bool {
            sameTime(a.st_mtimespec, b.st_mtimespec) && sameTime(a.st_ctimespec, b.st_ctimespec)
        }
        func sameItem(_ info: stat) -> Bool {
            info.st_mode & S_IFMT == (folder ? S_IFDIR : S_IFREG) &&
                info.st_dev == initial.st_dev && info.st_ino == initial.st_ino &&
                (folder || info.st_size == 0) &&
                sameTime(info.st_birthtimespec, initial.st_birthtimespec)
        }
        func stillReserved() -> Bool {
            var opened = stat(), named = stat()
            guard fstat(fd, &opened) == 0, sameItem(opened),
                  fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0, sameItem(named),
                  sameTimes(opened, named) else { return false }
            if sameTimes(initial, opened) { return true }

            // SMB initially reports mkdir's requested mode and the birth time
            // for all three timestamps. Its first refresh can replace those
            // provisional values even if nobody touched the empty directory.
            guard folder, initial.st_mode & 0o777 == 0o700, opened.st_mode & 0o777 == 0o777,
                  sameTime(initial.st_birthtimespec, initial.st_mtimespec),
                  sameTime(initial.st_birthtimespec, initial.st_ctimespec),
                  sameTime(opened.st_mtimespec, opened.st_ctimespec),
                  FileRevision.isSMB(fd), emptyDirectory(fd) else { return false }
            // Recheck both references after listing, including on cancellation.
            let refreshed = opened
            return fstat(fd, &opened) == 0 && sameItem(opened) && sameTimes(opened, refreshed) &&
                fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0 &&
                sameItem(named) && sameTimes(named, refreshed)
        }
        do {
            try recheck()
            guard stillReserved() else { throw POSIXError(.EEXIST) }
            guard renameat(directory, source.lastPathComponent, directory, name) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            // Never recursively remove a directory or unlink a changed file.
            if stillReserved() { _ = unlinkat(directory, name, folder ? AT_REMOVEDIR : 0) }
            throw error
        }
    }

    /// Inspect the held directory, including hidden files, without following
    /// a possibly replaced name. Use a separate directory offset for retries.
    private static func emptyDirectory(_ descriptor: Int32) -> Bool {
        let fd = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        guard let stream = fdopendir(fd) else { Darwin.close(fd); return false }
        defer { closedir(stream) }
        while true {
            errno = 0
            guard let entry = readdir(stream) else { return errno == 0 }
            let isDot = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
                bytes.prefix(Int(entry.pointee.d_namlen)).elementsEqual(".".utf8) ||
                bytes.prefix(Int(entry.pointee.d_namlen)).elementsEqual("..".utf8)
            }
            if !isDot { return false }
        }
    }
}
