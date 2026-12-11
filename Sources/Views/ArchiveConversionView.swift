import SwiftUI

struct ArchiveConversionView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    let archive: NUPArchive
    @State private var options = ArchiveConversionOptions()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(language.text("Kompression konvertieren"), systemImage: "arrow.triangle.2.circlepath").font(.title2.bold())
            Text(archive.url.lastPathComponent).font(.headline).textSelection(.enabled)
            LabeledContent(language.text("Aktuelle Kompression"), value: archive.compression.title(in: language))
            LabeledContent(language.text("Aktuelle Größe"), value: ByteCountFormatter.string(fromByteCount: Int64(clamping: archive.fileSize), countStyle: .file))
            Divider()
            Picker(language.text("Zielkompression"), selection: $options.codec) {
                Text("Zstandard").tag(NUPCompressionCodec.zstandard)
                Text("LZ4B").tag(NUPCompressionCodec.lz4b)
            }.pickerStyle(.segmented).disabled(store.busy)
            if options.codec == .zstandard {
                Stepper(language.text("Zstandard-Stufe: \(String(describing: options.level))"), value: $options.level, in: 1...19)
                    .disabled(store.busy)
            }
            Text(language.text("Die App speichert eine neue NUP. Die Originaldatei bleibt erhalten. Pakete, Metadaten und Inhalte werden übernommen und per SHA-256 geprüft."))
            Text(language.text("Programmdateien in ExeFS bleiben unkomprimiert. Andere Dateien werden nur komprimiert gespeichert, wenn sie kleiner werden; dadurch können gemischte Inhalte entstehen."))
            Text(language.text("Für die neue NUP wird zusätzlicher freier Speicherplatz benötigt. Die Platzersparnis hängt von den Inhalten ab. Es wird kein vollständig entpackter Spielordner angelegt."))
                .font(.caption).foregroundStyle(.secondary)
            if store.hasPendingEdits {
                Text(language.text("Vor der Konvertierung Änderungen übernehmen oder verwerfen.")).foregroundStyle(.orange)
            }
            if let error = store.conversionError { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if store.busy {
                ProgressView(value: store.fraction)
                Text(store.status.text(in: language)).font(.caption).lineLimit(2)
            }
            HStack {
                Button(language.text("Schließen")) { store.showingConversion = false }.disabled(store.busy).keyboardShortcut(.cancelAction)
                Spacer()
                if store.busy { Button(language.text("Abbrechen"), action: store.cancel) }
                else {
                    Button(language.text("Konvertierte NUP speichern …")) { store.convert(options: options) }
                        .buttonStyle(.borderedProminent).disabled(store.hasPendingEdits)
                }
            }
        }.padding(24).frame(width: 650).interactiveDismissDisabled(store.busy)
    }
}
