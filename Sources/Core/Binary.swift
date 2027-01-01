import Foundation
import CryptoKit
import Darwin

struct NUPError: LocalizedError, Sendable {
    let message: String
    let systemCode: Int32?
    init(_ message: String, systemCode: Int32? = nil) { self.message = message; self.systemCode = systemCode }
    var errorDescription: String? { message }
}

func require(_ condition: Bool, _ message: @autoclosure () -> String) throws {
    if !condition { throw NUPError(message()) }
}

extension Data {
    func bytes(_ offset: Int, _ length: Int) throws -> Data {
        try require(offset >= 0 && length >= 0 && offset <= count && length <= count - offset,
                    L10n.text("Abgeschnittene oder ungültige Binärdaten."))
        return subdata(in: offset..<(offset + length))
    }
    func uint(_ offset: Int, _ width: Int) throws -> UInt64 {
        try require(offset >= 0 && width >= 1 && width <= 8 && offset <= count && width <= count - offset,
                    L10n.text("Abgeschnittene oder ungültige Binärdaten."))
        return withUnsafeBytes { raw in
            switch width {
            case 1: return UInt64(raw.load(fromByteOffset: offset, as: UInt8.self))
            case 2: return UInt64(UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
            case 4: return UInt64(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
            case 8: return UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
            default: return (0..<width).reduce(0) { $0 | UInt64(raw[offset + $1]) << ($1 * 8) }
            }
        }
    }
    func isZero(_ offset: Int, _ length: Int) throws -> Bool {
        try require(offset >= 0 && length >= 0 && offset <= count && length <= count - offset,
                    L10n.text("Abgeschnittene oder ungültige Binärdaten."))
        return withUnsafeBytes { (raw: UnsafeRawBufferPointer) in raw[offset..<(offset + length)].allSatisfy { $0 == 0 } }
    }
    mutating func put(_ value: UInt64, at offset: Int, width: Int) {
        precondition(offset >= 0 && offset + width <= count)
        for i in 0..<width { self[offset + i] = UInt8(truncatingIfNeeded: value >> (i * 8)) }
    }
    mutating func put(_ value: Data, at offset: Int) {
        replaceSubrange(offset..<(offset + value.count), with: value)
    }
    mutating func appendLE(_ value: UInt64, width: Int) {
        let offset = count
        append(Data(count: width))
        put(value, at: offset, width: width)
    }
    var sha256: Data { Data(SHA256.hash(data: self)) }
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

func integer(_ value: UInt64) throws -> Int {
    try require(value <= UInt64(Int.max), L10n.text("Ganzzahl außerhalb des unterstützten Bereichs."))
    return Int(value)
}

func aligned(_ value: UInt64) throws -> UInt64 {
    try require(value <= UInt64.max - 15, L10n.text("Datei zu groß."))
    return (value + 15) & ~15
}

func bounded(_ offset: UInt64, _ size: UInt64, by limit: UInt64) throws {
    try require(offset <= limit && size <= limit - offset, L10n.text("Dateibereich außerhalb des Containers."))
}

// FileHandle bridges through Foundation. The surrounding worker's pool can
// live for an entire archive, so drain temporary objects at the I/O boundary.
func readChunk(_ handle: FileHandle, upTo count: Int) throws -> Data {
    try autoreleasepool { try handle.read(upToCount: count) ?? Data() }
}

func readExactly(_ handle: FileHandle, _ count: Int) throws -> Data {
    guard count > 0 else { return Data() }
    // Regular files usually satisfy the entire request in one read.
    var result = try readChunk(handle, upTo: count)
    guard !result.isEmpty else {
        throw NUPError(L10n.text("Unerwartetes Dateiende; Datei wurde möglicherweise verändert."))
    }
    while result.count < count {
        let chunk = try readChunk(handle, upTo: count - result.count)
        try require(!chunk.isEmpty, L10n.text("Unerwartetes Dateiende; Datei wurde möglicherweise verändert."))
        result.append(chunk)
    }
    return result
}

func readRange(_ handle: FileHandle, offset: UInt64, count: Int) throws -> Data {
    try handle.seek(toOffset: offset)
    return try readExactly(handle, count)
}

func safeName(_ name: String, allowEmpty: Bool = false) throws {
    // These forbidden characters are single ASCII bytes and cannot appear
    // inside a UTF-8 multibyte sequence.
    guard (allowEmpty || !name.isEmpty), name != ".", name != "..",
          !name.utf8.contains(where: { $0 == 0 || $0 == 0x2f || $0 == 0x5c }) else {
        throw NUPError(L10n.text("Unsicherer Dateiname im Container: \(String(describing: name))"))
    }
}

func regularFile(_ url: URL, writable: Bool = false) throws -> FileHandle {
    let descriptor = Darwin.open(url.path, (writable ? O_RDWR : O_RDONLY) | O_NOFOLLOW | O_NONBLOCK)
    guard descriptor >= 0 else {
        let code = errno
        if writable && (code == EACCES || code == EPERM || code == EROFS) {
            throw NUPError(L10n.text("Kein Schreibzugriff auf „\(url.lastPathComponent)“. Prüfe im Finder unter „Informationen“ den Schreibschutz und die Zugriffsrechte. Öffne die Datei danach erneut."))
        }
        throw NUPError(L10n.text("Datei kann nicht sicher geöffnet werden: \(String(describing: url.lastPathComponent))"), systemCode: code)
    }
    var info = stat()
    guard fstat(descriptor, &info) == 0 else {
        let code = errno
        Darwin.close(descriptor)
        throw NUPError(L10n.text("Dateistand konnte nicht gelesen werden."), systemCode: code)
    }
    guard (info.st_mode & S_IFMT) == S_IFREG else {
        Darwin.close(descriptor)
        throw NUPError(L10n.text("Nur reguläre Dateien werden unterstützt: \(String(describing: url.lastPathComponent))"))
    }
    return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
}

struct FileRevision: Equatable, Sendable, Codable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int
    let permissions: mode_t

    // Optional evidence from a parsed SMB archive, never part of stat equality.
    // Old cache entries and bare file descriptors have no such evidence.
    var smbContentID: Data?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.size == rhs.size &&
        lhs.modifiedSeconds == rhs.modifiedSeconds && lhs.modifiedNanoseconds == rhs.modifiedNanoseconds &&
        lhs.changedSeconds == rhs.changedSeconds && lhs.changedNanoseconds == rhs.changedNanoseconds &&
        lhs.permissions == rhs.permissions
    }

    // SMB can replace a provisional mode and/or move both clocks together
    // after the last reader releases a newly written file. This only admits
    // a recheck. It is never permission to commit, delete or replace a file.
    func isSMBRefreshCandidate(from previous: Self) -> Bool {
        guard device == previous.device, inode == previous.inode, size == previous.size,
              permissions == previous.permissions ||
                (permissions == 0o777 && [0o600, 0o644].contains(previous.permissions))
        else { return false }
        if modifiedSeconds == previous.modifiedSeconds && modifiedNanoseconds == previous.modifiedNanoseconds {
            return changedSeconds == previous.changedSeconds && changedNanoseconds == previous.changedNanoseconds
        }
        return modifiedSeconds == changedSeconds && modifiedNanoseconds == changedNanoseconds &&
            previous.modifiedSeconds == previous.changedSeconds && previous.modifiedNanoseconds == previous.changedNanoseconds
    }

    func matchesSMBArchive(_ previous: Self) -> Bool {
        smbContentID != nil && smbContentID == previous.smbContentID && isSMBRefreshCandidate(from: previous)
    }

    // A snapshot hint only. ACLs and network volumes can override mode bits,
    // so the actual write attempt remains authoritative.
    var hasNoWriteBits: Bool { permissions & 0o222 == 0 }

    func differsOnlyInChangeTime(from other: Self) -> Bool {
        device == other.device && inode == other.inode && size == other.size &&
        permissions == other.permissions && modifiedSeconds == other.modifiedSeconds &&
        modifiedNanoseconds == other.modifiedNanoseconds &&
        (changedSeconds != other.changedSeconds || changedNanoseconds != other.changedNanoseconds)
    }

    static func isSMB(_ descriptor: Int32) -> Bool {
        var volume = statfs()
        return fstatfs(descriptor, &volume) == 0 &&
            withUnsafeBytes(of: volume.f_fstypename) { $0.prefix(6).elementsEqual("smbfs\0".utf8) }
    }

    // Directory enumeration can replace macOS's provisional mode (0644)
    // with the share's synthetic mode (0777). Only a fresh, separately
    // validated open may use this hint. Never use it for commit checks.
    func isSMBModeRefresh(from previous: Self, handle: FileHandle) -> Bool {
        guard permissions != previous.permissions, permissions & previous.permissions == previous.permissions,
              previous.permissions & 0o600 == 0o600, device == previous.device,
              inode == previous.inode, size == previous.size,
              modifiedSeconds == previous.modifiedSeconds, modifiedNanoseconds == previous.modifiedNanoseconds,
              changedSeconds == previous.changedSeconds, changedNanoseconds == previous.changedNanoseconds
        else { return false }
        return Self.isSMB(handle.fileDescriptor)
    }

    private init(_ info: stat) {
        device = info.st_dev; inode = info.st_ino; size = info.st_size
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
        permissions = info.st_mode & 0o777
    }
    init(handle: FileHandle) throws {
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else {
            let code = errno
            throw NUPError(L10n.text("Dateistand konnte nicht gelesen werden."), systemCode: code)
        }
        self.init(info)
    }
    init(at url: URL) throws {
        var info = stat()
        let available = url.isFileURL && lstat(url.path, &info) == 0
        guard available, (info.st_mode & S_IFMT) == S_IFREG else {
            let code = available || !url.isFileURL ? nil : errno
            throw NUPError(L10n.text("Die Originaldatei ist nicht mehr verfügbar oder wurde ersetzt. Bitte erneut öffnen."), systemCode: code)
        }
        self.init(info)
    }
    func requireCurrent(at url: URL) throws {
        try require(try FileRevision(at: url) == self,
                    L10n.text("Die Originaldatei wurde inzwischen verändert. Bitte erneut öffnen, bevor du speicherst."))
    }
}

/// Fail early, including for dangling links. Publication still needs an atomic
/// no-replace operation because the destination can appear while writing.
func destinationExists(_ destination: URL) throws -> Bool {
    try require(destination.isFileURL, L10n.text("Nur lokale Dateien werden unterstützt."))
    var info = stat()
    if lstat(destination.path, &info) == 0 { return true }
    let code = errno
    guard code == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
    return false
}

func requireNewDestination(_ destination: URL) throws {
    if try destinationExists(destination) {
        throw NUPError(L10n.text("„\(destination.lastPathComponent)“ existiert bereits. Bitte einen anderen Namen wählen."))
    }
}

func publishFile(_ temporary: URL, to destination: URL,
                 exclusiveRename: TransactionJournal.ExclusiveRename = TransactionJournal.nativeRename) throws {
    // Both operations refuse to overwrite a target created during the job.
    // Some volumes support exclusive rename but cannot create hard links.
    do {
        try exclusiveRename(temporary, destination)
    } catch let error as POSIXError where error.code == .ENOTSUP {
        guard Darwin.link(temporary.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try? FileManager.default.removeItem(at: temporary)
    }
}

final class JobContext: @unchecked Sendable {
    let history: StudioHistory?
    let workers: ZstandardWorkers
    let meter: TransferMeter?
    let network: NetworkBudget?
    let followingBytes: Double?
    let requiresReadback: Bool
    let followingReadbackBytes: Double
    let capacity: OutputSpace.Capacity
    let outputOperations: StagedOutput.Operations
    private let lock = NSCondition()
    private var paused = false
    private var cancelled = false
    private let parent: JobContext?
    private var lastUpdate = Date.distantPast
    private let callback: @Sendable (Double, AppMessage) -> Void

    init(parent: JobContext? = nil, followingBytes: Double? = nil,
         requiresReadback: Bool = false, followingReadbackBytes: Double = 0,
         workers: ZstandardWorkers? = nil, meter: TransferMeter? = nil, network: NetworkBudget? = nil,
         history: StudioHistory? = nil, capacity: OutputSpace.Capacity = OutputSpace.available,
         outputOperations: StagedOutput.Operations = .init(),
         progress: @escaping @Sendable (Double, AppMessage) -> Void = { _, _ in }) {
        self.parent = parent
        self.followingBytes = followingBytes
        self.requiresReadback = requiresReadback
        self.followingReadbackBytes = followingReadbackBytes
        self.workers = parent?.workers ?? workers ?? ZstandardWorkers()
        self.meter = parent?.meter ?? meter
        self.network = parent?.network ?? network
        self.history = parent?.history ?? history
        self.capacity = parent?.capacity ?? capacity
        self.outputOperations = parent?.outputOperations ?? outputOperations
        callback = progress
    }
    func cancel() {
        lock.lock()
        cancelled = true
        lock.broadcast()
        lock.unlock()
    }

    func setPaused(_ value: Bool) {
        lock.lock()
        paused = value
        meter?.setPaused(value)
        if !value { lock.broadcast() }
        lock.unlock()
    }

    func check() throws {
        try parent?.check()
        lock.lock()
        while paused && !cancelled { lock.wait() }
        let value = cancelled
        lock.unlock()
        if value { throw CancellationError() }
    }
    func waitForRetry(_ delay: TimeInterval) throws {
        // Poll the ancestors as well as this item's cancellation. A skip must
        // be able to interrupt a reconnect without cancelling the whole batch.
        if parent != nil {
            let end = Date(timeIntervalSinceNow: delay)
            repeat {
                try check()
                lock.lock()
                if !cancelled { _ = lock.wait(until: min(end, Date(timeIntervalSinceNow: 0.2))) }
                lock.unlock()
            } while end.timeIntervalSinceNow > 0
            return try check()
        }
        let deadline = Date(timeIntervalSinceNow: delay)
        lock.lock()
        while !cancelled && deadline.timeIntervalSinceNow > 0 { _ = lock.wait(until: deadline) }
        lock.unlock()
        try check()
    }

    func report(_ fraction: Double, _ message: @autoclosure () -> AppMessage, force: Bool = false) throws {
        try check()
        lock.lock()
        let now = Date()
        let emit = force || now.timeIntervalSince(lastUpdate) > 0.08 || fraction >= 1
        if emit { lastUpdate = now }
        lock.unlock()
        if emit { callback(min(1, max(0, fraction)), message()) }
    }
}
