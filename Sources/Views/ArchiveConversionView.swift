import SwiftUI

struct ArchiveConversionView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    let archive: NUPArchive
    @State private var options = ArchiveConversionOptions()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            WorkspaceHeading(title: language.text("Kompression konvertieren"), symbol: "arrow.triangle.2.circlepath",
                             subtitle: archive.url.lastPathComponent)
            VStack(spacing: 13) {
                HStack {
                    Text(language.text("Aktuelle Kompression")).foregroundStyle(.secondary)
                    Spacer()
                    CompressionLabel(summary: archive.compression)
                    if let estimate = store.levelEstimate {
                        Text(estimate.label.text(in: language)).font(.caption)
                            .help(estimate.details.text(in: language))
                    }
                    Divider().frame(height: 14)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: archive.fileSize), countStyle: .file))
                        .monospacedDigit().help(language.text("Aktuelle Größe"))
                }
                Divider()
                HStack {
                    Text(language.text("Zielkompression")).fontWeight(.medium)
                    Spacer()
                    Picker(language.text("Zielkompression"), selection: $options.codec) {
                        Text("Zstandard").tag(NUPCompressionCodec.zstandard)
                        Text("LZ4B").tag(NUPCompressionCodec.lz4b)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 230).disabled(store.busy)
                }
                if options.codec == .zstandard {
                    HStack {
                        Text(language.text("Zstandard-Stufe: \(String(describing: options.level))")).monospacedDigit()
                        Spacer()
                        Stepper(language.text("Zstandard-Stufe: \(String(describing: options.level))"), value: $options.level, in: 1...19)
                            .labelsHidden().disabled(store.busy)
                    }
                }
            }.padding(16).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 10) {
                Label(language.text("Die App speichert eine neue NUP. Die Originaldatei bleibt erhalten. Pakete, Metadaten und Inhalte werden übernommen und per SHA-256 geprüft."), systemImage: "checkmark.shield")
                Label(language.text("Programmdateien in ExeFS bleiben unkomprimiert. Andere Dateien werden nur komprimiert gespeichert, wenn sie kleiner werden; dadurch können gemischte Inhalte entstehen."), systemImage: "shippingbox")
                Label(language.text("Für die neue NUP wird zusätzlicher freier Speicherplatz benötigt. Die Platzersparnis hängt von den Inhalten ab. Es wird kein vollständig entpackter Spielordner angelegt."), systemImage: "internaldrive")
            }.font(.callout).foregroundStyle(.secondary).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            Divider()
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
