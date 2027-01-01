import Foundation
import ImageIO
import UniformTypeIdentifiers

enum LibraryMetadataReader {
    static func read(_ url: URL, context: JobContext) throws -> LibraryMetadataResult {
        try context.check()
        // Library previews never recover journals or write to the user's NUP.
        let archive = try NUPArchive(url: url, context: context, recoverPendingMetadata: false, validation: .browsing)
        try context.check()
        var result = metadata(from: archive.packages, compression: archive.compression)
        result.item.revision = try archive.revision.revalidated(at: url, context: context, verifyPayload: false)
        result.item.archiveHeader = archive.header
        return result
    }

    static func metadata(from packages: [NUPPackage], compression: ArchiveCompressionSummary? = nil) -> LibraryMetadataResult {
        let ordered = packages.filter { $0.kind == 0 } + packages.filter { $0.kind != 0 }
        var title: String?, thumbnail: Data?
        for package in ordered {
            let profile = MetadataProfile.specification
            if title == nil {
                title = readableText(package.metadata[profile.type(5)]) ??
                    localizedValue(package.metadata[profile.type(9)], transform: readableText)
            }
            if thumbnail == nil {
                thumbnail = package.metadata[profile.type(3)].flatMap(makeThumbnail) ??
                    localizedValue(package.metadata[profile.type(10)], transform: makeThumbnail)
            }
            if title != nil && thumbnail != nil { break }
        }
        var item = LibraryItemMetadata(title: title, hasCover: thumbnail != nil)
        item.includesGame = ordered.contains { $0.kind == 0 || $0.kind == 1 }
        item.titleID = ordered.first { $0.titleID != 0 && (!item.includesGame || $0.kind <= 1) }?.titleID
        item.publisher = ordered.lazy.filter { !item.includesGame || $0.kind <= 1 }
            .compactMap { readableText($0.metadata[6]) }.first
        item.hasPublisher = item.publisher != nil
        item.packages = packages.prefix(LibraryPackageSummary.limit).map(LibraryPackageSummary.init)
        let latest = latestUpdate(in: packages) ?? ordered.first
        if let latest {
            let display = readableText(latest.metadata[4])
            item.hasDisplayVersion = display != nil
            item.internalVersion = latest.version
            item.displayVersion = display ?? (latest.version == 0 ? nil : latest.versionString)
        }
        item.dlcCount = packages.filter { $0.kind == 2 }.count
        item.compression = compression
        return LibraryMetadataResult(item: item, thumbnail: thumbnail)
    }

    static func latestUpdate(in packages: [NUPPackage]) -> NUPPackage? {
        packages.lazy.filter { $0.kind == 1 }.max { $0.version < $1.version }
    }

    static func editorPackage(in packages: [NUPPackage]) -> Int {
        // Only the newest update supplies the library's displayed version.
        let update = latestUpdate(in: packages)
        if let update, readableText(update.metadata[4]) == nil { return update.id }
        return packages.first { $0.kind == 0 }?.id ?? update?.id ?? 0
    }

    static func readableText(_ data: Data?) -> String? {
        guard let data, data.count <= 65536, let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return trimmed
    }

    private static func localizedValue<T>(_ data: Data?, transform: (Data) -> T?) -> T? {
        guard let data, let values = try? MetadataCodec.localized(data) else { return nil }
        var visited = Set<String>()
        for language in ["de", "de-de", "en", "en-us"] + values.keys.sorted() {
            if visited.insert(language).inserted, let value = values[language], let result = transform(value) { return result }
        }
        return nil
    }

    private static func isImage(_ data: Data) -> Bool {
        guard data.count <= 16 * 1024 * 1024 else { return false }
        return data.starts(with: [137,80,78,71,13,10,26,10]) || data.starts(with: [255,216,255])
    }

    struct ImageSize: Equatable, Sendable {
        let width: Int
        let height: Int
        var label: String { "\(width) × \(height)" }
    }

    private static func imageInfo(_ data: Data) -> (CGImageSource, ImageSize)? {
        guard isImage(data),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0,
              width.doubleValue * height.doubleValue <= 64_000_000 else { return nil }
        return (source, ImageSize(width: width.intValue, height: height.intValue))
    }

    static func imageSize(_ data: Data) -> ImageSize? { imageInfo(data)?.1 }

    static func makeThumbnail(_ data: Data) -> Data? {
        guard let (source, _) = imageInfo(data) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceThumbnailMaxPixelSize: 128,
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let output = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

// One serial actor bounds archive parsing and image decoding to a single background read.
actor LibraryMetadataLoader {
    static let shared = LibraryMetadataLoader()
    private let cache: LibraryDiskCache

    init(cache: LibraryDiskCache = LibraryDiskCache()) { self.cache = cache }

    func read(_ entry: LibraryEntry, context: JobContext) throws -> LibraryMetadataResult {
        try context.check()
        return try NASDiagnostics.measure(.metadata) {
            try readCached(entry, context: context)
        }
    }

    private func readCached(_ entry: LibraryEntry, context: JobContext) throws -> LibraryMetadataResult {
        try autoreleasepool {
            if entry.isOffline {
                return cache.lookup(entry.url, offlineEntry: entry) ??
                    LibraryMetadataResult(item: .init(notice: L10n.text("Offline · Keine Metadaten im Cache.")))
            }
            if let cached = cache.lookup(entry.url), cached.item.packages != nil { return cached }
            let result = try LibraryMetadataReader.read(entry.url, context: context)
            try context.check()
            cache.store(result, at: entry.url)
            return result
        }
    }

    func save(_ result: LibraryMetadataResult, at url: URL) { cache.store(result, at: url) }
    func remember(_ snapshot: LibrarySnapshot) { cache.remember(snapshot) }
    func clearCache() throws { try cache.clear() }
}
