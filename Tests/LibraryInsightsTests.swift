import XCTest
@testable import NUPStudio

final class LibraryInsightsTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func make(_ name: String, codec: NUPCompressionCodec = .raw, byte: UInt8 = 42,
                      path: String = "content.bin", titleID: String = "0400123456789000") throws -> LibraryEntry {
        let source = root.appendingPathComponent("dump-" + name)
        let romfs = source.appendingPathComponent("romfs")
        try FileManager.default.createDirectory(at: romfs, withIntermediateDirectories: true)
        let payload = Data(repeating: byte, count: 128 * 1024)
        try payload.write(to: romfs.appendingPathComponent(path))
        try payload.write(to: romfs.appendingPathComponent("shared.bin"))
        let url = root.appendingPathComponent(name + ".nup")
        let options = PackOptions(titleID: titleID, name: name, publisher: "Publisher", displayVersion: "1.1.0", codec: codec)
        try NUPWriter.pack(source: source, destination: url, options: options, context: JobContext())
        return LibraryEntry(url: url, relativePath: url.lastPathComponent, revision: try FileRevision(at: url))
    }

    func testPayloadMatchesAcrossCodecsWithDifferentMetadata() throws {
        let a = try make("RAW")
        let b = try make("ZSTD", codec: .zstandard)
        let c = try make("LZ4", codec: .lz4b, titleID: "040012345678A000")
        XCTAssertEqual(try NUPArchive(url: a.url).compression.filenameCodec, "RAW")
        XCTAssertEqual(try NUPArchive(url: b.url).compression.filenameCodec, "ZSTD")
        XCTAssertEqual(try NUPArchive(url: c.url).compression.filenameCodec, "LZ4B")
        let files = [a, b, c, try make("Other", byte: 9), try make("Moved", path: "other.bin")]
        let revisions = try files.map { try FileRevision(at: $0.url) }
        let report = try LibraryDuplicateCheck.scan(files + [a], context: JobContext(meter: TransferMeter()))
        XCTAssertEqual(report.verified, 3)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(report.groups.map { $0.entries.map(\.id) }, [[a.id, b.id, c.id]])
        XCTAssertEqual(try files.map { try FileRevision(at: $0.url) }, revisions)
    }

    func testCorruptionWithMatchingFileTableIsNeverReportedAsDuplicate() throws {
        let good = try make("1")
        let bad = try make("2")
        let archive = try NUPArchive(url: bad.url)
        let handle = try FileHandle(forWritingTo: bad.url)
        try handle.seek(toOffset: try XCTUnwrap(archive.files.first?.offset))
        try handle.write(contentsOf: Data([0]))
        try handle.close()
        let before = try Data(contentsOf: bad.url)
        let report = try LibraryDuplicateCheck.scan([good, bad], context: JobContext())
        XCTAssertEqual(report.verified, 1)
        XCTAssertEqual(report.failures.map(\.id), [bad.url])
        XCTAssertTrue(report.groups.isEmpty)
        XCTAssertEqual(before, try Data(contentsOf: bad.url))
    }

    func testNoCandidatesAndCancellation() throws {
        let file = try make("single")
        let report = try LibraryDuplicateCheck.scan([file], context: JobContext())
        XCTAssertEqual(report.verified, 0)
        XCTAssertTrue(report.groups.isEmpty)
        XCTAssertTrue(report.failures.isEmpty)
        let job = JobContext()
        job.cancel()
        XCTAssertThrowsError(try LibraryDuplicateCheck.scan([file], context: job)) {
            XCTAssertTrue($0 is CancellationError)
        }
    }

    func testStatsAndNaturalVersionComparison() throws {
        let first = try make("first")
        let second = try make("second", codec: .zstandard)
        let missing = try make("missing")
        var v1 = try LibraryMetadataReader.read(first.url, context: JobContext()).item
        var v2 = try LibraryMetadataReader.read(second.url, context: JobContext()).item
        v1.displayVersion = "1.2"
        v2.displayVersion = "1.10"
        v1.dlcCount = 2
        v2.dlcCount = 3
        let stats = LibraryInsights(entries: [first, second, missing], metadata: [first.url: v1, second.url: v2])
        XCTAssertEqual(stats.gameCount, 1)
        XCTAssertEqual(stats.dlcs, 5)
        let pairSize = try XCTUnwrap(first.size) + (try XCTUnwrap(second.size))
        XCTAssertEqual(stats.totalBytes, pairSize + (try XCTUnwrap(missing.size)))
        XCTAssertEqual(stats.comparable, 2)
        XCTAssertEqual(stats.unpackedBytes, 512 * 1024)
        XCTAssertEqual(stats.savedBytes, 512 * 1024 - pairSize)
        XCTAssertEqual(stats.comparisons.first?.versions.map(\.id), [second.url, first.url])
        v1.internalVersion = 2
        v2.internalVersion = 1
        let byNCM = LibraryInsights(entries: [first, second], metadata: [first.url: v1, second.url: v2])
        XCTAssertEqual(byNCM.comparisons.first?.versions.map(\.id), [first.url, second.url])
    }

    func testLibraryWarningListsMissingFieldsAndPreservesReadErrors() {
        var item = LibraryItemMetadata(title: "Spiel", hasCover: true)
        item.includesGame = true
        item.titleID = 1
        XCTAssertEqual(item.warning(in: .de), "Fehlende Metadaten · Publisher, Angezeigte Version")
        item.notice = "Metadaten nicht lesbar: Test.nup\nDatei nicht gefunden."
        XCTAssertEqual(item.warning(in: .de), item.notice)
        item.notice = nil
        item.hasPublisher = true
        item.hasDisplayVersion = true
        XCTAssertNil(item.warning(in: .de))
    }

    func testWarningMetadataAndLatestUpdateSurviveCaching() throws {
        let file = try make("cache")
        var result = try LibraryMetadataReader.read(file.url, context: JobContext())
        let suite = "Insights-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = LibraryDiskCache(url: root.appendingPathComponent("test.sqlite"), defaults: defaults)
        cache.store(result, at: file.url)
        let cached = try XCTUnwrap(cache.lookup(file.url)?.item)
        XCTAssertEqual(cached.internalVersion, result.item.internalVersion)
        XCTAssertTrue(cached.hasDisplayVersion)
        XCTAssertTrue(cached.includesGame)
        XCTAssertTrue(cached.hasPublisher)
        XCTAssertEqual(cached.warning(in: .de), "Fehlende Metadaten · Cover")
        result.item.hasCover = true
        XCTAssertNil(result.item.warning(in: .en))

        let base = NUPPackage(id: 0, titleID: 1, version: 5, metadata: [4: Data("v1".utf8)])
        let dlc = NUPPackage(id: 1, titleID: 2, version: 100, kind: 2)
        let patch = NUPPackage(id: 2, titleID: 1, version: 9, kind: 1)
        let item = LibraryMetadataReader.metadata(from: [dlc, patch, base]).item
        XCTAssertEqual(item.titleID, 1)
        XCTAssertEqual(item.internalVersion, 9)
        XCTAssertEqual(item.displayVersion, "0.0.9")
        XCTAssertTrue(try XCTUnwrap(item.warning(in: .de)).contains("Angezeigte Version"))
        XCTAssertNil(LibraryMetadataReader.metadata(from: [dlc]).item.warning(in: .de))
    }
}

