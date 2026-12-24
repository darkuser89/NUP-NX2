import SwiftUI

struct WorkspaceSearchField: View {
    @Environment(\.appLanguage) private var language
    @FocusState private var focused: Bool
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain).focused($focused)
                .onExitCommand {
                    if text.isEmpty { focused = false } else { text = "" }
                }
            if !text.isEmpty {
                Button { text = ""; focused = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).accessibilityLabel(language.text("Suche löschen"))
            }
        }
        .padding(.horizontal, 9).frame(height: 28)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(focused ? Color.studioAccent : Color.primary.opacity(0.09), lineWidth: focused ? 2 : 1)
                .allowsHitTesting(false)
        }
        .frame(minWidth: 165, idealWidth: 245, maxWidth: 290)
    }
}

struct WorkspaceHeading: View {
    let title: String
    let symbol: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .medium)).foregroundStyle(.tint)
                .frame(width: 44, height: 44)
                .background(.tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(subtitle)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CompressionLabel: View {
    @Environment(\.appLanguage) private var language
    let summary: ArchiveCompressionSummary
    var compact = false

    var body: some View {
        let title = summary.title(in: language)
        let names = NUPCompressionCodec.allCases.filter { summary.count($0) > 0 }.map(\.shortName)
        Label(compact && !names.isEmpty ? names.joined(separator: " + ") : title,
              systemImage: "arrow.down.right.and.arrow.up.left")
            .font(.caption.weight(.medium)).lineLimit(2)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel(language.text("Kompression: \(title)"))
            .help(language.text("Kompression: \(title)") + "\n" + summary.details)
    }
}
