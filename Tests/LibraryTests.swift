import XCTest
import SwiftUI
@testable import NUPStudio

final class LibraryTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("NUPLibraryTests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    @discardableResult private func file(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Invalid NUP bytes prove the scanner does not parse containers or load covers.
        try Data([7]).write(to: url)
        return url
    }

    func testRecursiveScanIncludesUppercaseHiddenAndDuplicateNames() throws {
        try file("Basis.nup"); try file("Updates/Spiel.NUP"); try file("DLC/Spiel.nup")
        try file(".versteckt/Geheim.nup"); try file("ignorieren.nup.txt")
        let snapshot = try LibraryScanner.scan(root)
        XCTAssertEqual(snapshot.entries.count, 4)
        XCTAssertEqual(Set(snapshot.entries.map(\.relativePath)), ["Basis.nup", "Updates/Spiel.NUP", "DLC/Spiel.nup", ".versteckt/Geheim.nup"])
        XCTAssertTrue(snapshot.entries.allSatisfy { $0.size == 1 })
        XCTAssertTrue(snapshot.warnings.isEmpty)
    }

    func testSymlinksAreSkippedWithoutFollowingDirectoryLoops() throws {
        let target = try file("A.nup")
        try fm.createSymbolicLink(at: root.appendingPathComponent("Link.nup"), withDestinationURL: target)
        try fm.createSymbolicLink(at: root.appendingPathComponent("Loop"), withDestinationURL: root)
        try fm.createDirectory(at: root.appendingPathComponent("Ordner.nup"), withIntermediateDirectories: true)
        XCTAssertEqual(try LibraryScanner.scan(root).entries.map(\.relativePath), ["A.nup"])
    }

    func testNaturalSortAndNameOrPathSearch() throws {
        try file("Spiel 10.nup"); try file("Spiel 2.nup"); try file("Updates/Öffnen.NUP")
        let snapshot = try LibraryScanner.scan(root)
        XCTAssertEqual(snapshot.entries.prefix(2).map(\.name), ["Spiel 2.nup", "Spiel 10.nup"])
        XCTAssertEqual(snapshot.matching("OFFNEN").map(\.name), ["Öffnen.NUP"])
        XCTAssertEqual(snapshot.matching("UPDATES/").count, 1)
        XCTAssertEqual(snapshot.matching("  ").count, 3)
        XCTAssertTrue(snapshot.matching("nicht vorhanden").isEmpty)
    }

    func testRefreshSeesAddedAndRemovedFiles() throws {
        let a = try file("A.nup")
        let first = try LibraryScanner.scan(root)
        try fm.removeItem(at: a); try file("B.nup")
        let second = try LibraryScanner.scan(root)
        XCTAssertEqual(first.entries.map(\.name), ["A.nup"])
        XCTAssertEqual(second.entries.map(\.name), ["B.nup"])
        XCTAssertNotEqual(first.id, second.id)
    }

    func testMetadataSearchNormalizesOnceAndTracksEditedTitles() throws {
        try file("unknown.nup")
        let snapshot = try LibraryScanner.scan(root), url = try XCTUnwrap(snapshot.entries.first).url
        var item = LibraryItemMetadata(title: "Pokémon Überall")
        XCTAssertEqual(snapshot.matching("  POKEMON UBERALL ", metadata: [url: item]).count, 1)
        item.title = "Geändert"
        XCTAssertTrue(snapshot.matching("pokemon", metadata: [url: item]).isEmpty)
        XCTAssertEqual(snapshot.matching("GEANDERT", metadata: [url: item]).count, 1)
        item.title = nil
        XCTAssertTrue(snapshot.matching("GEANDERT", metadata: [url: item]).isEmpty)
        XCTAssertEqual(snapshot.matching("unknown", metadata: [url: item]).count, 1)
    }

    func testSearchCombinesPublisherTitlePathVersionAndHexIDsFromCache() throws {
        try file("Archiv/Plain.nup")
        try file("Other.nup")
        let scan = try LibraryScanner.scan(root)
        let url = try XCTUnwrap(scan.entries.first).url
        var item = LibraryItemMetadata(title: "Südsee")
        item.titleID = 0x0400_AABB_3456_7000
        item.publisher = "Éditeur"
        item.displayVersion = "1.27B"
        item.packages = [LibraryPackageSummary(NUPPackage(id: 1, titleID: 0x0400_AABB_3456_8001))]
        try fm.removeItem(at: url)
        func matches(_ query: String) -> [URL] {
            scan.matching(query, metadata: [url: item]).map(\.url)
        }
        XCTAssertEqual(matches("  EDITEUR  sudsee Archiv/ 1.27b  AAbb34  "), [url])
        XCTAssertEqual(matches("0x0400AABB34567000"), [url])
        XCTAssertEqual(matches("0400aabb34568001"), [url])
        XCTAssertTrue(matches("unknownPublisher Südsee").isEmpty)
        XCTAssertTrue(matches("Südsee 3").isEmpty)
        item.publisher = "New"
        item.titleID = nil
        item.displayVersion = nil
        XCTAssertTrue(matches("Editeur").isEmpty)
        XCTAssertTrue(matches("AAbb34").isEmpty)
        XCTAssertTrue(matches("1.27b").isEmpty)
        XCTAssertEqual(matches("new"), [url])
    }

    func testLibraryOrderingUsesNaturalNumbersStableTiesAndMissingLast() throws {
        func row(_ path: String, _ value: Int64?) -> LibraryEntry {
            LibraryEntry(url: root.appendingPathComponent(path), relativePath: path, size: value,
                         modified: value.map { Date(timeIntervalSince1970: Double($0)) }, searchKey: path)
        }
        let a = row("a.nup", 10), b = row("b.nup", 2), c = row("c.nup", nil), d = row("d.nup", 2)
        var left = LibraryItemMetadata(title: "Game 10")
        left.publisher = "Zeta"; left.displayVersion = "1.10"; left.dlcCount = 11
        var right = LibraryItemMetadata(title: "Game 2")
        right.publisher = "Alpha"; right.displayVersion = "1.9"; right.dlcCount = 2
        let items = [a.url: left, b.url: right, d.url: right]
        func sorted(_ field: LibrarySort, descending: Bool = false) -> [LibraryEntry] {
            field.ordered([a, b, c, d], metadata: items, descending: descending)
        }
        for field in [LibrarySort.size, .version, .modified, .dlcs, .publisher] {
            XCTAssertEqual(sorted(field), [b, d, a, c])
            XCTAssertEqual(sorted(field, descending: true), [a, b, d, c])
        }
        XCTAssertEqual(sorted(.title), [c, b, d, a])
        XCTAssertEqual(sorted(.path), [a, b, c, d])
        XCTAssertEqual(sorted(.path, descending: true), [d, c, b, a])
    }

    func testStatusCountsMatchFiltersAndDoNotFlagUnloadedOrDLCAsMissing() throws {
        for name in ["Game", "DLC", "Broken", "Pending", "Offline"] { try file(name + ".nup") }
        let scan = try LibraryScanner.scan(root)
        let entries = scan.entries.map { entry in
            var copy = entry
            copy.isOffline = entry.name == "Offline.nup"
            return copy
        }
        let catalog = scan.replacingEntries(entries)
        var game = LibraryItemMetadata(title: "Game")
        game.includesGame = true
        game.displayVersion = "1.0.0" // derived number, no user-facing metadata field
        var items: [URL: LibraryItemMetadata] = [:]
        for entry in entries {
            switch entry.name {
            case "Game.nup": items[entry.url] = game
            case "DLC.nup": items[entry.url] = LibraryItemMetadata(title: "DLC")
            case "Broken.nup", "Offline.nup": items[entry.url] = LibraryItemMetadata(notice: "Unavailable")
            default: break
            }
        }
        let stats = LibraryInsights(entries: entries, metadata: items, checks: .init())
        for condition in LibraryCondition.allCases {
            let rows = LibraryFilter(condition: condition).apply(to: catalog, search: "", metadata: items)
            XCTAssertEqual(stats.conditions[condition, default: 0], rows.count)
            switch condition {
            case .offline: XCTAssertEqual(rows.map(\.name), ["Offline.nup"])
            case .unreadable: XCTAssertEqual(rows.map(\.name), ["Broken.nup"])
            case .missingMetadata, .missingCover, .missingVersion: XCTAssertEqual(rows.map(\.name), ["Game.nup"])
            default: XCTAssertTrue(rows.isEmpty)
            }
        }
    }

    @MainActor func testLibraryTableRetainsSelectionByURLWhenSorted() async throws {
        let suite = "LibraryOrder-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(defaults: defaults, libraryCacheURL: root.appendingPathComponent("cache.sqlite"))
        store.section = .library
        let entries = (0..<4).map { number -> LibraryEntry in
            let name = "Game-\(number).nup"
            return LibraryEntry(url: root.appendingPathComponent(name), relativePath: name,
                                size: Int64(4 - number), modified: nil, searchKey: name)
        }
        store.library = LibrarySnapshot(folder: root, entries: entries, warnings: [])
        let host = NSHostingView(rootView: LibraryView(store: store).defaultAppStorage(defaults))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 790, height: 610),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func findTable(_ view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for child in view.subviews {
                if let table = findTable(child) { return table }
            }
            return nil
        }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(140))
        let table = try XCTUnwrap(findTable(host))
        XCTAssertEqual(table.numberOfRows, 4)
        XCTAssertEqual(table.tableColumns.filter { !$0.isHidden }.count, 3)
        table.selectRowIndexes([0], byExtendingSelection: false)
        try await Task.sleep(for: .milliseconds(60))
        defaults.set(LibrarySort.size.rawValue, forKey: "librarySort.v1")
        let deadline = Date().addingTimeInterval(3)
        while table.selectedRow != 3 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(table.selectedRow, 3)
    }

    func testEmptyFolderInvalidRootAndCancellation() throws {
        XCTAssertTrue(try LibraryScanner.scan(root).entries.isEmpty)
        let invalid = try file("a.nup")
        XCTAssertThrowsError(try LibraryScanner.scan(invalid))
        let context = JobContext(); context.cancel()
        XCTAssertThrowsError(try LibraryScanner.scan(root, context: context)) { XCTAssertTrue($0 is CancellationError) }
    }

    func testBinaryReadsAreUnalignedLittleEndianAndBoundsChecked() throws {
        let data = Data([255,1,2,3,4,5,6,7,8,9])
        XCTAssertEqual(try data.uint(1, 8), 0x0807060504030201)
        XCTAssertEqual(try data.uint(1, 4), 0x04030201)
        XCTAssertEqual(try data.uint(3, 2), 0x0403)
        XCTAssertEqual(try data.uint(1, 3), 0x030201)
        let slice = data[1..<9]
        XCTAssertEqual(try slice.uint(0, 8), 0x0807060504030201)
        for (offset, width) in [(-1,1),(0,0),(0,9),(Int.max,8),(9,2)] {
            XCTAssertThrowsError(try data.uint(offset, width))
        }
        XCTAssertTrue(try Data([9,0,0,9]).isZero(1, 2))
        XCTAssertFalse(try data.isZero(1, 2))
        XCTAssertThrowsError(try data.isZero(Int.max, 1))
    }

    func testTreeCacheBuildsOnlyOncePerPackageAndKeepsValueSemantics() {
        let cache = BrowserTreeCache()
        var builds = 0
        func build() -> [BrowserNode] { builds += 1; return [BrowserNode(id: 0, name: "Original")] }
        var first = cache.nodes(package: 0, build: build)
        first[0].name = "Lokale Kopie"
        XCTAssertEqual(cache.nodes(package: 0, build: build)[0].name, "Original")
        XCTAssertEqual(builds, 1)
        _ = cache.nodes(package: 1, build: build)
        XCTAssertEqual(builds, 2)
    }

    func testTreeSearchKeepsAncestorsAndWholeMatchingDirectories() {
        let tree = [BrowserNode(id: 0, name: "romfs", children: [BrowserNode(id: 1, name: "Treffer.bin"), BrowserNode(id: 2, name: "Andere.bin")])]
        XCTAssertEqual(BrowserTreeSearch.matching(tree, query: "TREFFER").first?.children?.map(\.name), ["Treffer.bin"])
        XCTAssertEqual(BrowserTreeSearch.matching(tree, query: "ROMFS").first?.children?.count, 2)
        XCTAssertTrue(BrowserTreeSearch.matching(tree, query: "xyz").isEmpty)
    }
}
