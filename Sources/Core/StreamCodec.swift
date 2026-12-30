import Foundation
import CryptoKit
import Compression

enum StreamCodec {
    static let chunkSize = 1 << 20

    static func checked(_ code: Int) throws -> Int {
        if ZSTD_isError(code) != 0 { throw NUPError(L10n.text("Zstandard: \(String(describing: String(cString: ZSTD_getErrorName(code))))")) }
        return code
    }

    /// Hash the bytes in transit for SMB drafts. A verification pass uses the
    /// same bounded reads without writing the bytes a second time.
    static func transfer(_ input: FileHandle, output: FileHandle?, hash: Bool, context: JobContext) throws -> Data? {
        var digest = hash ? SHA256() : nil
        while true {
            try context.check()
            let data = try readChunk(input, upTo: chunkSize)
            try context.network?.charge(input, count: data.count, context: context)
            if data.isEmpty { break }
            digest?.update(data: data)
            if let output { try context.write(data, to: output) }
        }
        return digest.map { Data($0.finalize()) }
    }

    static func encode(_ url: URL, output: FileHandle, codec: NUPCompressionCodec = .zstandard,
                       level: Int, planned: FileRevision? = nil, context: JobContext,
                       progress: (Int) throws -> Void = { _ in }) throws -> NUPFile {
        let input = try regularFile(url)
        defer { try? input.close() }
        let revision = try FileRevision(handle: input)
        if let planned {
            try require(revision == planned, L10n.text("Quelldatei wurde beim Packen verändert: \(String(describing: url.lastPathComponent))"))
        }
        let expected = try input.seekToEnd()
        var firstPass = true
        let encoded = try ArchiveFileCompressor.encode(name: url.lastPathComponent, size: expected, output: output,
                                                codec: codec, level: level, context: context) { sink in
            try input.seek(toOffset: 0)
            var hash = SHA256()
            var size: UInt64 = 0
            while true {
                try context.check()
                let data = try readChunk(input, upTo: chunkSize)
                try context.network?.charge(input, count: data.count, context: context)
                if data.isEmpty { break }
                size += UInt64(data.count)
                try require(size <= expected, L10n.text("Quelldatei wurde beim Packen verändert."))
                hash.update(data: data)
                try sink(data)
                if firstPass { try progress(data.count) }
            }
            firstPass = false
            try require(size == expected, L10n.text("Quelldatei wurde beim Packen verändert: \(String(describing: url.lastPathComponent))"))
            return Data(hash.finalize())
        }
        // Equal-length edits and replacements are invisible to byte counts.
        try require(try FileRevision(handle: input) == revision && FileRevision(at: url) == revision,
                    L10n.text("Quelldatei wurde beim Packen verändert."))
        return encoded
    }

    static func consume(_ file: NUPFile, input: FileHandle, context: JobContext,
                        sink: (Data) throws -> Void = { _ in }) throws {
        try input.seek(toOffset: file.offset)
        var remaining = file.storedSize
        var produced: UInt64 = 0
        var hash = SHA256()
        func accept(_ data: Data) throws {
            try require(UInt64(data.count) <= file.size - produced, L10n.text("Dekomprimierte Datei überschreitet ihre deklarierte Größe."))
            produced += UInt64(data.count)
            hash.update(data: data)
            try sink(data)
        }
        if file.codec == 0 {
            while remaining > 0 {
                try context.check()
                let data = try readExactly(input, Int(min(UInt64(chunkSize), remaining)))
                try context.network?.charge(input, count: data.count, context: context)
                remaining -= UInt64(data.count)
                try accept(data)
            }
        } else if file.codec == 2 {
            try consumeLZ4Blocks(file, input: input, context: context, sink: accept)
        } else if file.codec == 1 {
            guard let decoder = ZSTD_createDCtx() else { throw NUPError(L10n.text("Zstandard-Speicher konnte nicht reserviert werden.")) }
            defer { ZSTD_freeDCtx(decoder) }
            _ = try checked(ZSTD_DCtx_setParameter(decoder, ZSTD_d_windowLogMax, 27))
            var buffer = [UInt8](repeating: 0, count: chunkSize)
            var result = 1
            while remaining > 0 {
                try context.check()
                let data = try readExactly(input, Int(min(UInt64(chunkSize), remaining)))
                try context.network?.charge(input, count: data.count, context: context)
                remaining -= UInt64(data.count)
                try data.withUnsafeBytes { source in
                    var inBuffer = ZSTD_inBuffer(src: source.baseAddress, size: source.count, pos: 0)
                    var outputFilled = false
                    repeat {
                        try context.check()
                        let before = inBuffer.pos
                        var count = 0
                        try buffer.withUnsafeMutableBytes { target in
                            var outBuffer = ZSTD_outBuffer(dst: target.baseAddress, size: target.count, pos: 0)
                            result = try checked(ZSTD_decompressStream(decoder, &outBuffer, &inBuffer))
                            count = outBuffer.pos
                            outputFilled = count == target.count
                        }
                        try accept(Data(buffer.prefix(count)))
                        if result == 0 {
                            try require(inBuffer.pos == inBuffer.size && remaining == 0,
                                        L10n.text("Zusätzliche Daten hinter dem Zstandard-Frame."))
                            break
                        }
                        // A full output buffer can require a final empty-input
                        // drain. The decoder may then request the next chunk.
                        if before == inBuffer.size && count == 0 && remaining > 0 { break }
                        try require(count > 0 || inBuffer.pos > before, L10n.text("Zstandard-Decoder macht keinen Fortschritt."))
                    } while inBuffer.pos < inBuffer.size || outputFilled
                }
            }
            try require(result == 0, L10n.text("Abgeschnittener Zstandard-Frame."))
        } else {
            throw NUPError(L10n.text("Unbekannter Kompressionscodec."))
        }
        try require(produced == file.size, L10n.text("Falsche Dateigröße: \(String(describing: file.name))"))
        try require(Data(hash.finalize()) == file.hash, L10n.text("SHA-256 stimmt nicht überein: \(String(describing: file.name))"))
    }

