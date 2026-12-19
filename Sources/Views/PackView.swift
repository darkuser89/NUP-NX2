import SwiftUI

struct PackView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkspaceHeading(title: language.text("Container erstellen"), symbol: "shippingbox.fill",
                             subtitle: language.text("Basis, Updates und DLC in einer NUP-Datei bündeln."))
                .padding(.horizontal, 22).padding(.vertical, 16)
            Divider()
            Form {
                Section(language.text("Quelle")) {
                    HStack {
                        Image(systemName: "folder.fill").foregroundStyle(.tint).font(.title2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(store.sourceFolder?.lastPathComponent ?? language.text("Dump-Ordner auswählen"))
                                .font(.headline).lineLimit(1).truncationMode(.middle)
                            Text(store.sourceFolder?.path ?? language.text("base/ · updates/<Version>/ · dlc/<Titel-ID>/<Index>/"))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                        }
                        Spacer()
                        Button(language.text("Auswählen …"), action: store.chooseSource)
                    }.padding(.vertical, 8)
                    Text(language.text("Dump-Ordner können aus dem Finder direkt ins Fenster gezogen werden. Auch einzelne Inhaltsordner mit exefs/ oder romfs/ werden erkannt. Der Quellordner muss bereits unverschlüsselte Dateien enthalten."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section(language.text("Kompression und Format")) {
                    Picker(language.text("Kompression"), selection: $store.options.codec) {
                        Text("RAW").tag(NUPCompressionCodec.raw)
                        Text("Zstandard").tag(NUPCompressionCodec.zstandard)
                        Text("LZ4B").tag(NUPCompressionCodec.lz4b)
                    }.pickerStyle(.segmented)
                    if store.options.codec == .zstandard {
                        Stepper(language.text("Zstandard-Stufe: \(String(describing: store.options.level))"), value: $store.options.level, in: 1...19)
                    }
                    Text(compressionHint).font(.caption).foregroundStyle(.secondary)
                    LabeledContent(language.text("Metadaten-Format"), value: language.text("Spezifikation v1"))
                    Toggle(language.text(".listing-Dateien behalten"), isOn: $store.options.keepListings)
                }
                Section(language.text("Metadaten · optional")) {
                    TextField(language.text("Titel"), text: $store.options.name)
                    TextField(language.text("Publisher"), text: $store.options.publisher)
                    TextField(language.text("Angezeigte Version"), text: $store.options.displayVersion)
                    TextField(language.text("Titel-ID (16 Hex-Zeichen)"), text: $store.options.titleID)
                    Text(language.text("Ohne Eingabe wird die Titel-ID aus main.npdm gelesen, sofern vorhanden.")).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Text(language.text("Icon")); Spacer()
                        if let data = store.options.icon, let image = NSImage(data: data) {
                            Image(nsImage: image).resizable().scaledToFit().frame(width: 36, height: 36)
                            Button(language.text("Entfernen")) { store.options.icon = nil }
                        }
                        Button(language.text("Bild auswählen …")) {
                            if let url = FilePanels.image() {
                                do { store.options.icon = try FilePanels.imageData(url) } catch { store.error = error.localizedDescription }
                            }
                        }
                    }
                }
                Section(language.text("Sprachen · optional")) { LocalizationEditor(entries: $store.packLanguages) }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Text(language.text("Zieldatei außerhalb des Quellordners speichern.")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(language.text("Container erstellen …"), action: store.pack)
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(store.sourceFolder == nil)
            }.padding(.horizontal, 22).padding(.vertical, 12)
        }.disabled(store.busy)
    }

    private var compressionHint: String {
        switch store.options.codec {
        case .raw:
            language.text("Alle Dateien werden unkomprimiert gespeichert. Identische Inhalte teilen sich einen Datenbereich.")
        case .zstandard:
            language.text("Stufe 3 ist ein guter Ausgangspunkt. Dateien, die nicht kleiner werden, werden unkomprimiert gespeichert. Identische Inhalte teilen sich einen Datenbereich.")
        case .lz4b:
            language.text("ExeFS bleibt unkomprimiert. Andere Dateien werden mit LZ4B gespeichert, wenn sie dadurch kleiner werden.")
        }
    }
}
