import Foundation

struct CompressionPreview: Sendable {
    enum Source: Sendable {
        case archive(URL, ArchiveConversionOptions)
        case dump(URL, PackOptions)

        func estimate(context: JobContext) throws -> CompressionPreview {
            try context.check()
            switch self {
            case let .dump(url, options):
                let plan = try NUPWriter.plan(source: url, options: options, context: context)
                var sample = Sample()
                for (index, path) in plan.paths.enumerated() {
                    try context.check()
                    sample.include(index, size: path.size, raw: path.codec == .raw)
                }
                return try sample.measure(original: sample.bytes + sample.fixed, codec: options.codec,
                                          level: options.level, context: context) { index, count in
                    let path = plan.paths[index]
                    let file = try regularFile(path.url)
                    defer { try? file.close() }
                    return try readRange(file, offset: (path.size - UInt64(count)) / 2, count: count)
                }
            case let .archive(url, options):
                let archive = try NUPArchive(url: url, context: context, recoverPendingMetadata: false, validation: .browsing)
                let program = try archive.programFiles(for: options.codec, context: context)
                var sample = Sample()
                var seen = Set<NUPFile.ContentKey>()
                for (index, file) in archive.files.enumerated() {
                    try context.check()
                    let target = program.contains(index) ? NUPCompressionCodec.raw : options.codec
                    if seen.insert(.init(size: file.size, digest: file.hash, target: target)).inserted {
                        sample.include(index, size: file.size, raw: target == .raw)
                    }
                }
                sample.fixed += Double(try aligned(128 + UInt64(archive.toc.count)))
                sample.fixed += archive.packages.reduce(0.0) { $0 + Double($1.metaSize) }
                let input = try regularFile(url)
                defer { try? input.close() }
                let result = try sample.measure(original: Double(archive.fileSize), codec: options.codec,
                                                level: options.level, context: context) { index, count in
                    let file = archive.files[index]
                    if file.codec == 0 {
                        return try readRange(input, offset: file.offset + (file.size - UInt64(count)) / 2, count: count)
                    }
                    // Compressed streams must start at a frame boundary. Do not
                    // decode an entire multi-GB file just to collect a prefix.
                    var data = Data()
                    do {
                        try StreamCodec.consume(file, input: input, context: context) { chunk in
                            data.append(chunk.prefix(count - data.count))
                            if data.count == count && file.size > UInt64(count) { throw SampleComplete() }
                        }
                    } catch is SampleComplete {}
                    return data
                }
                try archive.revision.requireCurrent(at: url)
                return result
            }
        }
    }

    let original: Double
    let estimated: Double
    let sampledBytes: Int
    private struct SampleComplete: Error {}

    private struct Sample {
        var fixed = 0.0
        var bytes = 0.0
        var candidates: [(index: Int, size: UInt64)] = []

        mutating func include(_ index: Int, size: UInt64, raw: Bool) {
            guard size > 0 else { return }
            if raw { fixed += Double(size); return }
            bytes += Double(size)
            let position = candidates.firstIndex { $0.size < size } ?? candidates.count
            guard position < 6 else { return }
            candidates.insert((index, size), at: position)
            if candidates.count > 6 { candidates.removeLast() }
        }

        func measure(original: Double, codec: NUPCompressionCodec, level: Int, context: JobContext,
                     read: (Int, Int) throws -> Data) throws -> CompressionPreview {
            var sampled = 0, stored = 0
            var block = LZ4BlockCompressor()
            for candidate in candidates {
                try context.check()
                let data = try read(candidate.index, Int(min(1 << 20, candidate.size)))
                sampled += data.count
                var encoded = 0
                switch codec {
                case .raw: encoded = data.count
                case .zstandard:
                    _ = try ArchiveFileCompressor.encodeZstandard(size: UInt64(data.count), level: level,
                        context: context, read: { sink in try sink(data); return Data() },
                        write: { encoded += $0.count })
                case .lz4b:
                    encoded = 24
                    for offset in stride(from: 0, to: data.count, by: 65536) {
                        try context.check()
                        let part = try data.bytes(offset, min(65536, data.count - offset))
                        encoded += 8 + block.encode(part).count
                    }
                }
                stored += min(data.count, encoded)
            }
            let ratio = sampled > 0 ? Double(stored) / Double(sampled) : 1
            return CompressionPreview(original: original, estimated: fixed + bytes * ratio, sampledBytes: sampled)
        }
    }
}
