import Foundation
import Compression

/// Encodes one logical file without staging its uncompressed contents on disk.
enum ArchiveFileCompressor {
    static func encode(_ file: NUPFile, input: FileHandle, output: FileHandle,
                       codec: NUPCompressionCodec, level: Int, context: JobContext,
                       progress: (Int) throws -> Void) throws -> NUPFile {
        var firstPass = true
        return try encode(name: file.name, size: file.size, output: output, codec: codec,
                          level: level, context: context) { sink in
            try StreamCodec.consume(file, input: input, context: context) { data in
                try sink(data)
                if firstPass { try progress(data.count) }
            }
            firstPass = false
            return file.hash
        }
    }

    /// The source streams its bytes and returns their digest. Only a RAW fallback needs a second pass.
    static func encode(name: String, size: UInt64, output: FileHandle, codec: NUPCompressionCodec,
                       level: Int, context: JobContext, read: ((Data) throws -> Void) throws -> Data) throws -> NUPFile {
        let start = try output.offset()
        // Even a single LZ4B block needs 16 header bytes and two 8-byte offsets.
        var usedCodec: NUPCompressionCodec = size == 0 || (codec == .lz4b && size <= 32) ? .raw : codec
        let digest: Data
        switch usedCodec {
        case .raw:
            digest = try read { try context.write($0, to: output) }
        case .zstandard:
            digest = try encodeZstandard(size: size, level: level, context: context, read: read) {
                try context.write($0, to: output)
            }
        case .lz4b:
            let encoder = try LZ4BlockEncoder(size: size, output: output, context: context)
            digest = try read { try encoder.append($0) }
            try encoder.finish()
        }
        var stored = try output.offset() - start
        if usedCodec != .raw && stored >= size {
            try output.truncate(atOffset: start); try output.seek(toOffset: start)
            context.meter?.beginRawReplay(size: size)
            let rawDigest = try read { data in
                try context.write(data, to: output)
                context.meter?.record(data.count)
            }
            try require(rawDigest == digest, L10n.text("Quelldatei wurde beim Packen verändert."))
            stored = size; usedCodec = .raw
        }
        return NUPFile(name: name, size: size, offset: size == 0 ? 0 : start,
                       storedSize: stored, hash: digest, codec: usedCodec.rawValue)
    }

    // The estimator must reproduce the writer's framing, chunking and final flush exactly.
    static func encodeZstandard(size: UInt64, level: Int, context: JobContext,
                                read: ((Data) throws -> Void) throws -> Data,
                                write: @escaping (Data) throws -> Void) throws -> Data {
        try require((1...19).contains(level), L10n.text("Ungültige Zstandard-Stufe."))
        guard let encoder = ZSTD_createCCtx() else { throw NUPError(L10n.text("Zstandard-Speicher konnte nicht reserviert werden.")) }
        defer { ZSTD_freeCCtx(encoder) }
        _ = try StreamCodec.checked(ZSTD_CCtx_setParameter(encoder, ZSTD_c_compressionLevel, Int32(level)))
        let workers = context.workers.count(size: size, level: level)
        if workers > 1 {
            _ = try StreamCodec.checked(ZSTD_CCtx_setParameter(encoder, ZSTD_c_nbWorkers, Int32(workers)))
            let jobSize = ZstandardWorkers.jobSize(level: level)
            _ = try StreamCodec.checked(ZSTD_CCtx_setParameter(encoder, ZSTD_c_jobSize, Int32(jobSize)))
        }
        _ = try StreamCodec.checked(ZSTD_CCtx_setPledgedSrcSize(encoder, size))
        var buffer = [UInt8](repeating: 0, count: StreamCodec.chunkSize)
        func encodeChunk(_ data: Data, finish: Bool) throws {
            try data.withUnsafeBytes { source in
                var inBuffer = ZSTD_inBuffer(src: source.baseAddress, size: source.count, pos: 0)
                var remaining = 1
                repeat {
                    try context.check()
                    var count = 0
                    try buffer.withUnsafeMutableBytes { target in
                        var outBuffer = ZSTD_outBuffer(dst: target.baseAddress, size: target.count, pos: 0)
                        remaining = try StreamCodec.checked(ZSTD_compressStream2(encoder, &outBuffer, &inBuffer, finish ? ZSTD_e_end : ZSTD_e_continue))
                        count = outBuffer.pos
                    }
                    if count > 0 { try write(Data(buffer.prefix(count))) }
                } while inBuffer.pos < inBuffer.size || (finish && remaining != 0)
            }
        }
        let digest = try read { try encodeChunk($0, finish: false) }
        try encodeChunk(Data(), finish: true)
        return digest
    }
}

