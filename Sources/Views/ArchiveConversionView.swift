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
                if store.busy {
                    LabeledContent(language.text("Zielkompression"), value: options.codec.name(in: language))
                } else {
                    ConversionSettings(options: $options)
                }
            }.padding(16).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
            if !store.busy {
                VStack(alignment: .leading, spacing: 10) {
                    Label(language.text("Die App speichert eine neue NUP. Die Originaldatei bleibt erhalten. Pakete, Metadaten und Inhalte werden übernommen und per SHA-256 geprüft."), systemImage: "checkmark.shield")
                    if options.codec != .raw {
                        Label(language.text("Programmdateien in ExeFS bleiben unkomprimiert. Andere Dateien werden nur komprimiert gespeichert, wenn sie kleiner werden; dadurch können gemischte Inhalte entstehen."), systemImage: "shippingbox")
                        Label(language.text("Für die neue NUP wird zusätzlicher freier Speicherplatz benötigt. Die Platzersparnis hängt von den Inhalten ab. Es wird kein vollständig entpackter Spielordner angelegt."), systemImage: "internaldrive")
                    }
                }.font(.callout).foregroundStyle(.secondary).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            if store.hasPendingEdits {
                Text(language.text("Vor der Konvertierung Änderungen übernehmen oder verwerfen.")).foregroundStyle(.orange)
            }
            if let error = store.conversionError { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if store.busy {
                WorkspaceProgress(store: store)
            }
            HStack {
                Button(language.text("Schließen")) { store.showingConversion = false }.disabled(store.busy).keyboardShortcut(.cancelAction)
                if !store.busy { CompressionPreviewButton(source: .archive(archive.url, options)) }
                Spacer()
                if store.busy { Button(language.text("Abbrechen"), action: store.cancel) }
                else {
                    Button(language.text("Konvertierte NUP speichern …")) { store.convert(options: options) }
                        .studioPrimaryAction().keyboardShortcut(.defaultAction).disabled(store.hasPendingEdits)
                }
            }
            .studioDialogActions()
        }.padding(24).frame(width: 650).interactiveDismissDisabled(store.busy)
    }
}

struct ConversionSettings: View {
    @Environment(\.appLanguage) private var language
    @Binding var options: ArchiveConversionOptions

    var body: some View {
        HStack {
            Text(language.text("Zielkompression")).fontWeight(.medium)
            Spacer()
            Picker(language.text("Zielkompression"), selection: $options.codec) {
                ForEach(NUPCompressionCodec.allCases, id: \.self) { codec in
                    Text(codec.name(in: language)).tag(codec)
                }
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 430)
                .accessibilityLabel(language.text("Zielkompression"))
        }
        if options.codec == .raw {
            Label(language.text("RAW speichert alle Dateien unkomprimiert in einer neuen NUP. Dafür kann deutlich mehr freier Speicherplatz nötig sein."), systemImage: "internaldrive")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if options.codec == .zstandard {
            ZstandardControl(level: $options.level)
        }
    }
}

struct ZstandardControl: View {
    @Environment(\.appLanguage) private var language
    @Binding var level: Int

    var body: some View {
        let title = language.text("Zstandard-Stufe")
        HStack(spacing: 12) {
            Text(title).fontWeight(.medium)
            Spacer(minLength: 8)
            Slider(value: Binding(get: { Double(level) }, set: { level = Int($0.rounded()) }), in: 1...19, step: 1)
                .frame(minWidth: 120, maxWidth: 260)
                .accessibilityLabel(title).accessibilityValue(String(level))
            Picker(title, selection: $level) {
                ForEach(1...19, id: \.self) { value in
                    Text(String(value)).tag(value)
                }
            }
            .labelsHidden().frame(width: 74).monospacedDigit().accessibilityLabel(title)
        }
        PerformanceControls(level: level)
    }
}

struct PerformanceControls: View {
    @Environment(\.appLanguage) private var language
    @AppStorage(PerformanceProfile.key) private var profile = PerformanceProfile.current(.standard)
    @AppStorage(ZstandardWorkers.preference) private var threads = 0
    @AppStorage(PerformanceProfile.ramKey) private var ram = 0
    @AppStorage(PerformanceProfile.energyKey) private var followEnergy = true
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    var level: Int?

