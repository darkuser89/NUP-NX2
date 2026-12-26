import Foundation
import Observation

@Observable final class StudioHelpNavigation {
    var selection: String?
    var query = ""

    func showMetadataResults() {
        query = ""
        selection = "metadata-check"
    }
}

struct StudioHelpBook {
    struct Chapter: Identifiable {
        let id: String
        let title: String
        let paragraphs: [String]

        func firstMatch(_ query: String) -> Int? {
            guard !query.isEmpty, !Self.matches(title, query) else { return nil }
            return paragraphs.firstIndex { Self.matches($0, query) }
        }

        func matches(_ query: String) -> Bool {
            query.isEmpty || Self.matches(title, query) || firstMatch(query) != nil
        }

        static func matches(_ text: String, _ query: String) -> Bool {
            text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    let chapters: [Chapter]

    // Chapter headings carry a stable ID for contextual links and language changes.
    // Each body line is a paragraph, a step, or a level-three heading.
    init(markdown: String) {
        chapters = markdown.components(separatedBy: "\n## ").dropFirst().compactMap { section in
            let lines = section.split(whereSeparator: \.isNewline)
            guard let heading = lines.first, let marker = heading.range(of: " <!-- "),
                  heading.hasSuffix(" -->") else { return nil }
            let id = String(heading[marker.upperBound...].dropLast(4))
            let title = String(heading[..<marker.lowerBound])
            return Chapter(id: id, title: title, paragraphs: lines.dropFirst().map(String.init))
        }
    }

    static func load(_ language: AppLanguage) -> StudioHelpBook? {
        guard let url = Bundle.main.url(forResource: language.rawValue, withExtension: "md", subdirectory: "Help"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let book = StudioHelpBook(markdown: text)
        return book.chapters.isEmpty ? nil : book
    }

    private static let books = Dictionary(uniqueKeysWithValues: AppLanguage.allCases.compactMap { language in
        load(language).map { (language, $0) }
    })

    static func chapters(in language: AppLanguage) -> [Chapter] {
        (books[language] ?? books[.en] ?? books[.de])?.chapters ?? []
    }
}
