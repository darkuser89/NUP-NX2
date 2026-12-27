import Darwin
import Foundation
import ImageIO

/// Quick Look only needs one image. Never open a full NUPArchive here: that
/// would read the file tree and could run recovery on the user's original.
struct CartridgeReader {
    static let byteLimit = 1 << 20
    static let readLimit = 8
    private(set) var bytesRead = 0
    private(set) var readCount = 0
    private var descriptor: Int32 = -1
    private var detailed = false
    var shouldStop: () -> Bool = { false }

    mutating func cover(at url: URL, pixels: Int) -> CGImage? {
        guard pixels > 0 else { bytesRead = 0; readCount = 0; return nil }
        guard let size = openFile(url) else { return nil }
        defer { close(descriptor); descriptor = -1 }
        return try? findImage(size: size, pixels: min(576, pixels))
    }

    private mutating func openFile(_ url: URL) -> Int? {
        bytesRead = 0
        readCount = 0
        guard url.isFileURL, !Task.isCancelled, !shouldStop() else { return nil }
        descriptor = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        }
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard !shouldStop(), fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 240 else {
            close(descriptor); descriptor = -1
            return nil
        }
        _ = fcntl(descriptor, F_RDAHEAD, 0)
        return Int(info.st_size)
    }

    private enum Failure: Error { case unavailable }

    private mutating func read(_ offset: Int, _ count: Int) throws -> Data {
        guard !Task.isCancelled, !shouldStop(), offset >= 0, count > 0, count <= (detailed ? 5 << 20 : Self.byteLimit) - bytesRead,
              readCount < (detailed ? 40 : Self.readLimit) else { throw Failure.unavailable }
        readCount += 1
        var data = Data(count: count)
        let actual = data.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, count, off_t(offset)) }
        guard actual == count else { throw Failure.unavailable }
        bytesRead += count
        return data
    }

    private struct Layout {
        let toc, length, count, start, end: Int
        let table: Data
        let offsets: [Int]
    }

    private mutating func layout(size: Int) throws -> Layout? {
        let h = try read(0, 128)
        guard h.starts(with: [78, 85, 80, 1]), h.u16(4) >= 128, h.u16(6) >= 1, h.u32(76) == 0,
              let toc = h.offset(8), let length = h.offset(16), let blob = h.offset(56), let declared = h.offset(64),
              toc >= h.u16(4), toc <= size, length >= 112, length <= size - toc,
              blob <= size, blob % 16 == 0 || blob == size else { return nil }
        let trailing = toc != h.u16(4)
        let start: Int, end: Int
        if trailing {
            guard h.u16(4) == 128, toc % 16 == 0, toc + length == size,
                  (blob == size && declared >= size) || (declared == size && blob >= 240 && blob < toc) else { return nil }
            start = blob == size ? 128 : blob
            end = toc
        } else {
            guard declared == size, blob >= toc + length, blob % 16 == 0 else { return nil }
            start = toc + length
            end = size
        }
        let count = h.u32(72)
        guard count > 0, count <= (length - 48) / 64 else { return nil }
        // A single small read, even for containers with hundreds of DLCs.
        let entries = min(count, detailed ? 4096 : 64)
        let table = try read(toc, 48 + entries * 64)
        guard table.starts(with: [84, 79, 67, 1]), table.u32(4) == count else { return nil }
        let offsets = (0..<entries).map { 48 + $0 * 64 }
        return Layout(toc: toc, length: length, count: count, start: start, end: end, table: table, offsets: offsets)
    }

    private mutating func findImage(size: Int, pixels: Int) throws -> CGImage? {
        guard let layout = try layout(size: size) else { return nil }
        let table = layout.table, offsets = layout.offsets
        for i in offsets.filter({ table[$0 + 24] == 0 }) + offsets.filter({ table[$0 + 24] != 0 }) {
            let size = table.u32(i + 40)
            guard size >= 8, size <= 64 << 20, let offset = table.offset(i + 32),
                  offset >= layout.start, offset <= layout.end, size <= layout.end - offset else { continue }
            if let image = try metadata(at: offset, size: size, pixels: pixels) { return image }
        }
        return nil
    }

    /// Keep nearby TLV headers in one buffer. Read only the missing suffix of
    /// a cover and skip other payloads by length, including language variants.
    private mutating func metadata(at base: Int, size: Int, pixels: Int, wantsCover: Bool = true,
                                   text: ((Int, String) -> Void)? = nil) throws -> CGImage? {
        let prefix = try read(base, min(size, 32 * 1024))
        func field(_ offset: Int, _ length: Int, reader: inout Self) throws -> Data {
            if offset >= prefix.count { return try reader.read(base + offset, length) }
            let end = offset + length
            var value = prefix.subdata(in: offset..<min(end, prefix.count))
            if end > prefix.count { value.append(try reader.read(base + prefix.count, end - prefix.count)) }
            return value
        }
        var cursor = 0
        var localized: Range<Int>?
        var cover: CGImage?
        for _ in 0..<32 {
            if cursor == size { break }
            guard size - cursor >= 8 else { return nil }
            let record = try field(cursor, 8, reader: &self)
            let length = record.u32(4)
            cursor += 8
            guard record.u16(2) == 0, length <= size - cursor else { return nil }
            let type = record.u16(0)
            if let text, (4...6).contains(type), (1...4096).contains(length),
               let value = String(data: try field(cursor, length, reader: &self), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty, value.rangeOfCharacter(from: .controlCharacters) == nil {
                text(type, value)
            } else if wantsCover, cover == nil, type == 3, length > 0, length <= Self.byteLimit {
                let data = try field(cursor, length, reader: &self)
                cover = Self.decode(data, pixels: pixels)
                if cover != nil && text == nil { return cover }
            } else if type == 10 {
                localized = cursor..<(cursor + length)
            }
            cursor += length
        }

        // The first usable localized icon is enough. Avoid reading every
        // language's image just to choose a thumbnail.
        guard wantsCover, cover == nil, let localized else { return cover }
        cursor = localized.lowerBound
        for _ in 0..<3 where localized.upperBound - cursor >= 6 {
            let tagSize = Int(try field(cursor, 1, reader: &self)[0])
            cursor += 1
            guard tagSize > 0, tagSize <= localized.upperBound - cursor - 4 else { return nil }
            cursor += tagSize
            let length = try field(cursor, 4, reader: &self).u32(0)
            cursor += 4
            guard length <= localized.upperBound - cursor else { return nil }
            if length > 0, length <= Self.byteLimit,
               let image = Self.decode(try field(cursor, length, reader: &self), pixels: pixels) { return image }
            cursor += length
        }
        return nil
    }

    private static func decode(_ data: Data, pixels: Int) -> CGImage? {
        guard !Task.isCancelled,
              data.starts(with: [255, 216, 255]) || data.starts(with: [137,80,78,71,13,10,26,10]),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, (1...4096).contains(width),
              let height = props[kCGImagePropertyPixelHeight] as? Int, (1...4096).contains(height),
              width * height <= 4_194_304 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

// These fixed-width reads are only used on complete, size-checked records.
private extension Data {
    func u64(_ index: Int) -> UInt64 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index, as: UInt64.self) }.littleEndian
    }
    func u16(_ index: Int) -> Int {
        Int(withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index, as: UInt16.self) }.littleEndian)
    }
    func u32(_ index: Int) -> Int {
        Int(withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index, as: UInt32.self) }.littleEndian)
    }
    func offset(_ index: Int) -> Int? {
        Int(exactly: withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index, as: UInt64.self) }.littleEndian)
    }
}