extension LibraryInsightsTests {
    func testSmartRulesUseNaturalVersionsDecimalSizesAndStrictRaw() throws {
        var entry = try make("test")
        var item = try LibraryMetadataReader.read(entry.url, context: JobContext()).item
        item.displayVersion = "1.10"
        item.hasCover = true
        var rule = LibraryRule(name: " Kompakt ", sizeGB: "0,001", sizeRule: .maximum,
                               version: "1.2", codec: NUPCompressionCodec.raw.rawValue)
        let validated = try XCTUnwrap(rule.validated(among: []))
        XCTAssertEqual(validated.name, "Kompakt")
        XCTAssertEqual(LibraryRule.decode(try JSONEncoder().encode([validated])), [validated])
        XCTAssertTrue(rule.matches(entry, item: item))
        rule.missing = true
        XCTAssertFalse(rule.matches(entry, item: item))
        item.hasPublisher = false
        XCTAssertTrue(rule.matches(entry, item: item))
        item.compression?.include(NUPFile(name: "other", size: 9, codec: NUPCompressionCodec.zstandard.rawValue))
        XCTAssertFalse(rule.matches(entry, item: item))
        rule.codec = NUPCompressionCodec.zstandard.rawValue
        XCTAssertTrue(rule.matches(entry, item: item))
        rule.versionRule = .maximum
        XCTAssertFalse(rule.matches(entry, item: item))
        rule.versionRule = .minimum
        rule.sizeGB = "nan"
        XCTAssertNil(rule.validated(among: []))
        rule.sizeGB = "1"
        XCTAssertNil(LibraryRule(name: "kompakt", missing: true).validated(among: [validated]))
        XCTAssertNil(LibraryRule(name: "No conditions").validated(among: []))
        entry.isOffline = true
        let catalog = LibrarySnapshot(folder: root, entries: [entry], warnings: [])
        var filter = LibraryFilter(smart: rule)
        XCTAssertEqual(filter.apply(to: catalog, search: "", metadata: [entry.url: item]).count, 1)
        filter.onlineOnly = true
        XCTAssertTrue(filter.apply(to: catalog, search: "", metadata: [entry.url: item]).isEmpty)
    }