    /// Codec 2 uses the LZ4B extension described in a55uka/nup#43:
    /// independent raw LZ4 blocks with an extent-relative offset table.
    private static func consumeLZ4Blocks(_ file: NUPFile, input: FileHandle, context: JobContext,
                                         sink: (Data) throws -> Void) throws {
        try context.check()
        try require(file.size > 0 && file.storedSize >= 16, L10n.text("Ungültiger LZ4B-Header."))
        let header = try readExactly(input, 16)
        try context.network?.charge(input, count: header.count, context: context)
        let shift = try header.uint(4, 4)
        let count = try header.uint(8, 4)
        try require(try header.bytes(0, 4) == Data("LZ4B".utf8) && (12...16).contains(shift) &&
                    header.uint(12, 4) == 0, L10n.text("Ungültiger LZ4B-Header."))
        let blockSize = UInt64(1) << shift
        // Division avoids overflowing when the declared logical size is huge.
        try require(count == (file.size - 1) / blockSize + 1, L10n.text("Ungültige LZ4B-Blockanzahl."))
        let tableEnd = 16 + (count + 1) * 8
        try require(tableEnd <= file.storedSize, L10n.text("Ungültige LZ4B-Offsettabelle."))
        try bounded(file.offset, file.storedSize, by: UInt64.max)
        // Bound both the input and expanded data by one normal stream chunk.
        // A page of offsets can describe up to 512 MiB of uncompressed data.
        let batchLimit = Int(UInt64(chunkSize) / blockSize)
        var lengths: [Int] = []
        lengths.reserveCapacity(batchLimit)
        var block: UInt64 = 0
        var previousEnd = tableEnd
        // Page the index rather than allocating memory proportional to file size.
        while block < count {
            try context.check()
            let pageCount = min(count - block, 8192)
            let offsets = try readRange(input, offset: file.offset + 16 + block * 8,
                                        count: Int(pageCount + 1) * 8)
            try context.network?.charge(input, count: offsets.count, context: context)
            let first = try offsets.uint(0, 8)
            try require(first == previousEnd, L10n.text("Ungültige LZ4B-Offsettabelle."))
            try input.seek(toOffset: file.offset + first)
            for index in stride(from: 0, to: Int(pageCount), by: batchLimit) {
                try context.check()
                let start = previousEnd
                let batchCount = min(batchLimit, Int(pageCount) - index)
                let size = Int(min(UInt64(batchCount) * blockSize, file.size - block * blockSize))
                // Validate every individual range before using offsets to size a read.
                lengths.removeAll(keepingCapacity: true)
                for i in index..<(index + batchCount) {
                    let end = try offsets.uint((i + 1) * 8, 8)
                    let rawSize = min(blockSize, file.size - block * blockSize)
                    try require(end > previousEnd && end <= file.storedSize && end - previousEnd <= rawSize,
                                L10n.text("Ungültiger LZ4B-Blockbereich."))
                    lengths.append(Int(end - previousEnd))
                    previousEnd = end
                    block += 1
                }
                let data = try readExactly(input, Int(previousEnd - start))
                try context.network?.charge(input, count: data.count, context: context)
                if data.count == size {
                    try sink(data)
                } else {
                    try sink(decodeLZ4Batch(data, lengths: lengths, size: size, blockSize: Int(blockSize), context: context))
                }
                try context.check()
            }
        }
        try require(previousEnd == file.storedSize, L10n.text("Zusätzliche Daten hinter den LZ4B-Blöcken."))
    }

    private static func decodeLZ4Batch(_ data: Data, lengths: [Int], size: Int, blockSize: Int,
                                       context: JobContext) throws -> Data {
        // Reserve one sentinel byte even for the last block. Apple's decoder
        // returns the buffer capacity when the expanded block is too large.
        var result = Data(count: size + 1)
        try data.withUnsafeBytes { source in
            try result.withUnsafeMutableBytes { target in
                var input = source.bindMemory(to: UInt8.self).baseAddress!
                let output = target.bindMemory(to: UInt8.self).baseAddress!
                for (index, length) in lengths.enumerated() {
                    try context.check()
                    let position = index * blockSize
                    let destination = output.advanced(by: position)
                    let expected = min(blockSize, size - position)
                    if length == expected {
                        destination.update(from: input, count: length)
                    } else {
                        let decoded = compression_decode_buffer(destination, expected + 1, input, length, nil, COMPRESSION_LZ4_RAW)
                        try require(decoded == expected, L10n.text("Ungültiger LZ4B-Block oder falsche Blockgröße."))
                    }
                    input = input.advanced(by: length)
                }
            }
        }
        result.removeLast()
        return result
    }
}
