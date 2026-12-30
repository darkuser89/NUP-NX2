import Foundation
import Darwin

/// Publishes complete undo records before the first archive write. SMB may not
/// support RENAME_EXCL or hard links. A nonempty directory can still be renamed
/// atomically without replacing an existing file or a nonempty journal folder.
enum TransactionJournal {
    typealias ExclusiveRename = (URL, URL) throws -> Void
    private static let recordName = "record"
    private static var failure: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    static func requireVacant(_ paths: (pending: URL, committed: URL), _ message: @autoclosure () -> String) throws {
        for url in [paths.pending, paths.committed] {
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                if errno == ENOENT { continue }
                throw failure
            }
            if info.st_mode & S_IFMT == S_IFDIR, try !hasRecord(at: url) {
                throw NUPError(L10n.text("Der Protokollordner enthält weitere Dateien. Sie bleiben erhalten. Wähle einen anderen Speicherort oder prüfe den Ordner im Finder.") + " " + url.path)
            }
            throw NUPError(message())
        }
    }

    /// A portable journal directory can outlive its record when another client
    /// has put files in it. Readers can reopen the recovered archive. Writers
    /// still require the reserved paths to be entirely vacant.
    static func hasRecord(at url: URL) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw failure
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { return true }
        let directory = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw failure }
        defer { Darwin.close(directory) }
        if fstatat(directory, recordName, &info, AT_SYMLINK_NOFOLLOW) == 0 { return true }
        guard errno == ENOENT else { throw failure }
        return false
    }

    /// Pin the record at preparation or recovery. Never remove a replacement,
    /// follow a link or recursively delete a journal folder, even on rollback.
    struct Record {
        private let original: stat

        init(_ file: FileHandle) throws {
            var info = stat()
            guard fstat(file.fileDescriptor, &info) == 0 else { throw failure }
            guard info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
            original = info
        }

        init(at url: URL) throws {
            let file = try TransactionJournal.open(url)
            defer { try? file.close() }
            try self.init(file)
        }

        private func sameItem(_ first: stat, _ second: stat) -> Bool {
            first.st_dev == second.st_dev && first.st_ino == second.st_ino &&
                first.st_mode & S_IFMT == second.st_mode & S_IFMT &&
                first.st_birthtimespec.tv_sec == second.st_birthtimespec.tv_sec &&
                first.st_birthtimespec.tv_nsec == second.st_birthtimespec.tv_nsec
        }

        private func matches(_ info: stat) -> Bool {
            sameItem(original, info) && original.st_size == info.st_size &&
                original.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec &&
                original.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec
        }

        func remove(at url: URL) throws {
            var named = stat()
            guard lstat(url.path, &named) == 0 else { throw failure }
            if matches(named) {
                guard unlink(url.path) == 0 else { throw failure }
                return
            }
            guard named.st_mode & S_IFMT == S_IFDIR else { throw POSIXError(.EINVAL) }
            let directory = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard directory >= 0 else { throw failure }
            defer { Darwin.close(directory) }
            var opened = stat(), record = stat()
            guard fstat(directory, &opened) == 0,
                  fstatat(directory, recordName, &record, AT_SYMLINK_NOFOLLOW) == 0 else { throw failure }
            guard sameItem(named, opened), matches(record) else { throw POSIXError(.EINVAL) }
            guard unlinkat(directory, recordName, 0) == 0 else { throw failure }
            // rmdir itself enforces emptiness even if new siblings appear.
            if lstat(url.path, &named) == 0, sameItem(opened, named) { _ = rmdir(url.path) }
        }
    }

    /// Pausing can leave a verified archive sitting open for hours. Resume
    /// before checking both the writer and its name against that exact
    /// snapshot. No progress callback or pause point may follow this check
    /// until the journal is committed.
    static func validateCommit(_ verified: NUPArchive, writer: FileHandle, context: JobContext) throws {
        try context.report(0.98, .localized("Letzte Prüfung vor dem Speichern …"), force: true)
        try context.check()
        try require(try FileRevision(handle: writer) == verified.revision,
                    L10n.text("Container wurde seit dem Öffnen verändert. Bitte erneut öffnen."))
        try verified.revision.requireCurrent(at: verified.url)
    }

    static func nativeRename(_ source: URL, _ destination: URL) throws {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func publish(_ temporary: URL, to destination: URL, failure: String,
                        exclusiveRename: ExclusiveRename = nativeRename) throws {
        do {
            do { try exclusiveRename(temporary, destination); return }
            catch let error as POSIXError where error.code == .ENOTSUP { }

            let folder = destination.deletingLastPathComponent()
                .appendingPathComponent(".nup-journal-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let record = folder.appendingPathComponent(recordName)
            guard Darwin.rename(temporary.path, record.path) == 0 else {
                let error = Self.failure
                _ = rmdir(folder.path)
                throw error
            }
            MetadataTransaction.syncDirectory(folder)
            let staged = try Record(at: folder)
            do { try moveDirectory(folder, to: destination) }
            catch { try? staged.remove(at: folder); throw error }
        } catch { throw NUPError(failure + " " + error.localizedDescription) }
    }

    static func commit(_ pending: URL, to committed: URL, failure: String,
                       exclusiveRename: ExclusiveRename = nativeRename) throws {
        do {
            do { try exclusiveRename(pending, committed); return }
            catch let error as POSIXError where error.code == .ENOTSUP { }
            // A legacy file journal must remain recoverable if its filesystem
            // loses exclusive-rename support after preparation. Fail and roll
            // back rather than exposing a gap with no published undo record.
            var info = stat()
            guard lstat(pending.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                throw POSIXError(.ENOTSUP)
            }
            let record = try open(pending); try record.close()
            try moveDirectory(pending, to: committed)
        } catch { throw NUPError(failure + " " + error.localizedDescription) }
    }

    static func open(_ url: URL) throws -> FileHandle {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if info.st_mode & S_IFMT == S_IFREG { return try regularFile(url) }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw POSIXError(.EINVAL) }
        let directory = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(directory) }
        let descriptor = openat(directory, recordName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            Darwin.close(descriptor); throw POSIXError(.EINVAL)
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func moveDirectory(_ source: URL, to destination: URL) throws {
        var info = stat()
        // Also refuse empty folders and dangling symlinks. A concurrently
        // published valid journal is nonempty, so rename itself rejects it.
        if lstat(destination.path, &info) == 0 { throw POSIXError(.EEXIST) }
        guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard Darwin.rename(source.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
