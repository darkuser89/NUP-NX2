import Foundation

/// Only count allocations on the destination volume. Never budget space from
/// deleting an original before the replacement has passed verification.
struct OutputSpace {
    struct Capacity: Sendable {
        let read: @Sendable (URL) -> UInt64?
    }

    static let available = Capacity { folder in
        guard let attributes = try? FileManager.default.attributesOfFileSystem(forPath: folder.path),
              let bytes = attributes[.systemFreeSize] as? NSNumber, bytes.int64Value >= 0 else { return nil }
        return bytes.uint64Value
    }

    let required: UInt64
    let estimate: UInt64
    let metadata: UInt64

    init(prefix: UInt64, metadata: UInt64, payloads: [(size: UInt64, raw: Bool)]) throws {
        self.metadata = metadata
        var minimum = prefix, upper = prefix
        for payload in payloads {
            upper = try Self.append(payload.size, to: upper)
            if payload.raw { minimum = try Self.append(payload.size, to: minimum) }
        }
        try bounded(upper, metadata, by: UInt64(Int64.max))
        required = minimum + metadata
        estimate = upper + metadata
    }

    private static func append(_ bytes: UInt64, to offset: UInt64) throws -> UInt64 {
        let start = try aligned(offset)
        try bounded(start, bytes, by: UInt64(Int64.max))
        return start + bytes
    }

    static func check(required: UInt64, free: UInt64) throws {
        guard free < required else { return }
        let need = ByteCountFormatter.string(fromByteCount: Int64(clamping: required), countStyle: .file)
        let have = ByteCountFormatter.string(fromByteCount: Int64(clamping: free), countStyle: .file)
        throw NUPError(L10n.text("Zu wenig Speicherplatz am Ziel. Benötigt werden \(need), verfügbar sind \(have)."))
    }

    func prepare(target: URL, bytes: Double, verification: Bool, context: JobContext) throws -> OutputSpaceMonitor? {
        try context.check()
        let folder = target.deletingLastPathComponent()
        let free = context.capacity.read(folder)
        var notice: AppMessage?
        var monitor: OutputSpaceMonitor?
        if let free {
            try Self.check(required: required, free: free)
            if free < estimate {
                let have = ByteCountFormatter.string(fromByteCount: Int64(clamping: free), countStyle: .file)
                notice = .localized("Am Ziel sind \(have) frei. Ob die komprimierte Ausgabe passt, hängt von den Daten ab.")
                monitor = OutputSpaceMonitor(folder: folder, metadata: metadata, capacity: context.capacity)
            }
        } else {
            notice = .localized("Freier Speicherplatz am Ziel unbekannt.")
        }
        context.meter?.begin(bytes: bytes, verification: verification, followingBytes: context.followingBytes,
                             spaceNotice: notice, readback: context.requiresReadback,
                             followingReadbackBytes: context.followingReadbackBytes)
        return monitor
    }
}

/// A smaller compressed result can still fit. Recheck periodically without
/// querying an SMB server for every block.
final class OutputSpaceMonitor {
    private let folder: URL
    private let metadata: UInt64
    private let capacity: OutputSpace.Capacity
    private var pending = 0

    init(folder: URL, metadata: UInt64, capacity: OutputSpace.Capacity) {
        self.folder = folder
        self.metadata = metadata
        self.capacity = capacity
    }

    func advance(_ count: Int) throws {
        pending += count
        if pending >= 32 << 20 {
            pending = 0
            try checkMetadata()
        }
    }

    func checkMetadata() throws {
        if let free = capacity.read(folder) {
            try OutputSpace.check(required: metadata, free: free)
        }
    }
}