enum GameIconArtwork {
    static func size(for cover: CGImage, side: CGFloat) -> CGSize {
        let scale = side / CGFloat(max(cover.width, cover.height))
        return CGSize(width: CGFloat(cover.width) * scale, height: CGFloat(cover.height) * scale)
    }

    static func draw(cover: CGImage, in context: CGContext, rect: CGRect? = nil) {
        // Quick Look may round the requested dimensions to whole device pixels.
        let bounds = rect ?? context.boundingBoxOfClipPath
        let factor = min(bounds.width / CGFloat(cover.width), bounds.height / CGFloat(cover.height))
        guard factor.isFinite, factor > 0 else { return }
        let width = CGFloat(cover.width) * factor, height = CGFloat(cover.height) * factor
        context.interpolationQuality = .high
        context.draw(cover, in: CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                                      width: width, height: height))
    }
}

enum CartridgeArtwork {
    private static let frame = CGRect(x: 180, y: 32, width: 664, height: 960)

    static func size(height: CGFloat) -> CGSize {
        CGSize(width: height * frame.width / frame.height, height: height)
    }

    /// Coordinates match drawCartridge in script/generate_icon.swift.
    /// Reserve a square for the full game art between the emblem and barcode.
    static func draw(card: CGImage, cover: CGImage, in context: CGContext) {
        // Quick Look may supply a Retina bitmap in device pixels or a context
        // already scaled to points. Fit the actual user-space drawing area.
        let bounds = context.boundingBoxOfClipPath
        let scale = min(bounds.width / frame.width, bounds.height / frame.height)
        guard scale.isFinite, scale > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -frame.midX, y: -frame.midY)
        context.interpolationQuality = .high
        let artwork = CGRect(x: 229, y: 208, width: 566, height: 566)
        let bottomHeight = 1024 * artwork.minY / 248
        let topHeight = 1024 * (1024 - artwork.maxY) / 300
        context.saveGState()
        // Overlap both clips along the straight edges. Adjacent antialiased
        // clips would leave a hairline on Finder's light icon background.
        context.clip(to: CGRect(x: 0, y: 0, width: 1024, height: 528))
        context.draw(card, in: CGRect(x: 0, y: 0, width: 1024, height: bottomHeight))
        context.restoreGState()
        context.saveGState()
        context.clip(to: CGRect(x: 0, y: 491, width: 1024, height: 533))
        context.draw(card, in: CGRect(x: 0, y: 1024 - topHeight, width: 1024, height: topHeight))
        context.restoreGState()
        context.setFillColor(gray: 0.08, alpha: 1)
        context.fill(artwork)
        GameIconArtwork.draw(cover: cover, in: context, rect: artwork)
    }
}

