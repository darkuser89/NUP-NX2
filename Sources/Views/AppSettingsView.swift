import SwiftUI
import UserNotifications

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
    @ObservedObject var updates: StudioUpdates
    let refreshJobs: () -> Void

    var body: some View {
        Form {
            Section(language.text("Darstellung")) {
                StudioGlassSettings()
                if FinderCoverPreference.isAvailable {
                    FinderCoverControls()
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        Toggle(language.text("Spielcover im Finder"), isOn: .constant(false))
                            .disabled(true)
                        Text(language.text("In Arbeit. Die Spielcover im Finder sind vorübergehend deaktiviert. Die Vorschau mit der Leertaste bleibt verfügbar."))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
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
            StudioIntegrationControls(updates: updates, refreshJobs: refreshJobs)
            LibraryAndNetworkSettings(language: language)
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
            ShortcutSettings()
        }
        .formStyle(.grouped)
        .frame(width: 550)
        .frame(minHeight: 420, idealHeight: 620, maxHeight: 900)
        .background(SettingsWindowTitle(title: language.text("NUP Studio-Einstellungen")))
    }
}

struct StudioGlassSettings: View {
    @Environment(\.appLanguage) private var language
    private var glass = StudioGlass()
    @State private var preview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle(language.text("Liquid Glass"), isOn: glass.$requested)
                    .disabled(!StudioGlass.supported)
                Spacer()
                Button(language.text("Vorschau")) { preview = true }
                    .popover(isPresented: $preview) {
                        VStack(alignment: .leading, spacing: 12) {
                            Label(language.text("Darstellung"), systemImage: "paintpalette")
                                .font(.headline)
                            Text(glass.active ? language.text("Liquid Glass ist aktiv.") :
                                    language.text("Die Standarddarstellung ist aktiv."))
                            HStack {
                                Spacer()
                                Button(language.text("Schließen")) { preview = false }
                                    .keyboardShortcut(.cancelAction)
                            }
                        }
                        .padding(16).frame(width: 290)
                        .studioPopover()
                    }
            }
            Text(hint)
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hint: String {
        if !StudioGlass.supported { return language.text("Liquid Glass benötigt macOS 26 oder neuer.") }
        if glass.requested && !glass.active {
            return language.text("Bei reduzierter Transparenz oder erhöhtem Kontrast bleibt die Standarddarstellung aktiv.")
        }
        return language.text("Gilt für Hauptfenster, Seitenleiste, Pop-ups und Dialoge.")
    }
}

private struct StudioIntegrationControls: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var updates: StudioUpdates
    let refreshJobs: () -> Void
    @AppStorage(StudioPreferences.dock) private var dock = true
    @AppStorage(StudioPreferences.menu) private var menu = false
    @AppStorage(TaskMonitor.enabledKey) private var charts = true
    @AppStorage(StudioPreferences.notifications) private var notifications = false
    @AppStorage(StudioPreferences.updates) private var automatic = false
    @State private var requesting = false
    @State private var denied = false

    var body: some View {
        Section(language.text("Aufträge unter macOS")) {
            Toggle(language.text("Live-Diagramme für CPU, RAM und Durchsatz"), isOn: $charts)
                .onChange(of: charts) { refreshJobs() }
            Toggle(language.text("Fortschritt im Dock anzeigen"), isOn: $dock)
                .onChange(of: dock) { refreshJobs() }
            Toggle(language.text("Laufenden Auftrag in der Menüleiste anzeigen"), isOn: $menu)
                .onChange(of: menu) { refreshJobs() }
            Toggle(language.text("Nach Aufträgen benachrichtigen"), isOn: Binding(
                get: { notifications }, set: changeNotifications
            ))
            .disabled(requesting)
            .onChange(of: notifications) { refreshJobs() }
            if denied {
                Text(language.text("Erlaube NUP Studio Mitteilungen in den Systemeinstellungen."))
                    .font(.callout).foregroundStyle(.orange)
            }
        }
        Section(language.text("Updates")) {
            Toggle(language.text("Automatisch auf GitHub nach Updates suchen"), isOn: $automatic)
                .onChange(of: automatic) { updates.checkIfEnabled() }
            Text(language.text("Beim Aktivieren der App höchstens einmal täglich. Nur ein Hinweis, keine automatische Installation."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button(language.text("Jetzt suchen"), action: updates.checkNow)
                    .disabled(updates.state == .checking)
                Spacer()
                switch updates.state {
                case .idle: EmptyView()
                case .checking: ProgressView().controlSize(.small)
                case .current: Text(language.text("NUP Studio ist aktuell."))
                case .failed: Text(language.text("Update-Suche fehlgeschlagen.")).foregroundStyle(.orange)
                case let .available(release):
                    Link(language.text("NUP Studio \(release.tag) ist verfügbar."), destination: release.page)
                }
            }
        }
    }

    private func changeNotifications(_ enabled: Bool) {
        denied = false
        guard enabled else { notifications = false; return }
        requesting = true
        Task {
            let authorized = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            notifications = authorized == true
            denied = !notifications
            requesting = false
        }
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
