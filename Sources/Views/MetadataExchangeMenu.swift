import SwiftUI
import UniformTypeIdentifiers

struct MetadataExchangeMenu: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    let draft: ArchivePackageDraft

    private var name: String {
        "\(draft.original.titleIDString)-\(draft.original.kind)-v\(draft.original.version)"
    }

    var body: some View {
        LabeledContent(language.text("Import und Export")) {
            Menu(language.text("Metadaten und Cover")) {
                Button(language.text("Metadaten als JSON exportieren …"), action: exportJSON)
                Button(language.text("Metadaten aus JSON importieren …"), action: importJSON)
                Divider()
                Button(language.text("Cover als Bild exportieren …")) {
                    if let cover = draft.icon { exportCover(cover, tag: nil) }
                }.disabled(draft.icon == nil)
                Menu(language.text("Sprach-Cover exportieren")) {
                    ForEach(draft.localized) { entry in
                        if let image = entry.icon {
                            Button(entry.tag.uppercased()) { exportCover(image, tag: entry.tag) }
                        }
                    }
                }.disabled(!draft.localized.contains { $0.icon != nil })
            }
            .help(language.text("Bilder über die Bildauswahl beim jeweiligen Cover wieder importieren."))
        }
    }

    private func destination(_ filename: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.title = language.text("Metadaten und Cover")
        panel.message = language.text("Bitte einen neuen Dateinamen wählen. Vorhandene Dateien werden nicht ersetzt.")
        panel.nameFieldStringValue = filename
        panel.allowedContentTypes = [type]
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func exportJSON() {
        guard let url = destination(name + ".json", type: .json) else { return }
        let draft = draft
        store.perform(.localized("Metadaten als JSON exportieren …")) { context in
            try MetadataExchange(draft).export(to: url, context: context)
            return JobResult(message: .localized("Metadaten exportiert."), reveal: url)
        }
    }

    private func importJSON() {
        let panel = NSOpenPanel()
        panel.title = language.text("Metadaten aus JSON importieren …")
        panel.allowedContentTypes = [.json]
        panel.message = language.text("Ausgefüllte Textfelder und Sprachtitel aus der JSON-Datei ersetzen diese Werte im Entwurf. Cover und Paketidentität bleiben erhalten.")
        let snapshot = store.editDraft?.archive.snapshotID
        let package = draft.original.id
        guard panel.runModal() == .OK, let url = panel.url, let original = store.editDraft,
              original.archive.snapshotID == snapshot, original.archive.permitsEditing,
              original.packages.indices.contains(package) else { return }
        store.perform(.localized("Metadaten aus JSON importieren …")) { context in
            var updated = original
            let imported = try MetadataExchange.read(url)
            updated.packages[package] = try imported.applying(to: original.packages[package])
            try context.check()
            return JobResult(message: .localized("Metadaten importiert · Mit „Übernehmen“ speichern."), editDraft: updated)
        }
    }

    private func exportCover(_ data: Data, tag: String?) {
        let png = data.starts(with: [137, 80, 78, 71])
        let safe = (tag ?? "").filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        let suffix = safe.isEmpty ? "cover" : String(safe.prefix(32))
        guard let url = destination(name + "-" + suffix + (png ? ".png" : ".jpg"), type: png ? .png : .jpeg)
        else { return }
        store.perform(.localized("Cover als Bild exportieren …")) { context in
            try MetadataExchange.exportCover(data, to: url, context: context)
            return JobResult(message: .localized("Cover exportiert."), reveal: url)
        }
    }
}
