import SwiftUI

struct LocalizationEditor: View {
    @Environment(\.appLanguage) private var language
    @Binding var entries: [LocalizedEntry]
    @State private var error: String?
    @State private var expanded = Set<UUID>()
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if entries.count > 1 {
                let all = entries.allSatisfy { expanded.contains($0.id) }
                Button(all ? language.text("Alle einklappen") : language.text("Alle ausklappen")) {
                    expanded = all ? [] : Set(entries.map(\.id))
                }.buttonStyle(.link)
            }
            ForEach($entries) { $entry in
                let id = entry.id
                DisclosureGroup(isExpanded: Binding(
                    get: { expanded.contains(id) },
                    set: { if $0 { expanded.insert(id) } else { expanded.remove(id) } }
                )) {
                    fields($entry).padding(.top, 10)
                } label: {
                    HStack(spacing: 10) {
                        Text(entry.tag.isEmpty ? "—" : entry.tag.uppercased()).font(.body.monospaced().bold())
                            .lineLimit(1).frame(width: 72, alignment: .leading).help(entry.language)
                        Text(entry.title.isEmpty ? language.text("Lokalisierter Spielname") : entry.title)
                            .lineLimit(1).truncationMode(.middle).help(entry.title)
                        Spacer(minLength: 0)
                        Image(systemName: entry.icon == nil ? "photo" : "photo.fill")
                            .foregroundStyle(entry.icon == nil ? Color.secondary : .studioAccent)
                            .accessibilityLabel(entry.icon == nil ? language.text("Kein Cover") : language.text("Cover für diese Sprache"))
                    }
                }
                .padding(10)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
            }
            Button {
                let new = LocalizedEntry()
                entries.append(new)
                expanded.insert(new.id)
            } label: { Label(language.text("Sprache hinzufügen"), systemImage: "plus") }
            if let error { Label(error, systemImage: "exclamationmark.triangle").font(.callout) }
        }
    }

    private func remove(_ id: UUID) {
        expanded.remove(id)
        entries.removeAll { $0.id == id }
    }

    private func fields(_ binding: Binding<LocalizedEntry>) -> some View {
        let entry = binding.wrappedValue
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(language.text("Sprachkürzel")).font(.callout.weight(.semibold))
                    TextField(language.text("z. B. de"), text: binding.language)
                        .labelsHidden()
                        .accessibilityLabel(language.text("Sprachkürzel"))
                    Text(language.text("de · en · ja · en-us")).font(.callout).foregroundStyle(.secondary)
                }.frame(width: 135)
                VStack(alignment: .leading, spacing: 6) {
                    Text(language.text("Lokalisierter Spielname")).font(.callout.weight(.semibold))
                    TextField(language.text("Spielname in dieser Sprache"), text: binding.title)
                        .labelsHidden()
                        .accessibilityLabel(language.text("Lokalisierter Spielname") + " " + entry.language)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .textFieldStyle(.roundedBorder)
            .controlSize(.large)
            .multilineTextAlignment(.leading)

            HStack(spacing: 10) {
                if let data = entry.icon, let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(width: 36, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel(language.text("Cover für diese Sprache"))
                }
                Button {
                    if let url = FilePanels.image() {
                        do { binding.wrappedValue.icon = try FilePanels.imageData(url) }
                        catch { self.error = error.localizedDescription }
                    }
                } label: {
                    Label(language.text("Sprach-Cover auswählen …"), systemImage: "photo")
                }
                if entry.icon != nil {
                    Button(language.text("Cover entfernen")) { binding.wrappedValue.icon = nil }
                }
                Spacer(minLength: 12)
                Button { remove(entry.id) } label: {
                    Label(language.text("Sprache entfernen"), systemImage: "minus.circle").labelStyle(.iconOnly).frame(width: 26, height: 24)
                }
                .help(language.text("Sprache entfernen")).accessibilityValue(entry.language)
            }
        }
    }
}
