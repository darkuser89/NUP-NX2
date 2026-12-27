import XCTest
@testable import NUPStudio

extension NUPCoreTests {
    func testMetadataJSONPreservesArtworkPackageIdentityAndUnknownFields() throws {
        let image = try libraryCoverPNG(size: 32)
        var package = NUPPackage(id: 0, titleID: 0x040074A01BF12000, version: 65536, kind: 1)
        package.metadata = [1: Data([0, 7]), 2: Data([9, 8]), 3: image, 5: Data("Before".utf8),
                            6: Data("Publisher".utf8), 9: try MetadataCodec.localizedData(["de": Data("Alt".utf8)]),
                            10: try MetadataCodec.localizedData(["de": image]), 101: Data([255])]
        let original = ArchivePackageDraft(package)
        var draft = original
        draft.name = "Grüße 🌎"
        draft.publisher = ""
        draft.displayVersion = "1.2"
        draft.source = "Test"
        draft.buildID = String(repeating: "ae", count: 32)
        draft.localized[0].title = "Neu"
        draft.localized.append(LocalizedEntry(language: "en", title: "New"))
        let output = root.appendingPathComponent("package.json")
        try MetadataExchange(draft).export(to: output, context: JobContext())
        XCTAssertFalse(try String(contentsOf: output, encoding: .utf8).contains(image.base64EncodedString()))
        let doc = try MetadataExchange.read(output)
        let restored = try doc.applying(to: original)
        let records = try restored.metadata()
        XCTAssertEqual(records[5], Data("Grüße 🌎".utf8))
        XCTAssertEqual(records[4], Data("1.2".utf8))
        XCTAssertEqual(records[7], Data(repeating: 0xae, count: 32))
        XCTAssertEqual(records[8], Data("Test".utf8))
        XCTAssertEqual(try MetadataCodec.localized(XCTUnwrap(records[9])), ["de": Data("Neu".utf8), "en": Data("New".utf8)])
        for key: UInt16 in [1, 2, 3, 6, 10, 101] { XCTAssertEqual(records[key], package.metadata[key]) }
        XCTAssertEqual(original.name, "Before")
        XCTAssertEqual(restored.localized[0].id, original.localized[0].id)
        XCTAssertEqual(restored.localized.first?.icon, image)
        var wrong = package
        wrong.kind = 2
        XCTAssertThrowsError(try doc.applying(to: ArchivePackageDraft(wrong)))
        wrong = package
        wrong.titleID ^= 1
        XCTAssertThrowsError(try doc.applying(to: ArchivePackageDraft(wrong)))
        wrong = package
        wrong.version += 1
        XCTAssertThrowsError(try doc.applying(to: ArchivePackageDraft(wrong)))
    }

    func testMetadataExchangeRejectsDuplicateTagsOversizedJSONAndOpaqueLanguageRecords() throws {
        var package = NUPPackage(id: 0, titleID: 42)
        var draft = ArchivePackageDraft(package)
        draft.localized = [LocalizedEntry(language: "en", title: "EN"), LocalizedEntry(language: "de", title: "DE")]
        let data = try JSONEncoder().encode(MetadataExchange(draft))
        let duplicate = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"de\"", with: "\"eN\"")
        let dup = try write("duplicate.json", Data(duplicate.utf8))
        XCTAssertThrowsError(try MetadataExchange.read(dup))
        let huge = try write("huge.json", Data(count: 1024 * 1024 + 1))
        XCTAssertThrowsError(try MetadataExchange.read(huge))
        package.metadata[10] = Data([0xff])
        XCTAssertThrowsError(try MetadataExchange(draft).applying(to: ArchivePackageDraft(package)))
        XCTAssertThrowsError(try MetadataExchange(ArchivePackageDraft(package)))
    }

    func testCoverRoundTripAndCancelledExportDoNotLeavePartialOutput() throws {
        let image = try libraryCoverPNG(size: 64)
        let url = root.appendingPathComponent("cover.png")
        XCTAssertThrowsError(try MetadataExchange.exportCover(Data([1]), to: url, context: JobContext()))
        let stopped = JobContext()
        stopped.cancel()
        XCTAssertThrowsError(try MetadataExchange.exportCover(image, to: url, context: stopped))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: root.path).isEmpty)
        try MetadataExchange.exportCover(image, to: url, context: JobContext())
        XCTAssertEqual(try LibraryCoverService.loadImage(url).data, image)
        XCTAssertThrowsError(try MetadataExchange.exportCover(libraryCoverPNG(size: 16), to: url, context: JobContext()))
        XCTAssertEqual(try Data(contentsOf: url), image)
    }
}