extension NUPArchive {
    /// Explicit, read-only analysis. Prefer moderately sized, non-trivial frames from different packages.
    private func levelSamples(context: JobContext) throws -> [NUPFile] {
        typealias Sample = (file: NUPFile, score: Int)
        var best: [Sample] = []
        var perPackage: [Int: Sample] = [:]
        for (index, file) in files.enumerated() {
            if index % 256 == 0 { try context.check() }
            guard file.codec == NUPCompressionCodec.zstandard.rawValue,
                  file.size > 0, file.size <= 4 * 1024 * 1024, file.storedSize <= 5 * 1024 * 1024,
                  let package = packageForNode(directories.count + index) else { continue }
            let score = abs(Int(file.size) - 96 * 1024) + (file.storedSize < 512 ? 256 * 1024 : 0)
            if score < (perPackage[package]?.score ?? Int.max) { perPackage[package] = (file, score) }
            if best.count == 4 && score >= best[3].score { continue }
            guard !best.contains(where: { $0.file.offset == file.offset }) else { continue }
            best.insert((file, score), at: best.firstIndex { score < $0.score } ?? best.endIndex)
            if best.count > 4 { best.removeLast() }
        }
        // Shared data extents count once, even when referenced by multiple packages.
        let preferred = perPackage.values.sorted { ($0.score, $0.file.offset) < ($1.score, $1.file.offset) }
        var selected: [NUPFile] = []
        for sample in preferred + best where !selected.contains(where: { $0.offset == sample.file.offset }) {
            selected.append(sample.file)
            if selected.count == 4 { break }
        }
        return selected
    }

    func estimateZstandardLevel(context: JobContext) throws -> ZstandardLevelEstimate {
        try context.check()
        let samples = try levelSamples(context: context)
        guard !samples.isEmpty else { return ZstandardLevelEstimate(candidates: [], samples: 0) }
        let revision = try self.revision.revalidated(at: url, context: context, verifyPayload: false)
        let input = try regularFile(url)
        defer { try? input.close() }
        try require(FileRevision(handle: input) == revision, L10n.text("Die NUP wurde verändert. Bitte erneut öffnen."))
        var levels = Array(1...19)
        var checked = 0
        for file in samples {
            try context.check()
            var plain = Data()
            try StreamCodec.consume(file, input: input, context: context) { plain.append($0) }
            let stored = try readRange(input, offset: file.offset, count: Int(file.storedSize))
            var matches: [Int] = []
            for (index, level) in levels.enumerated() {
                let progress = (Double(checked) + Double(index) / Double(levels.count)) / Double(samples.count)
                try context.report(progress, .localized("Vergleiche Zstandard-Stufe \(String(level)) …"))
                var encoded = Data()
                _ = try ArchiveFileCompressor.encodeZstandard(size: file.size, level: level, context: context) { sink in
                    for start in stride(from: 0, to: plain.count, by: StreamCodec.chunkSize) {
                        try sink(plain[start..<min(start + StreamCodec.chunkSize, plain.count)])
                    }
                    return file.hash
                } write: { encoded.append($0) }
                if encoded == stored { matches.append(level) }
            }
            checked += 1
            levels = matches
            if levels.isEmpty { break }
        }
        try context.check()
        try revision.requireCurrent(at: url)
        return ZstandardLevelEstimate(candidates: levels, samples: checked)
    }
}

