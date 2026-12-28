import XCTest
@testable import NUPStudio

extension NUPCoreTests {
    private func integrityFixture() throws -> NUPArchive {
        try write("verified/romfs/alpha", Data("hello".utf8))
        try write("verified/romfs/second", Data(repeating: 42, count: 4096))
        let url = root.appendingPathComponent("verified.nup")
        try NUPWriter.pack(source: root.appendingPathComponent("verified"), destination: url,
                           options: PackOptions(), context: JobContext())
        return try NUPArchive(url: url)
    }

    func testIntegrityHistoryPersistsSkipsOnlySuccessAndDetectsPayloadCorruption() throws {
        let archive = try integrityFixture()
        let entry = LibraryEntry(url: archive.url, relativePath: "verified.nup", revision: archive.revision)
        let path = root.appendingPathComponent("audit.sqlite")
        let before = try Data(contentsOf: archive.url)
        let first = LibraryIntegrity.check([entry, entry], history: IntegrityHistory(url: path), context: JobContext())
        XCTAssertEqual(first.items.map(\.state), [.passed])
        XCTAssertEqual(first.items.first?.checked, 2)
        let date = try XCTUnwrap(first.items.first?.lastSuccess)
        let next = LibraryIntegrity.check([entry], history: IntegrityHistory(url: path), context: JobContext())
        XCTAssertEqual(next.items.map(\.state), [.skipped])
        XCTAssertEqual(next.items.first?.checked, 0)
        XCTAssertEqual(next.items.first?.lastSuccess, date)
        let forced = LibraryIntegrity.check([entry], force: true, history: IntegrityHistory(url: path), context: JobContext())
        XCTAssertEqual(forced.items.map(\.state), [.passed])
        XCTAssertEqual(try Data(contentsOf: archive.url), before)

        let handle = try regularFile(archive.url, writable: true)
        try handle.seek(toOffset: XCTUnwrap(archive.files.first).offset)
        try handle.write(contentsOf: Data([0xff]))
        try handle.close()
        for _ in 0..<2 {
            let report = LibraryIntegrity.check([entry], history: IntegrityHistory(url: path), context: JobContext())
            XCTAssertEqual(report.items.map(\.state), [.failed])
            XCTAssertEqual(report.items.first?.failed, 1)
            XCTAssertEqual(report.items.first?.checked, 2)
            XCTAssertEqual(report.items.first?.failures.first?.path, "/romfs/alpha")
            XCTAssertEqual(report.items.first?.lastSuccess, forced.items.first?.lastSuccess)
        }
    }

    func testCatalogHistoryRequiresMatchingRevisionHeaderAndOnlineMetadata() throws {
        let archive = try integrityFixture()
        let url = archive.url
        let entry = LibraryEntry(url: url, relativePath: url.lastPathComponent, revision: archive.revision)
        let path = root.appendingPathComponent("status.sqlite")
        let item = try LibraryMetadataReader.read(url, context: JobContext()).item
        func index() -> LibraryCheckIndex {
            LibraryCheckIndex(entries: [entry], history: IntegrityHistory(url: path))
        }
        XCTAssertEqual(index().status(entry, item), .unchecked)
        let success = LibraryIntegrity.check([entry], history: IntegrityHistory(url: path), context: JobContext())
        let date = try XCTUnwrap(success.items.first?.lastSuccess)
        let passed = index()
        XCTAssertEqual(passed.status(entry, item), .verified)
        var offline = entry
        offline.isOffline = true
        XCTAssertNil(passed.status(offline, item))
        XCTAssertNil(passed.status(entry, nil))
        var other = item
        other.archiveHeader = Data(count: 128)
        XCTAssertEqual(passed.status(entry, other), .unchecked)
        let handle = try regularFile(url, writable: true)
        try handle.seek(toOffset: XCTUnwrap(archive.files.first).offset)
        try handle.write(contentsOf: Data([0xff]))
        try handle.close()
        let changed = try LibraryMetadataReader.read(url, context: JobContext()).item
        XCTAssertEqual(passed.status(entry, changed), .unchecked)
        let failure = try ArchiveInspection.inspect(url, deep: true)
        LibraryIntegrity.record(failure, history: IntegrityHistory(url: path))
        let failed = index()
        XCTAssertEqual(failed.status(entry, changed), .fileErrors)
        XCTAssertEqual(failed.status(entry, item), .unchecked)
        XCTAssertEqual(IntegrityHistory(url: path).last(url)?.date, date)
        let report = LibraryIntegrity.check([entry], history: IntegrityHistory(url: path), context: JobContext())
        XCTAssertEqual(report.items.first?.state, .failed)
        XCTAssertEqual(report.items.first?.checked, 2)
        XCTAssertEqual(report.items.first?.lastSuccess, date)
        try fm.removeItem(at: url)
        let snapshot = LibrarySnapshot(folder: root, entries: [entry], warnings: [])
        let rows = LibraryFilter(condition: .fileErrors).apply(to: snapshot, search: "", metadata: [url: changed], checks: index())
        XCTAssertEqual(rows, [entry])
    }

