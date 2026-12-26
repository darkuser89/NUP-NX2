import SwiftUI

struct StudioHelpView: View {
    static let windowID = "studio-help"

    @Bindable var navigation: StudioHelpNavigation
    let language: AppLanguage

    var body: some View {
        let chapters = StudioHelpBook.chapters(in: language)
        let query = navigation.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let results = chapters.filter { $0.matches(query) }
        let current = results.first { $0.id == navigation.selection } ?? results.first

        HSplitView {
            VStack(spacing: 0) {
                WorkspaceSearchField(placeholder: language.text("Hilfe durchsuchen"), text: $navigation.query)
                    .padding(12)
                List(results, selection: Binding(get: { current?.id }, set: { id in
                    if let id { navigation.selection = id }
                })) { chapter in
                    Label(chapter.title, systemImage: symbol(for: chapter.id))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 5)
                        .tag(chapter.id)
                }
                .listStyle(.sidebar)
                .accessibilityLabel(language.text("Inhaltsverzeichnis"))
            }
            .frame(minWidth: 218, idealWidth: 256, maxWidth: 330)

            Group {
                if let current {
                    article(current, query: query).id(current.id + language.rawValue)
                } else if chapters.isEmpty {
                    ContentUnavailableView(language.text("Die Hilfedatei fehlt."), systemImage: "doc.badge.ellipsis")
                } else {
                    ContentUnavailableView {
                        Label(language.text("Keine Treffer"), systemImage: "magnifyingglass")
                    } actions: {
                        Button(language.text("Suche löschen")) { navigation.query = "" }
                    }
                }
            }
            .frame(minWidth: 410, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 650, minHeight: 420)
        .onChange(of: language) { navigation.query = "" }
    }

    private func article(_ chapter: StudioHelpBook.Chapter, query: String) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    WorkspaceHeading(title: chapter.title, symbol: symbol(for: chapter.id),
                                     subtitle: language.text("NUP Studio-Hilfe"))
                    Divider()
                    ForEach(chapter.paragraphs.indices, id: \.self) { index in
                        let line = chapter.paragraphs[index]
                        let hit = !query.isEmpty && StudioHelpBook.Chapter.matches(line, query)
                        paragraph(line)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background {
                                if hit {
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(Color.studioAccent.opacity(0.11)).padding(-5)
                                }
                            }
                            .id(index)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: 680, alignment: .leading)
                .padding(28)
                .frame(maxWidth: .infinity)
                .id("top")
            }
            .task(id: query) {
                if let match = chapter.firstMatch(query) {
                    reader.scrollTo(match, anchor: .center)
                } else {
                    reader.scrollTo("top", anchor: .top)
                }
            }
        }
    }

    @ViewBuilder private func paragraph(_ line: String) -> some View {
        if line.hasPrefix("### ") {
            Text(String(line.dropFirst(4))).font(.title3.bold()).padding(.top, 8)
                .accessibilityAddTraits(.isHeader)
        } else {
            let text = try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            Text(text ?? AttributedString(line)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func symbol(for id: String) -> String {
        switch id {
        case "start": "book"
        case "library": "books.vertical"
        case "metadata-check": "checkmark.shield"
        case "metadata": "photo.on.rectangle"
        case "edits": "square.and.pencil"
        case "verify": "wrench.and.screwdriver"
        case "extract": "tray.and.arrow.down"
        case "create": "shippingbox"
        case "compression": "arrow.down.right.and.arrow.up.left"
        case "batch": "arrow.triangle.2.circlepath"
        case "performance": "speedometer"
        case "resume": "playpause"
        case "shortcuts": "keyboard"
        default: "questionmark.circle"
        }
    }
}