/// Independent 64-KiB LZ4B blocks with a paged, extent-relative offset table.
private final class LZ4BlockEncoder {
    private let output: FileHandle
    private let context: JobContext
    private let start: UInt64
    private let blocks: UInt64
    private var writtenBlocks: UInt64 = 0
    private var writtenOffsets: UInt64 = 0
    private var offsets = Data()
    private var pending = Data()
    private var payload = Data()
    private var nextOffset: UInt64
    private var block = LZ4BlockCompressor()

    init(size: UInt64, output: FileHandle, context: JobContext) throws {
        self.output = output; self.context = context
        start = try output.offset()
        blocks = (size - 1) / 65536 + 1
        try require(blocks <= UInt64(UInt32.max), L10n.text("Datei überschreitet das LZ4B-Blocklimit."))
        let tableEnd = 16 + (blocks + 1) * 8
        nextOffset = tableEnd
        try bounded(start, tableEnd, by: UInt64(Int64.max))
        var header = Data("LZ4B".utf8)
        header.appendLE(16, width: 4); header.appendLE(blocks, width: 4); header.appendLE(0, width: 4)
        try context.write(header, to: output)
        try output.seek(toOffset: start + tableEnd)
        offsets.appendLE(tableEnd, width: 8)
    }

    func append(_ data: Data) throws {
        var position = 0
        while position < data.count {
            try context.check()
            let take = min(65536 - pending.count, data.count - position)
            pending.append(try data.bytes(position, take)); position += take
            if pending.count == 65536 { try writeBlock(pending); pending.removeAll(keepingCapacity: true) }
        }
    }

    private func writeBlock(_ data: Data) throws {
        try context.check()
        let encoded = block.encode(data)
        payload.append(encoded)
        nextOffset += UInt64(encoded.count)
        writtenBlocks += 1
        offsets.appendLE(nextOffset, width: 8)
        if payload.count >= StreamCodec.chunkSize { try flushData() }
        if offsets.count >= 65536 { try flushOffsets() }
    }

    private func flushData() throws {
        guard !payload.isEmpty else { return }
        try context.write(payload, to: output)
        payload.removeAll(keepingCapacity: true)
    }

    private func flushOffsets() throws {
        try flushData()
        let end = try output.offset()
        try output.seek(toOffset: start + 16 + writtenOffsets * 8)
        try context.write(offsets, to: output)
        writtenOffsets += UInt64(offsets.count / 8)
        offsets.removeAll(keepingCapacity: true)
        try output.seek(toOffset: end)
    }

    func finish() throws {
        if !pending.isEmpty { try writeBlock(pending) }
        try require(writtenBlocks == blocks, L10n.text("Ungültige LZ4B-Blockanzahl."))
        try flushOffsets()
    }
}

struct LZ4BlockCompressor {
    private var buffer = [UInt8](repeating: 0, count: 65536)
    private var scratch = [UInt8](repeating: 0, count: compression_encode_scratch_buffer_size(COMPRESSION_LZ4_RAW))

    mutating func encode(_ data: Data) -> Data {
        precondition(!data.isEmpty && data.count <= 65536)
        let count = data.withUnsafeBytes { source in
            buffer.withUnsafeMutableBufferPointer { target in
                scratch.withUnsafeMutableBytes { scratch in
                    compression_encode_buffer(target.baseAddress!, data.count - 1,
                        source.bindMemory(to: UInt8.self).baseAddress!, source.count,
                        scratch.baseAddress, COMPRESSION_LZ4_RAW)
                }
            }
        }
        return count > 0 ? Data(buffer.prefix(count)) : data
    }
}
