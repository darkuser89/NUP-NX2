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
            digest = try read { try output.write(contentsOf: $0) }
        case .zstandard:
            try require((1...19).contains(level), L10n.text("Ungültige Zstandard-Stufe."))
            guard let encoder = ZSTD_createCCtx() else { throw NUPError(L10n.text("Zstandard-Speicher konnte nicht reserviert werden.")) }
            defer { ZSTD_freeCCtx(encoder) }
            _ = try StreamCodec.checked(ZSTD_CCtx_setParameter(encoder, ZSTD_c_compressionLevel, Int32(level)))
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
                        if count > 0 { try output.write(contentsOf: Data(buffer.prefix(count))) }
                    } while inBuffer.pos < inBuffer.size || (finish && remaining != 0)
                }
            }
            digest = try read { try encodeChunk($0, finish: false) }
            try encodeChunk(Data(), finish: true)
        case .lz4b:
            let encoder = try LZ4BlockEncoder(size: size, output: output, context: context)
            digest = try read { try encoder.append($0) }
            try encoder.finish()
        }
        var stored = try output.offset() - start
        if usedCodec != .raw && stored >= size {
            try output.truncate(atOffset: start); try output.seek(toOffset: start)
            let rawDigest = try read { try output.write(contentsOf: $0) }
            try require(rawDigest == digest, L10n.text("Quelldatei wurde beim Packen verändert."))
            stored = size; usedCodec = .raw
        }
        return NUPFile(name: name, size: size, offset: size == 0 ? 0 : start,
                       storedSize: stored, hash: digest, codec: usedCodec.rawValue)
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
    private var buffer = [UInt8](repeating: 0, count: 65536)
    private var scratch = [UInt8](repeating: 0, count: compression_encode_scratch_buffer_size(COMPRESSION_LZ4_RAW))

    init(size: UInt64, output: FileHandle, context: JobContext) throws {
        self.output = output; self.context = context
        start = try output.offset()
        blocks = (size - 1) / 65536 + 1
        try require(blocks <= UInt64(UInt32.max), L10n.text("Datei überschreitet das LZ4B-Blocklimit."))
        let tableEnd = 16 + (blocks + 1) * 8
        try bounded(start, tableEnd, by: UInt64(Int64.max))
        var header = Data("LZ4B".utf8)
        header.appendLE(16, width: 4); header.appendLE(blocks, width: 4); header.appendLE(0, width: 4)
        try output.write(contentsOf: header)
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
        let count = data.withUnsafeBytes { source in
            buffer.withUnsafeMutableBufferPointer { target in
                scratch.withUnsafeMutableBytes { scratch in
                    compression_encode_buffer(target.baseAddress!, data.count - 1,
                        source.bindMemory(to: UInt8.self).baseAddress!, source.count,
                        scratch.baseAddress, COMPRESSION_LZ4_RAW)
                }
            }
        }
        try output.write(contentsOf: count > 0 ? Data(buffer.prefix(count)) : data)
        writtenBlocks += 1
        offsets.appendLE(try output.offset() - start, width: 8)
        if offsets.count >= 65536 { try flushOffsets() }
    }

    private func flushOffsets() throws {
        let end = try output.offset()
        try output.seek(toOffset: start + 16 + writtenOffsets * 8)
        try output.write(contentsOf: offsets)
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