    func testIntegrityFirstFailureIsNeverRecordedAsSuccessful() throws {
        let archive = try integrityFixture()
        let history = IntegrityHistory(url: root.appendingPathComponent("first.sqlite"))
        let handle = try regularFile(archive.url, writable: true)
        try handle.seek(toOffset: XCTUnwrap(archive.files.first).offset)
        try handle.write(contentsOf: Data([0xff]))
        try handle.close()
        let entry = LibraryEntry(url: archive.url, relativePath: "verified.nup", revision: try FileRevision(at: archive.url))
        let item = try LibraryMetadataReader.read(archive.url, context: JobContext()).item
        for _ in 0..<2 {
            let check = LibraryIntegrity.check([entry], history: history, context: JobContext())
            XCTAssertEqual(check.items.first?.state, .failed)
            XCTAssertNil(check.items.first?.lastSuccess)
            XCTAssertEqual(LibraryCheckIndex(entries: [entry], history: history).status(entry, item), .fileErrors)
        }
    }

    func testIntegritySingleCheckReusedAndPendingJournalNeverSkipped() throws {
        let archive = try integrityFixture()
        let entry = LibraryEntry(url: archive.url, relativePath: archive.url.lastPathComponent, revision: archive.revision)
        let history = IntegrityHistory(url: root.appendingPathComponent("history.sqlite"))
        LibraryIntegrity.record(try ArchiveInspection.inspect(archive.url, deep: false), history: history)
        XCTAssertNil(history.last(entry.url))
        LibraryIntegrity.record(try ArchiveInspection.inspect(archive.url, deep: true), history: history)
        XCTAssertEqual(LibraryIntegrity.check([entry], history: history, context: JobContext()).items.first?.state, .skipped)
        let journal = MetadataTransaction.journals(for: entry.url).pending
        try Data([1]).write(to: journal)
        XCTAssertEqual(LibraryIntegrity.check([entry], history: history, context: JobContext()).items.first?.state, .failed)
        XCTAssertEqual(try Data(contentsOf: journal), Data([1]))
        XCTAssertEqual(history.last(entry.url)?.valid, false)
    }

    func testIntegrityContinuesPastBrokenHeadersAndHonorsCancellation() throws {
        _ = try integrityFixture()
        try write("bad.nup", Data([0, 1]))
        let history = IntegrityHistory(url: root.appendingPathComponent("db"))
        let entries = try LibraryScanner.scan(root).entries
        let stopped = JobContext()
        stopped.cancel()
        let early = LibraryIntegrity.check(entries, history: history, context: stopped)
        XCTAssertTrue(early.cancelled)
        XCTAssertTrue(early.items.isEmpty)
        XCTAssertEqual(early.outcome, .cancelled)
        let result = LibraryIntegrity.check(entries, history: history, context: JobContext())
        XCTAssertEqual(result.items.map(\.state), [.failed, .passed])
        XCTAssertFalse(try XCTUnwrap(result.items.first).details.isEmpty)
        XCTAssertEqual(result.outcome, .warning)
    }

    func testIntegrityReportsEscapeUntrustedValuesAndCannotOverwrite() throws {
        let archive = try integrityFixture()
        let entry = LibraryEntry(url: archive.url, relativePath: "verified.nup", revision: archive.revision)
        var report = LibraryIntegrity(entries: [entry])
        let failure = ArchiveFileFailure(id: 0, package: 0, path: "/a,\"b\"\n<em>", message: "=1+1")
        report.items.append(.init(entry: entry, state: .failed, lastSuccess: nil, checked: 2, failed: 1,
                                  details: ["<script>alert('bad')</script>"], failures: [failure]))
        let html = root.appendingPathComponent("report.html"), csv = root.appendingPathComponent("report.csv")
        try report.export(.html, to: html, language: .de)
        try report.export(.csv, to: csv, language: .de)
        let page = try String(contentsOf: html, encoding: .utf8), table = try String(contentsOf: csv, encoding: .utf8)
        XCTAssertFalse(page.contains("<script>"))
        XCTAssertTrue(page.contains("&lt;script&gt;"))
        XCTAssertTrue(page.contains("&lt;em&gt;"))
        XCTAssertTrue(table.contains("\"'=1+1\""))
        XCTAssertTrue(table.contains("\"/a,\"\"b\"\"\n<em>\""))
        XCTAssertThrowsError(try report.export(.html, to: csv, language: .de))
        XCTAssertEqual(try String(contentsOf: csv, encoding: .utf8), table)
    }
}
