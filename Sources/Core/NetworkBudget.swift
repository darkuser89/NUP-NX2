import Foundation
import Darwin

/// One budget per job, shared with child contexts and readbacks. Count the
/// actual stored bytes at the file handle, not the decoded game size.
final class NetworkBudget: @unchecked Sendable {
    static let preference = "networkLimitMBps"
    let bytesPerSecond: Double
    private let lock = NSLock()
    private var next = 0.0
    private var recent = [Endpoint]()

    private final class Endpoint {
        weak var handle: FileHandle?
        let remote: Bool
        init(_ handle: FileHandle, remote: Bool) {
            self.handle = handle
            self.remote = remote
        }
    }

    init?(megabytes: Int) {
        guard megabytes > 0 else { return nil }
        bytesPerSecond = Double(min(10_000, megabytes)) * 1_000_000
    }

    private func isRemote(_ handle: FileHandle) -> Bool {
        if let hit = lock.withLock({ recent.first(where: { $0.handle === handle }) }) { return hit.remote }
        var info = statfs()
        guard fstatfs(handle.fileDescriptor, &info) == 0 else { return true }
        let remote = info.f_flags & UInt32(MNT_LOCAL) == 0
        return lock.withLock {
            recent.removeAll { $0.handle == nil }
            if recent.count >= 8 { recent.removeFirst() }
            recent.append(Endpoint(handle, remote: remote))
            return remote
        }
    }

    // Allow one short burst. This avoids sleeping separately for thousands
    // of small blocks, while long idle periods do not accumulate credit.
    func reserve(_ count: Int, now: Double) -> Double {
        guard count > 0 else { return 0 }
        return lock.withLock {
            next = max(next, now - 65536 / bytesPerSecond) + Double(count) / bytesPerSecond
            let delay = next - now
            return delay > 0.002 ? delay : 0
        }
    }

    func charge(_ handle: FileHandle, count: Int, context: JobContext) throws {
        guard count > 0, isRemote(handle) else { return }
        let delay = reserve(count, now: ProcessInfo.processInfo.systemUptime)
        if delay > 0 { try context.waitForRetry(delay) }
    }
}

extension JobContext {
    func write(_ data: Data, to output: FileHandle) throws {
        try network?.charge(output, count: data.count, context: self)
        try autoreleasepool { try output.write(contentsOf: data) }
    }
}
