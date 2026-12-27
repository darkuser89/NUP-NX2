import Foundation
import CryptoKit
import Compression

enum StreamCodec {
    static let chunkSize = 1 << 20

    static func checked(_ code: Int) throws -> Int {
        if ZSTD_isError(code) != 0 { throw NUPError(L10n.text("Zstandard: \(String(describing: String(cString: ZSTD_getErrorName(code))))")) }
        return code
    }

    static func copy(_ input: FileHandle, output: FileHandle, context: JobContext) throws {
        while true {
            try context.check()
            let data = try input.read(upToCount: chunkSize) ?? Data()
            try context.network?.charge(input, count: data.count, context: context)
            if data.isEmpty { break }
            try context.write(data, to: output)
        }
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
                let data = try input.read(upToCount: chunkSize) ?? Data()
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
        var buffer = [UInt8](repeating: 0, count: Int(blockSize) + 1)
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
            for index in 0..<Int(pageCount) {
                try context.check()
                let start = try offsets.uint(index * 8, 8)
                let end = try offsets.uint((index + 1) * 8, 8)
                let rawSize = Int(min(blockSize, file.size - block * blockSize))
                try require(start >= tableEnd && start < end && end <= file.storedSize &&
                            end - start <= UInt64(rawSize), L10n.text("Ungültiger LZ4B-Blockbereich."))
                let data = try readExactly(input, Int(end - start))
                try context.network?.charge(input, count: data.count, context: context)
                if data.count == rawSize {
                    try sink(data)
                } else {
                    let decoded = data.withUnsafeBytes { source in
                        buffer.withUnsafeMutableBufferPointer { target in
                            // An extra byte detects output exceeding the declared size;
                            // Apple's decoder returns capacity when output is truncated.
                            compression_decode_buffer(target.baseAddress!, rawSize + 1,
                                source.bindMemory(to: UInt8.self).baseAddress!, source.count,
                                nil, COMPRESSION_LZ4_RAW)
                        }
                    }
                    try require(decoded == rawSize, L10n.text("Ungültiger LZ4B-Block oder falsche Blockgröße."))
                    try sink(Data(buffer.prefix(decoded)))
                }
                previousEnd = end
                block += 1
            }
        }
        try require(previousEnd == file.storedSize, L10n.text("Zusätzliche Daten hinter den LZ4B-Blöcken."))
    }
}