    func testComparisonPairsFilesByPathAndIgnoresCodec() throws {
        let a = try make("source")
        let b = try make("compressed", codec: .zstandard)
        let c = try make("moved", path: "replacement")
        let d = try make("different", byte: 7)
        let report = try LibraryFileComparison.compare([a, b], deep: true, context: JobContext())
        XCTAssertEqual(report.counts[.identical], 2)
        XCTAssertEqual(report.groups.count, 1)
        XCTAssertTrue(report.verified)
        XCTAssertTrue(report.matching("", showSame: false).isEmpty)
        XCTAssertEqual(report.matching("CONTENT", showSame: true).values.first?.count, 1)
        let changes = try LibraryFileComparison.compare([a, c], deep: false, context: JobContext())
        XCTAssertEqual(changes.counts[.removed], 1)
        XCTAssertEqual(changes.counts[.added], 1)
        XCTAssertEqual(changes.counts[.identical], 1)
        let paths = changes.rows.values.flatMap { $0 }.map(\.path)
        XCTAssertTrue(paths.contains("/romfs/replacement"))
        XCTAssertTrue(paths.contains("/romfs/content.bin"))
        XCTAssertEqual(changes.matching("replace", showSame: false).values.first?.first?.change, .added)
        let diff = try LibraryFileComparison.compare([a, d], deep: false, context: JobContext())
        XCTAssertEqual(diff.counts[.changed], 2)
        XCTAssertThrowsError(try LibraryFileComparison.compare([a, a], deep: false, context: JobContext()))
    }

    func testComparisonDistinguishesTableAndPayloadVerification() throws {
        let valid = try make("game")
        let bad = try make("corrupted")
        let archive = try NUPArchive(url: bad.url)
        let handle = try FileHandle(forWritingTo: bad.url)
        try handle.seek(toOffset: try XCTUnwrap(archive.files.first).offset)
        try handle.write(contentsOf: Data([0]))
        try handle.close()
        let table = try LibraryFileComparison.compare([valid, bad], deep: false, context: JobContext())
        XCTAssertEqual(table.counts[.identical], 2)
        XCTAssertFalse(table.verified)
        XCTAssertThrowsError(try LibraryFileComparison.compare([valid, bad], deep: true, context: JobContext()))
        let cancelled = JobContext()
        cancelled.cancel()
        XCTAssertThrowsError(try LibraryFileComparison.compare([valid, bad], deep: false, context: cancelled)) {
            XCTAssertTrue($0 is CancellationError)
        }
    }

    func testEstimatesAndDuplicateCheckSkipOfflineEntriesWithoutTouchingThem() throws {
        let on = try make("on")
        var off = try make("off")
        off.isOffline = true
        try FileManager.default.removeItem(at: off.url)
        let stats = LibraryInsights(entries: [off, on], metadata: [:])
        XCTAssertEqual(stats.largest.count, 2)
        let before = try FileRevision(at: on.url)
        let result = try LibraryStorageEstimate.measure([on, off], context: JobContext())
        XCTAssertGreaterThan(result.total, 0)
        XCTAssertEqual(result.savings.count, 1)
        XCTAssertNil(result.savings[off.url])
        XCTAssertTrue(result.failures.isEmpty)
        let report = try LibraryDuplicateCheck.scan([on, off], context: JobContext())
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertTrue(report.groups.isEmpty)
        XCTAssertThrowsError(try LibraryFileComparison.compare([on, off], deep: true, context: JobContext()))
        XCTAssertEqual(try FileRevision(at: on.url), before)
    }

    func testInspectorPackageSummaryAndPublisherPersist() throws {
        let file = try make("game")
        let result = try LibraryMetadataReader.read(file.url, context: JobContext())
        let suite = "Summary-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = LibraryDiskCache(url: root.appendingPathComponent("summary.sqlite"), defaults: defaults)
        cache.store(result, at: file.url)
        let cached = try XCTUnwrap(cache.lookup(file.url)?.item)
        XCTAssertEqual(cached.publisher, "Publisher")
        XCTAssertEqual(cached.packages?.first?.kind, 0)
        XCTAssertEqual(cached.packages?.first?.titleID, 0x0400123456789000)
        let all = [NUPPackage(id: 0), NUPPackage(id: 1, version: 2, kind: 1), NUPPackage(id: 2, kind: 2)]
        let meta = LibraryMetadataReader.metadata(from: all).item
        XCTAssertEqual(meta.packages?.map(\.kind), [0, 1, 2])
        XCTAssertEqual(meta.packages?[1].version, 2)
    }
}
