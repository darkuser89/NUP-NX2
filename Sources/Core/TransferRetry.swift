import Foundation
import Darwin

enum TransferRetry {
    static let backoff: [TimeInterval] = [3, 6, 12, 18, 21]
    struct Unavailable: LocalizedError {
        let error: Error
        var failedPath: URL? = nil
        var errorDescription: String? {
            L10n.text("Verbindung weiterhin unterbrochen. \(error.localizedDescription)")
        }
    }

    private struct PathFailure: Error {
        let path: URL
        let error: Error
    }

    // Inside a retry, distinguish source-only and target-only operations
    // from streaming, where a POSIX error may refer to either descriptor.
    static func at<T>(_ path: URL, _ operation: () throws -> T) throws -> T {
        do { return try operation() }
        catch { throw PathFailure(path: path, error: error) }
    }

    static func transient(_ error: Error, paths: [URL]) -> Bool {
        guard !(error is CancellationError) else { return false }
        var failure: NSError? = error as NSError
        var code = (error as? NUPError)?.systemCode
        for _ in 0..<5 {
            guard let current = failure else { break }
            if current.domain == NSPOSIXErrorDomain { code = Int32(clamping: current.code); break }
            failure = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        if let code {
            switch code {
            case ENOTCONN, ENETDOWN, ENETRESET, ENETUNREACH, EHOSTDOWN, EHOSTUNREACH,
                 ESTALE, ETIMEDOUT, ECONNRESET, ECONNABORTED, ECONNREFUSED, EPIPE: return true
            case EIO, ENXIO, ENODEV:
                // /Volumes also contains USB and Thunderbolt drives.
                // A new output path itself may not exist yet.
                if paths.contains(where: { url in
                    let folder = url.deletingLastPathComponent()
                    return (try? folder.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false
                }) { return true }
            case ENOENT: break
            default: return false
            }
        }
        // Some Foundation and NUP errors omit errno. A missing mount is
        // different from a missing file on a still accessible volume.
        return paths.contains { url in
            let parts = url.pathComponents
            guard parts.count > 2, parts[1] == "Volumes" else { return false }
            var info = stat()
            return stat("/Volumes/" + parts[2], &info) != 0 && errno != EACCES
        }
    }

    static func run<T>(source: URL, target: URL, context: JobContext,
                       delays: [TimeInterval] = backoff,
                       operation: (_ retry: Bool) throws -> T) throws -> T {
        try retry(paths: [source, target], context: context, delays: delays) { repeated in
            if repeated {
                _ = OutputRecovery.shared.recover(only: target)
                try at(target) { try requireNewDestination(target) }
            }
            return try operation(repeated)
        }
    }

    // After publication only repeat reads. Never clean up, reserve the
    // destination again or run the encoder (or an unlink) a second time.
    static func readPublished<T>(target: URL, context: JobContext, delays: [TimeInterval] = backoff,
                                 operation: (_ retry: Bool) throws -> T) throws -> T {
        try retry(paths: [target], context: context, delays: delays, operation: operation)
    }

    private static func retry<T>(paths: [URL], context: JobContext, delays: [TimeInterval],
                                 operation: (_ retry: Bool) throws -> T) throws -> T {
        var attempt = 0
        while true {
            try context.check()
            do {
                return try operation(attempt > 0)
            } catch {
                let failure = error as? PathFailure
                let cause = failure?.error ?? error
                let path = failure?.path ?? (paths.count == 1 ? paths.first : nil)
                guard !(cause is Unavailable), transient(cause, paths: path.map { [$0] } ?? paths) else { throw cause }
                guard attempt < delays.count else { throw Unavailable(error: cause, failedPath: path) }
                let delay = delays[attempt]
                attempt += 1
                try context.report(0, .localized("Warte auf Verbindung · Versuch \(String(attempt))/\(String(delays.count)) in \(String(Int(delay))) s"), force: true)
                try context.waitForRetry(delay)
            }
        }
    }
}
