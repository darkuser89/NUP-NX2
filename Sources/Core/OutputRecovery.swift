import Foundation
import Darwin

/// A small, local write-ahead record. Never discover deletion candidates by
/// scanning a user's library or by interpreting a broken NUP as a request.
struct OutputRecovery: Sendable {
    static let shared = OutputRecovery(directory: URL.applicationSupportDirectory
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "de.local.nupstudio", isDirectory: true)
        .appendingPathComponent("IncompleteOutputs", isDirectory: true))

    let directory: URL

    struct Record: Codable {
        let id: UUID
        let path: String

        var marker: Data {
            var bytes = Data("NUPStudio-Incomplete-v1/\(id.uuidString)".utf8)
            bytes.append(Data(count: 128 - bytes.count))
            return bytes
        }

        var url: URL? {
            guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
            let url = URL(fileURLWithPath: path, isDirectory: false)
            guard url.path == path, !url.pathComponents.contains(".."), !url.pathComponents.contains("."),
                  url.pathExtension.lowercased() == "nup" ||
                  url.lastPathComponent == ".nup-convert-\(id.uuidString).partial" else { return nil }
            return url
        }
    }

    /// A staged file gets its final header before it is renamed. Persist its
    /// exact identity first so a crash in that interval leaves a recoverable
    /// partial. This evidence never authorizes removal of a published .nup.
    private struct StagedSeal: Codable {
        let device: dev_t
        let inode: ino_t
        let birthSeconds: Int
        let birthNanoseconds: Int
        let size: off_t
        let header: Data

        init(output: FileHandle, header: Data) throws {
            var info = stat()
            guard fstat(output.fileDescriptor, &info) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            device = info.st_dev
            inode = info.st_ino
            birthSeconds = info.st_birthtimespec.tv_sec
            birthNanoseconds = info.st_birthtimespec.tv_nsec
            size = info.st_size
            self.header = header
        }

        func matches(_ info: stat, prefix: Data, marker: Data) -> Bool {
            guard info.st_dev == device, info.st_ino == inode, info.st_size == size,
                  info.st_birthtimespec.tv_sec == birthSeconds, info.st_birthtimespec.tv_nsec == birthNanoseconds,
                  header.count == 128, prefix.count == header.count, marker.count == header.count else { return false }
            // A torn write can leave a prefix of the intended header and the
            // remainder of this ticket's marker. Reject every other mixture.
            let written = zip(prefix, header).prefix { $0 == $1 }.count
            return prefix.dropFirst(written) == marker.dropFirst(written)
        }
    }

    /// The record stays exclusively locked until the writer has stopped.
    /// An app crash releases the lock, including across app instances.
    final class Ticket {
        let marker: Data
        private let file: FileHandle
        private let url: URL

        init(directory: URL, record: Record) throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            marker = record.marker
            url = directory.appendingPathComponent(record.id.uuidString + ".json", isDirectory: false)
            let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC
            let fd = Darwin.open(url.path, flags, 0o600)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try file.write(contentsOf: JSONEncoder().encode(record))
                try file.synchronize()
                MetadataTransaction.syncDirectory(directory)
            } catch {
                finish(resolved: true)
                throw error
            }
        }

        func prepareStagedSeal(output: FileHandle, header: Data) throws {
            let seal = try StagedSeal(output: output, header: header)
            // Append on the already locked descriptor. An interrupted append
            // still leaves the first record and the original marker usable.
            try file.write(contentsOf: Data([0x0a]) + JSONEncoder().encode(seal))
            try file.synchronize()
        }

        func finish(resolved: Bool) {
            if resolved { _ = Darwin.unlink(url.path) }
            try? file.close()
        }
    }

    func begin(_ working: URL, id: UUID) throws -> Ticket {
        // Keep the physical path so the cleaner can disallow symlinks even
        // when macOS originally supplied a /var or /tmp alias.
        guard let physical = realpath(working.deletingLastPathComponent().path, nil) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { free(physical) }
        let parent = URL(fileURLWithFileSystemRepresentation: physical, isDirectory: true, relativeTo: nil)
        let path = parent.appendingPathComponent(working.lastPathComponent, isDirectory: false).path
        return try Ticket(directory: directory, record: Record(id: id, path: path))
    }

    /// Consult local tickets only. Checking the status must never wake a share.
    var hasPendingOutputs: Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return false }
        return names.contains { $0.hasSuffix(".json") && UUID(uuidString: String($0.dropLast(5))) != nil }
    }

    /// Only the application support directory is enumerated. A missing mount,
    /// busy file or failed unlink leaves the ticket available for another try.
    func recover(only target: URL? = nil, excluding manual: Set<URL> = []) -> [URL] {
        let requested = target.map(ConversionTask.path)
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var removed: [URL] = []
        for url in files where url.pathExtension == "json" {
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  let file = try? regularFile(url) else { continue }
            defer { try? file.close() }
            guard flock(file.fileDescriptor, LOCK_EX | LOCK_NB) == 0,
                  let revision = try? FileRevision(handle: file),
                  revision.size > 0, revision.size <= 64 * 1024,
                  let data = try? readExactly(file, Int(revision.size)),
                  let first = data.split(separator: 0x0a, maxSplits: 1).first,
                  let record = try? JSONDecoder().decode(Record.self, from: first),
                  record.id == id, let working = record.url else { continue }
            if let requested, working.path != requested { continue }
            if Self.isManual(working, folders: manual) { continue }
            var seal: StagedSeal?
            if working.lastPathComponent == ".nup-convert-\(id.uuidString).partial",
               let separator = data.firstIndex(of: 0x0a) {
                seal = try? JSONDecoder().decode(StagedSeal.self, from: data.suffix(from: separator + 1))
            }
            switch clean(working, marker: record.marker, seal: seal) {
            case .retry: continue
            case .removed: removed.append(working)
            case .unrelated: break
            }
            if (try? FileRevision(at: url)) == revision { _ = Darwin.unlink(url.path) }
        }
        return removed
    }

    private static func isManual(_ working: URL, folders: Set<URL>) -> Bool {
        guard !folders.isEmpty else { return false }
        if folders.contains(where: { LibrarySnapshot.contains(working, in: $0) }) { return true }
        // realpath stores /private/var and /private/tmp. Foundation may use
        // the shorter aliases. Do not resolve symlinks on a sleeping share.
        guard working.path.hasPrefix("/private/var/") || working.path.hasPrefix("/private/tmp/") else { return false }
        let alias = URL(fileURLWithPath: String(working.path.dropFirst("/private".count)), isDirectory: false)
        return folders.contains { LibrarySnapshot.contains(alias, in: $0) }
    }

    private enum Result { case removed, unrelated, retry }

    private func clean(_ url: URL, marker: Data, seal: StagedSeal?) -> Result {
        // Pin the parent and reject symlinks in every component. SMB file IDs
        // alone cannot identify the original file after reconnecting.
        let parent = Darwin.open(url.deletingLastPathComponent().path,
                                 O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { return .retry }
        defer { Darwin.close(parent) }
        let name = url.lastPathComponent
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT || errno == ELOOP ? .unrelated : .retry }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return .retry }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { return .unrelated }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0,
              let revision = try? FileRevision(handle: file) else { return .retry }
        guard revision.size >= marker.count else { return .unrelated }
        guard let prefix = try? readExactly(file, marker.count) else { return .retry }
        guard prefix == marker || seal?.matches(info, prefix: prefix, marker: marker) == true else { return .unrelated }
        var current = stat()
        guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_mode & S_IFMT == S_IFREG, current.st_nlink == 1,
              current.st_dev == revision.device, current.st_ino == revision.inode,
              (try? FileRevision(handle: file)) == revision,
              (try? FileRevision(at: url)) == revision else { return .retry }
        return unlinkat(parent, name, 0) == 0 ? .removed : .retry
    }
}
