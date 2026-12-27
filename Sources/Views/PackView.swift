import SwiftUI

struct PackView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.studioWindowGlass) private var glass
    @ObservedObject var store: WorkspaceStore
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkspaceHeading(title: language.text("Container erstellen"), symbol: "shippingbox.fill",
                             subtitle: language.text("Basis, Updates und DLC in einer NUP-Datei bündeln."))
                .tint(.studioAccent)
                .studioWindowHeader(glass)
            Divider().opacity(glass ? 0 : 1)
            Form {
                Section(language.text("Quelle")) {
                    HStack {
                        Image(systemName: "folder.fill").foregroundStyle(.tint).font(.title2).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(store.sourceFolder?.lastPathComponent ?? language.text("Dump-Ordner auswählen"))
                                .font(.headline).lineLimit(1).truncationMode(.middle)
                            Text(store.sourceFolder?.path ?? language.text("base/ · updates/<Version>/ · dlc/<Titel-ID>/<Index>/"))
                                .font(.callout).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                        }
                        Spacer()
                        Button(language.text("Auswählen …"), action: store.chooseSource).accessibilityLabel(language.text("Dump-Ordner auswählen"))
                    }.padding(.vertical, 8)
                    Text(language.text("Dump-Ordner können aus dem Finder direkt ins Fenster gezogen werden. Auch einzelne Inhaltsordner mit exefs/ oder romfs/ werden erkannt. Der Quellordner muss bereits unverschlüsselte Dateien enthalten."))
                        .font(.callout).foregroundStyle(.secondary)
                    if store.readingDumpMetadata {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(language.text("Anwendungsdaten lesen"))
                        }
                    } else if let notice = store.dumpMetadataNotice {
                        Label(notice.text(in: language), systemImage: "info.circle")
                            .font(.callout).textSelection(.enabled)
                    }
                }
                Section(language.text("Kompression und Format")) {
                    Picker(language.text("Kompression"), selection: $store.options.codec) {
                        Text(language.text("RAW (unkomprimiert)")).tag(NUPCompressionCodec.raw)
                        Text("Zstandard").tag(NUPCompressionCodec.zstandard)
                        Text("LZ4B").tag(NUPCompressionCodec.lz4b)
                    }.pickerStyle(.segmented)
                    if store.options.codec == .zstandard {
                        ZstandardControl(level: $store.options.level)
                    }
                    if let source = store.sourceFolder {
                        CompressionPreviewButton(source: .dump(source, store.options))
                    }
                    Text(compressionHint).font(.callout).foregroundStyle(.secondary)
                    LabeledContent(language.text("Metadaten-Format"), value: language.text("Spezifikation v1"))
                    Toggle(language.text(".listing-Dateien behalten"), isOn: $store.options.keepListings)
                }
                Section(language.text("Metadaten · optional")) {
                    TextField(language.text("Titel"), text: $store.options.name)
                    TextField(language.text("Publisher"), text: $store.options.publisher)
                    TextField(language.text("Angezeigte Version"), text: $store.options.displayVersion)
                    TextField(language.text("Titel-ID (16 Hex-Zeichen)"), text: $store.options.titleID)
                    Text(language.text("Ohne Eingabe wird die Titel-ID aus main.npdm gelesen, sofern vorhanden.")).font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Text(language.text("Icon")); Spacer()
                        if let data = store.options.icon, let image = NSImage(data: data) {
                            Image(nsImage: image).resizable().scaledToFit().frame(width: 36, height: 36).accessibilityLabel(language.text("Cover"))
                            Button(language.text("Entfernen")) { store.options.icon = nil }.accessibilityLabel(language.text("Cover entfernen"))
                        }
                        Button(language.text("Bild auswählen …")) {
                            if let url = FilePanels.image() {
                                store.loadIcon(url) { store.options.icon = $0 }
                            }
                        }
                    }
                }.disabled(store.readingDumpMetadata)
                Section(language.text("Sprachen · optional")) { LocalizationEditor(store: store, entries: $store.packLanguages) }
                    .disabled(store.readingDumpMetadata)
            }.formStyle(.grouped).textFieldStyle(.roundedBorder)
                .scrollContentBackground(glass ? .hidden : .automatic)
            Divider()
            HStack {
                Label(store.sourceFolder == nil ? language.text("Dump-Ordner auswählen") : language.text("Zieldatei außerhalb des Quellordners speichern."), systemImage: store.sourceFolder == nil ? "folder" : "info.circle").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(language.text("Container erstellen …"), action: store.pack)
                    .studioPrimaryAction().controlSize(.large).disabled(store.sourceFolder == nil || store.readingDumpMetadata)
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
