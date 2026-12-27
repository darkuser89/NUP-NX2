import Foundation
import Darwin

/// Publishes complete undo records before the first archive write. SMB may not
/// support RENAME_EXCL or hard links. A nonempty directory can still be renamed
/// atomically without replacing an existing file or a nonempty journal folder.
enum TransactionJournal {
    typealias ExclusiveRename = (URL, URL) throws -> Void
    private static let recordName = "record"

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
            defer { try? FileManager.default.removeItem(at: folder) }
            let record = folder.appendingPathComponent(recordName)
            guard Darwin.rename(temporary.path, record.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            MetadataTransaction.syncDirectory(folder)
            try moveDirectory(folder, to: destination)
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
