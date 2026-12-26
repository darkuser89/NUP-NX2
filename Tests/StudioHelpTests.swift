import AppKit
import XCTest
@testable import NUPStudio

final class StudioHelpTests: XCTestCase {
    func testEveryLanguageShipsACompleteBookWithMatchingChapterLinks() throws {
        let ids = ["start", "library", "metadata-check", "metadata", "edits", "verify", "extract",
                   "create", "compression", "batch", "performance", "resume", "troubleshooting", "shortcuts"]
        for language in [AppLanguage.de, .en, .ro] {
            let book = try XCTUnwrap(StudioHelpBook.load(language), language.rawValue)
            XCTAssertEqual(book.chapters.map(\.id), ids)
            for chapter in book.chapters {
                XCTAssertFalse(chapter.title.isEmpty)
                XCTAssertFalse(chapter.paragraphs.isEmpty)
                XCTAssertFalse(chapter.paragraphs.contains { $0.hasPrefix("## ") })
            }
            let results = try XCTUnwrap(book.chapters.first { $0.id == "metadata-check" })
            XCTAssertTrue(results.matches(language.text("Nicht prüfbar")))
            XCTAssertTrue(results.matches(language.text("Reparierbar")))
            XCTAssertTrue(results.matches("89/89"))
        }
    }

    func testSearchAndContextualNavigation() throws {
        let navigation = StudioHelpNavigation()
        navigation.selection = "extract"
        navigation.query = "LZ4B"
        navigation.showMetadataResults()
        XCTAssertEqual(navigation.query, "")
        let chapters = StudioHelpBook.chapters(in: .de)
        let chapter = try XCTUnwrap(chapters.first { $0.id == navigation.selection })
        XCTAssertTrue(chapter.matches("METADATEN"))
        XCTAssertTrue(chapter.matches("nicht prufbar"))
        XCTAssertNotNil(chapter.firstMatch("vergleichbaren Anwendungsdaten"))
        XCTAssertTrue(chapters.allSatisfy { $0.matches("") })
        XCTAssertFalse(chapters.contains { $0.matches("zzNORESULTzz") })
    }

    @MainActor func testHelpMenuOpensTheBundledReader() async throws {
        let menu = try XCTUnwrap(NSApp.helpMenu)
        let title = L10n.language.text("NUP Studio-Hilfe")
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title == title })
        XCTAssertEqual(menu.items.filter { $0.title == title }.count, 1)
        guard menu.items[index].action != NSSelectorFromString("showHelp:") else {
            return XCTFail("The placeholder system action is still in use")
        }
        XCTAssertFalse(menu.items[index].keyEquivalent.isEmpty)
        func readers() -> [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.title == title } }
        XCTAssertTrue(readers().isEmpty)
        menu.performActionForItem(at: index)
        for _ in 0..<50 where readers().isEmpty {
            try await Task.sleep(for: .milliseconds(40))
        }
        let window = try XCTUnwrap(readers().first)
        defer { window.performClose(nil) }
        XCTAssertEqual(readers().count, 1)
    }
}
