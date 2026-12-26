import SwiftUI

struct AppSettingsView: View {
    @Environment(\.appLanguage) private var language
    @AppStorage("largerControls") private var largerControls = false
    @AppStorage(LibraryDiskCache.disabledKey) private var cacheDisabled = false
    @AppStorage(LibraryNaming.useFolderKey) private var useFolderName = false
    @AppStorage(LibraryNaming.templateKey) private var template = LibraryNaming.standard
    @State private var cacheNotice = ""
    @AppStorage(TransferActivity.preference) private var keepAwake = true
    @AppStorage(PerformanceProfile.energyKey) private var followEnergy = true
    @Binding var choice: AppLanguage

    var body: some View {
        Form {
            Section(language.text("Darstellung")) {
                FinderCoverControls()
                Toggle(language.text("Größere Bedienelemente"), isOn: $largerControls)
                Text(language.text("Vergrößert Schaltflächen, Eingabefelder und Listentext im Hauptfenster."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Picker(language.text("Sprache der App"), selection: $choice) {
                ForEach(AppLanguage.allCases) { option in
                    Text(option.name(in: language)).tag(option)
                }
            }
            LabeledContent(language.text("Aktive Sprache"), value: language.name(in: language))
            Section(language.text("Bibliothekscache")) {
                Toggle(language.text("Metadaten und kleine Cover lokal speichern"), isOn: Binding(
                    get: { !cacheDisabled }, set: { cacheDisabled = !$0; cacheNotice = "" }
                ))
                Text(language.text("Bis zu 64 MiB auf diesem Mac. Geänderte NUPs werden neu eingelesen."))
                    .font(.callout).foregroundStyle(.secondary)
                Button(language.text("Bibliothekscache leeren")) {
                    Task {
                        do {
                            try await LibraryMetadataLoader.shared.clearCache()
                            cacheNotice = language.text("Bibliothekscache geleert.")
                        } catch { cacheNotice = error.localizedDescription }
                    }
                }
                if !cacheNotice.isEmpty { Text(cacheNotice).font(.callout) }
            }
            Section(language.text("Leistung")) {
                PerformanceControls()
                Toggle(language.text("Bei macOS-Stromsparmodus höchstens 2 Threads nutzen"), isOn: $followEnergy)
            }
            Section(language.text("Namensvorlage")) {
                HStack {
                    TextField(language.text("Namensvorlage"), text: $template)
                        .labelsHidden().textFieldStyle(.roundedBorder)
                    Button(language.text("Standard")) { template = LibraryNaming.standard }
                }
                Text(language.text("{title} Titel · {id} Titel-ID · {version} Version · {dlc} Anzahl DLCs · {codec} Kompression"))
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                if let example = try? LibraryNaming.example.filename(template) {
                    Text(example).font(.callout).monospaced().textSelection(.enabled)
                } else {
                    Label(language.text("Ungültige Vorlage. Verwende mindestens einen bekannten Platzhalter und keine Pfade."),
                          systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                }
                Toggle(language.text("Beim Erstellen Dateinamen aus Metadaten vorschlagen"), isOn: Binding(
                    get: { !useFolderName }, set: { useFolderName = !$0 }
                ))
            }
            Section(language.text("Packen und Konvertieren")) {
                Toggle(language.text("Automatischen Ruhezustand verhindern"), isOn: $keepAwake)
                Text(language.text("Gilt für die Dauer des Auftrags. Der Bildschirm darf sich ausschalten."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section(language.text("Tastaturkurzbefehle")) {
                LabeledContent(language.text("Container") + " · " + language.text("Bibliothek") + " · " + language.text("Erstellen"), value: "⌘1 · ⌘2 · ⌘3")
                LabeledContent(language.text("Suchen"), value: "⌘F")
                LabeledContent(language.text("Neu einlesen"), value: "⌘R")
                LabeledContent(language.text("Übernehmen"), value: "⌘S")
                LabeledContent(language.text("Abbrechen"), value: "⌘.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 550, height: 690)
        .background(SettingsWindowTitle(title: language.text("NUP Studio-Einstellungen")))
    }
}

private struct FinderCoverControls: View {
    @Environment(\.appLanguage) private var language
    @State private var enabled: Bool?
    @State private var style = FinderCoverPreference.style
    @State private var updating = false
    @State private var failed = false
    @State private var confirmCacheReset = false
    @State private var cacheCleared: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle(language.text("Spielcover im Finder"), isOn: Binding(
                get: { enabled == true }, set: { refresh($0) }
            ))
            .disabled(updating || enabled == nil)
            if enabled == true {
                Picker(language.text("Vorschaustil"), selection: Binding(
                    get: { style }, set: { refresh(newStyle: $0) }
                )) {
                    Text(language.text("Spielkarte")).tag(FinderCoverStyle.card)
                    Text(language.text("Nur Spielicon")).tag(FinderCoverStyle.icon)
                }
                .pickerStyle(.segmented)
                .disabled(updating)
            }
            if failed {
                Text(language.text("Quick Look konnte nicht umgestellt oder abgefragt werden. Prüfe die Erweiterungen in den Systemeinstellungen."))
                    .font(.callout).foregroundStyle(.orange)
                Button(language.text("Erneut versuchen")) { refresh() }.disabled(updating)
            } else {
                Text(language.text("Ausschalten stoppt neue Vorschauen. Der Finder kann bereits geladene Bilder weiter anzeigen."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(language.text("Vorschau-Cache leeren …")) { confirmCacheReset = true }
                    .buttonStyle(.link).font(.callout).disabled(updating)
                if let cacheCleared {
                    Text(cacheCleared ? language.text("Cache geleert. Öffne den Ordner erneut.") :
                        language.text("Der Vorschau-Cache konnte nicht geleert werden."))
                        .font(.callout).foregroundStyle(cacheCleared ? Color.secondary : Color.orange)
                }
            }
        }
        .alert(language.text("Quick-Look-Cache für alle Dateitypen leeren?"), isPresented: $confirmCacheReset) {
            Button(language.text("Abbrechen"), role: .cancel) {}
            Button(language.text("Cache leeren"), role: .destructive) { resetCache() }
        } message: {
            Text(language.text("macOS erstellt Vorschauen für alle Dateitypen bei Bedarf neu. Das kann zusätzliche Lesezugriffe verursachen. Deine Dateien bleiben unverändert."))
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func refresh(_ desired: Bool? = nil, newStyle: FinderCoverStyle? = nil) {
        guard !updating else { return }
        updating = true
        cacheCleared = nil
        Task {
            defer {
                style = FinderCoverPreference.style
                updating = false
            }
            do {
                if let newStyle {
                    try await FinderCoverSettings.shared.setStyle(newStyle)
                } else {
                    enabled = try await FinderCoverSettings.shared.update(to: desired)
                }
                failed = false
            } catch {
                if newStyle == nil { enabled = nil }
                failed = true
            }
        }
    }

    private func resetCache() {
        guard !updating else { return }
        updating = true
        Task {
            defer { updating = false }
            do {
                try await FinderCoverSettings.shared.clearQuickLookCache()
                cacheCleared = true
            } catch {
                cacheCleared = false
            }
        }
    }
}

private struct SettingsWindowTitle: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> TitleView { TitleView() }
    func updateNSView(_ view: TitleView, context: Context) { view.title = title }

    final class TitleView: NSView {
        var title: String? { didSet { updateTitle() } }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateTitle()
        }

        private func updateTitle() {
            if let title, window?.title != title { window?.title = title }
        }
    }
}