struct FinderPreviewInfo {
    let size: Int
    let titleID: String
    let packages: Int
    let updates: Int
    let dlcs: Int
    var title: String?
    var version: String?
    var publisher: String?
    var compression: String?
    var cover: CGImage?
}

extension CartridgeReader {
    /// Explicit Quick Look previews only. The automatic thumbnail path retains
    /// its independent 1 MiB limit. Never unpack files or run archive recovery.
    mutating func preview(at url: URL) -> FinderPreviewInfo? {
        guard let size = openFile(url) else { return nil }
        detailed = true
        defer { close(descriptor); descriptor = -1; detailed = false }
        guard let layout = try? layout(size: size), layout.offsets.count == layout.count else { return nil }
        let table = layout.table, rows = layout.offsets
        guard rows.allSatisfy({ table[$0 + 24] <= 4 }),
              let first = rows.first(where: { table[$0 + 24] == 0 }) ?? rows.first else { return nil }
        let updates = rows.filter { table[$0 + 24] == 1 }
        let latest = updates.max { table.u32($0 + 20) < table.u32($1 + 20) } ?? first
        var info = FinderPreviewInfo(size: size, titleID: String(format: "%016llX", table.u64(first)),
                                      packages: rows.count, updates: updates.count,
                                      dlcs: rows.filter { table[$0 + 24] == 2 }.count)
        for i in first == latest ? [first] : [first, latest] {
            let length = table.u32(i + 40)
            guard let base = table.offset(i + 32), length >= 8, length <= 64 << 20,
                  base >= layout.start, base <= layout.end, length <= layout.end - base else { continue }
            // Reuse the same prefix read for the cover and the text fields.
            let cover = try? metadata(at: base, size: length, pixels: 512, wantsCover: info.cover == nil) { type, value in
                if type == 4 && i == latest { info.version = value }
                if type == 5 && info.title == nil { info.title = value }
                if type == 6 && info.publisher == nil { info.publisher = value }
            }
            if let cover { info.cover = cover }
        }
        let v = table.u32(latest + 20)
        if info.version == nil && v > 0 { info.version = "\(v >> 16).\((v >> 8) & 255).\(v & 255)" }
        // Only claim a codec mix when the complete file table fits the budget.
        let dirs = table.u64(8), files = table.u64(16)
        guard table.count <= layout.length, dirs <= UInt64((layout.length - table.count) / 24),
              files > 0, files <= (3 << 20) / 80 else { return info }
        let start = table.count + Int(dirs) * 24, length = Int(files) * 80
        guard start <= layout.length - length,
              let data = try? read(layout.toc + start, length) else { return info }
        var codecs = Set<UInt8>()
        for offset in stride(from: 0, to: length, by: 80) where data.u64(offset + 8) > 0 {
            guard data[offset + 64] <= 2 else { return info }
            codecs.insert(data[offset + 64])
        }
        if !codecs.isEmpty {
            info.compression = codecs.sorted().map { ["RAW", "Zstandard", "LZ4B"][Int($0)] }.joined(separator: " + ")
        }
        return info
    }
}