    var body: some View {
        let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
        let maximum = ZstandardWorkers.configured(.standard, lowPower: lowPower && followEnergy).maximum(level: level ?? 3)
        HStack {
            Text(language.text("Leistung")).fontWeight(.medium)
            Spacer()
            Text(language.text("Bis zu \(String(maximum)) von \(String(cores)) Threads"))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                .help(language.text("Obergrenze für große Dateien. Die App berücksichtigt Dateigröße, Stufe und Arbeitsspeicher."))
            Picker(language.text("Leistung"), selection: $profile) {
                Text("Eco").tag(PerformanceProfile.eco)
                Text(language.text("Ausgeglichen")).tag(PerformanceProfile.balanced)
                Text(language.text("Maximale Leistung")).tag(PerformanceProfile.maximum)
                Text(language.text("Benutzerdefiniert")).tag(PerformanceProfile.custom)
            }.labelsHidden().frame(width: 190)
        }.onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        if profile == .custom {
            HStack {
                Picker(language.text("Zstandard-Threads"), selection: $threads) {
                    Text(language.text("Automatisch")).tag(0)
                    ForEach(1...cores, id: \.self) { count in Text(String(count)).tag(count) }
                    if threads > cores { Text(String(threads)).tag(threads) }
                    Text(language.text("Alle")).tag(-1)
                }
                Spacer()
                Picker(language.text("RAM-Budget"), selection: $ram) {
                    Text(language.text("Automatisch")).tag(0)
                    ForEach([512, 1024, 2048, 4096, 8192, 16384], id: \.self) { value in
                        Text("\(value) MiB").tag(value)
                    }
                }.help(language.text("Geschätztes Budget für Zstandard-Threads, höchstens ein Viertel des Arbeitsspeichers."))
            }.fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct CompressionPreviewButton: View {
    @Environment(\.appLanguage) private var language
    let source: CompressionPreview.Source
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            Label(language.text("Größenvorschau"), systemImage: "chart.bar.xaxis")
        }
        .help(language.text("Größenvorschau"))
        .popover(isPresented: $open) { PreviewResult(source: source) }
    }
}

private struct PreviewResult: View {
    @Environment(\.appLanguage) private var language
    let source: CompressionPreview.Source
    @State private var estimate: CompressionPreview?
    @State private var failure: String?

    private func size(_ bytes: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(Double(Int64.max / 2), bytes)), countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(language.text("Größenvorschau")).font(.headline)
            if let estimate {
                let difference = estimate.original - estimate.estimated
                LabeledContent(language.text("Geschätzte Größe"), value: "≈ " + size(estimate.estimated))
                LabeledContent(difference >= 0 ? language.text("Ersparnis") : language.text("Mehrbedarf"),
                               value: "≈ " + size(abs(difference)))
                if estimate.sampledBytes > 0 {
                    LabeledContent(language.text("Stichprobe"), value: size(Double(estimate.sampledBytes)))
                }
                Text(language.text("Die tatsächliche Größe kann je nach Inhalt abweichen."))
                    .font(.callout).foregroundStyle(.secondary)
            } else if let failure {
                Text(failure).textSelection(.enabled)
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(language.text("Vorschau wird berechnet …"))
                }
            }
        }
        .padding(18).frame(width: 320)
        .studioPopover()
        .task {
            let job = JobContext(), input = source
            do {
                estimate = try await withTaskCancellationHandler {
                    try await Task.detached(priority: .utility) { try input.estimate(context: job) }.value
                } onCancel: { job.cancel() }
            } catch is CancellationError {
            } catch { failure = error.localizedDescription }
        }
    }
}
