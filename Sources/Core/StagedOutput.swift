import Foundation
import Darwin

/// An export, edited copy or extracted tree stays private until complete.
/// Exercise the actual publication operation with the empty staging item
/// first, before transferring potentially many gigabytes over SMB.
final class StagedOutput {
    struct Operations: Sendable {
        var rename: @Sendable (URL, URL) throws -> Void = { try TransactionJournal.nativeRename($0, $1) }
        var isSMB: @Sendable (Int32) -> Bool = { FileRevision.isSMB($0) }
    }

    private enum Method { case exclusive, link, reservation }
    private let target: URL
    private let folder: Bool
    private let method: Method
    private let context: JobContext
    private var published = false
    let url: URL
    let handle: FileHandle

    private static var unsupported: NUPError {
        NUPError(L10n.text("Die Ausgabe kann hier nicht sicher ohne Überschreiben gespeichert werden. Bitte wähle einen anderen Ordner oder ein lokales Laufwerk."))
    }
    private static var failure: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    private static func prepareError(_ error: Error) -> Error {
        guard let posix = error as? POSIXError else { return error }
        switch posix.code {
        case .EPERM, .EACCES, .EROFS, .ENOTSUP, .EINVAL: return unsupported
        default: return error
        }
    }

    init(target: URL, prefix: String, folder: Bool = false, required: UInt64, context: JobContext) throws {
        try context.check()
        try requireNewDestination(target)
        let parent = target.deletingLastPathComponent()
        if let free = context.capacity.read(parent) {
            try OutputSpace.check(required: required, free: free)
        } else {
            try context.report(0, .localized("Freier Speicherplatz am Ziel unbekannt."), force: true)
        }
        self.target = target
        self.folder = folder
        self.context = context
        let probe = parent.appendingPathComponent(".nup-probe-\(UUID())", isDirectory: folder)
        let temporary = parent.appendingPathComponent(".nup-\(prefix)-\(UUID())" + (folder ? "" : ".partial"), isDirectory: folder)
        self.url = temporary
        let fd: Int32
        if folder {
            guard mkdir(probe.path, 0o700) == 0 else { throw Self.prepareError(Self.failure) }
            fd = Darwin.open(probe.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        } else {
            fd = Darwin.open(probe.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        guard fd >= 0 else { throw Self.prepareError(Self.failure) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        self.handle = file
        let operations = context.outputOperations
        do {
            try context.check()
            try Self.checkOwner(file, at: probe)
            do {
                try operations.rename(probe, temporary)
                method = .exclusive
            } catch let error as POSIXError where error.code == .ENOTSUP || error.code.rawValue == EOPNOTSUPP {
                if operations.isSMB(fd) {
                    try LibraryNaming.renameWithReservation(probe, to: temporary, folder: folder) {
                        try Self.checkOwner(file, at: probe)
                    }
                    method = .reservation
                } else if !folder {
                    try Self.link(probe, to: temporary, file: file)
                    method = .link
                } else { throw Self.unsupported }
            }
            try Self.checkOwner(file, at: temporary)
            try requireNewDestination(target)
        } catch {
            for path in [probe, temporary] where (try? Self.checkOwner(file, at: path)) != nil {
                _ = folder ? rmdir(path.path) : unlink(path.path)
            }
            throw Self.prepareError(error)
        }
    }

    private static func checkOwner(_ handle: FileHandle, at path: URL) throws {
        var opened = stat()
        guard fstat(handle.fileDescriptor, &opened) == 0 else { throw unsupported }
        try checkOwner(opened, at: path)
    }

    private static func checkOwner(_ opened: stat, at path: URL) throws {
        var named = stat()
        guard lstat(path.path, &named) == 0,
              opened.st_dev == named.st_dev, opened.st_ino == named.st_ino,
              opened.st_mode & S_IFMT == named.st_mode & S_IFMT,
              opened.st_birthtimespec.tv_sec == named.st_birthtimespec.tv_sec,
              opened.st_birthtimespec.tv_nsec == named.st_birthtimespec.tv_nsec else { throw unsupported }
    }

    private static func link(_ source: URL, to target: URL, file: FileHandle) throws {
        guard Darwin.link(source.path, target.path) == 0 else { throw failure }
        if (try? checkOwner(file, at: source)) != nil { _ = unlink(source.path) }
    }

    private var closedWriter: stat?

    // Finish the SMB write before another descriptor verifies or edits the
    // staged NUP. A second writer can defer the server's last-write time
    // until after the check. Keep identity and birth time pinned across close.
    func finishWriting() throws {
        try handle.synchronize()
        try validate()
        guard !folder, context.outputOperations.isSMB(handle.fileDescriptor) else { return }
        var owner = stat()
        guard fstat(handle.fileDescriptor, &owner) == 0 else { throw Self.failure }
        closedWriter = owner
        try handle.close()
        try validate()
    }

    func validate() throws {
        if let closedWriter { try Self.checkOwner(closedWriter, at: url) }
        else { try Self.checkOwner(handle, at: url) }
    }

    func publish(recheck: () throws -> Void = {}) throws {
        cached = nil
        try context.check()
        try requireNewDestination(target)
        // Keep any potentially long readback outside the SMB reservation.
        let refreshed = folder ? try validateEntries() : []
        func ready() throws {
            try context.check()
            try recheck()
            // Never extend a readback across a subsequent edit or path swap.
            defer { cached = nil }
            for index in refreshed {
                try context.check()
                let entry = entries[index]
                let parent = try directory(entry.parent)
                var named = stat()
                guard fstatat(parent.fileDescriptor, entry.name, &named, AT_SYMLINK_NOFOLLOW) == 0,
                      entry.matches(named) else { throw Self.incomplete }
            }
            try validate()
        }
        switch method {
        case .exclusive:
            try ready()
            try context.outputOperations.rename(url, target)
        case .link:
            try ready()
            try Self.link(url, to: target, file: handle)
        case .reservation:
            try LibraryNaming.renameWithReservation(url, to: target, folder: folder, recheck: ready)
        }
        published = true
        // SMB can assign the last modification time on close. Complete that
        // before reopening a published document to establish its new revision.
        if closedWriter == nil { try handle.close() }
    }

    // Track only the entries we created. Never recursively delete a temporary
    // directory: a different client may have placed unrelated files inside.
    private struct Entry {
        let name: String
        let parent: Int
        let device: dev_t
        let inode: ino_t
        let birth: timespec
        let modification: timespec
        let change: timespec
        let expectedHash: Data?
        let size: off_t
        let directory: Bool

        init(_ name: String, parent: Int, descriptor: Int32, expectedHash: Data? = nil) throws {
            var info = stat()
            guard fstat(descriptor, &info) == 0 else { throw StagedOutput.failure }
            self.name = name
            self.parent = parent
            device = info.st_dev
            inode = info.st_ino
            birth = info.st_birthtimespec
            modification = info.st_mtimespec
            change = info.st_ctimespec
            self.expectedHash = expectedHash
            size = info.st_size
            directory = info.st_mode & S_IFMT == S_IFDIR
        }
        func sameItem(_ info: stat) -> Bool {
            info.st_dev == device && info.st_ino == inode &&
                info.st_birthtimespec.tv_sec == birth.tv_sec && info.st_birthtimespec.tv_nsec == birth.tv_nsec &&
                (directory ? info.st_mode & S_IFMT == S_IFDIR : info.st_mode & S_IFMT == S_IFREG && info.st_size == size)
        }
        func matches(_ info: stat) -> Bool {
            guard sameItem(info) else { return false }
            if directory { return true }
            guard info.st_mtimespec.tv_sec == modification.tv_sec,
                  info.st_mtimespec.tv_nsec == modification.tv_nsec else { return false }
            return expectedHash == nil || (info.st_ctimespec.tv_sec == change.tv_sec &&
                                           info.st_ctimespec.tv_nsec == change.tv_nsec)
        }
    }

    private var entries: [Entry] = []
    private var directories: [String: Int] = [:]
    private var cached: (index: Int, file: FileHandle)?
    private lazy var smbTree = context.outputOperations.isSMB(handle.fileDescriptor)
    private var unfinishedWrites = 0

    private static var incomplete: NUPError {
        NUPError(L10n.text("Im Ausgabeordner fehlen Dateien oder es wurden Einträge verändert. Bitte erneut entpacken."))
    }

    // An SMB reader can keep a provisional modification time alive beyond
    // close. Only refresh the same regular file after proving all its bytes
    // against the digest already checked while decoding the NUP.
    private func refreshedEntry(_ entry: Entry, in parent: FileHandle) throws -> Entry {
        guard let digest = entry.expectedHash, !entry.directory else { throw Self.incomplete }
        let fd = openat(parent.fileDescriptor, entry.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Self.failure }
        let reader = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? reader.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, entry.sameItem(info),
              flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Self.incomplete }
        let fresh = try Entry(entry.name, parent: entry.parent, descriptor: fd, expectedHash: digest)
        guard try StreamCodec.transfer(reader, output: nil, hash: true, context: context) == digest,
              fstat(fd, &info) == 0, entry.sameItem(info), fresh.matches(info),
              fstatat(parent.fileDescriptor, entry.name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              fresh.matches(info) else { throw Self.incomplete }
        return fresh
    }

    private func validateEntries() throws -> [Int] {
        guard unfinishedWrites == 0 else { throw Self.incomplete }
        defer { cached = nil }
        var refreshed: [Int] = []
        for index in entries.indices {
            try context.check()
            let entry = entries[index]
            let location = try directory(entry.parent)
            var info = stat()
            guard fstatat(location.fileDescriptor, entry.name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { throw Self.incomplete }
                throw Self.failure
            }
            if entry.matches(info) { continue }
            guard entry.sameItem(info) else { throw Self.incomplete }
            // Cleanup may use the new timestamps only after a successful
            // readback. Preserve unverified files on error or cancellation.
            entries[index] = try refreshedEntry(entry, in: location)
            refreshed.append(index)
        }
        return refreshed
    }

    /// Follow only directories created by this job, relative to the held root.
    private func directory(_ index: Int) throws -> FileHandle {
        if index < 0 { return handle }
        if let cached, cached.index == index { return cached.file }
        var chain: [Int] = []
        var cursor = index
        while cursor >= 0 {
            chain.append(cursor)
            cursor = entries[cursor].parent
        }
        var file = handle
        for id in chain.reversed() {
            let entry = entries[id]
            let fd = openat(file.fileDescriptor, entry.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw Self.failure }
            file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, entry.matches(info) else { throw Self.unsupported }
        }
        cached = (index, file)
        return file
    }

    @discardableResult
    func makeDirectory(_ path: ArraySlice<String>) throws -> Int {
        var parent = -1
        var relative = ""
        for component in path {
            relative += "/" + component
            if let index = directories[relative] { parent = index; continue }
            try safeName(component)
            let location = try directory(parent)
            guard mkdirat(location.fileDescriptor, component, 0o700) == 0 else { throw Self.failure }
            let fd = openat(location.fileDescriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw Self.failure }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            entries.append(try Entry(component, parent: parent, descriptor: file.fileDescriptor))
            parent = entries.count - 1
            directories[relative] = parent
            cached = (parent, file)
        }
        return parent
    }

    func writeFile(_ path: [String], expectedSize: UInt64? = nil, expectedHash: Data? = nil,
                   body: (FileHandle) throws -> Void) throws {
        // A failed write is tracked for cleanup only, never for publication.
        unfinishedWrites += 1
        guard let name = path.last else { throw Self.unsupported }
        try safeName(name)
        let parent = try makeDirectory(path.dropLast())
        let location = try directory(parent)
        let fd = openat(location.fileDescriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.failure }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try body(file)
            try file.synchronize()
            entries.append(try Entry(name, parent: parent, descriptor: fd, expectedHash: smbTree ? expectedHash : nil))
        } catch {
            if let entry = try? Entry(name, parent: parent, descriptor: fd) { entries.append(entry) }
            throw error
        }
        try file.close()
        let index = entries.count - 1
        if let expectedSize {
            try require(entries[index].size == Int64(exactly: expectedSize),
                        L10n.text("Falsche Dateigröße: \(String(describing: name))"))
        }
        if smbTree {
            // Catch replacements immediately. Do not adopt a different
            // timestamp on close without the readback in validateEntries.
            var info = stat()
            guard fstatat(location.fileDescriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw Self.failure }
            guard entries[index].sameItem(info) else { throw Self.incomplete }
        }
        unfinishedWrites -= 1
    }

    deinit {
        guard !published, (try? validate()) != nil else { return }
        cached = nil
        for entry in entries.reversed() {
            guard let location = try? directory(entry.parent) else { continue }
            var info = stat()
            if fstatat(location.fileDescriptor, entry.name, &info, AT_SYMLINK_NOFOLLOW) == 0, entry.matches(info) {
                _ = unlinkat(location.fileDescriptor, entry.name, entry.directory ? AT_REMOVEDIR : 0)
            }
        }
        if (try? validate()) != nil { _ = folder ? rmdir(url.path) : unlink(url.path) }
    }
}
