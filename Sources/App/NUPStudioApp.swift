import SwiftUI

extension Color {
    static let studioAccent = Color("AccentColor")
}

private struct AppLanguageKey: EnvironmentKey {
    static let defaultValue = AppLanguage.en
}

extension EnvironmentValues {
    var appLanguage: AppLanguage {
        get { self[AppLanguageKey.self] }
        set { self[AppLanguageKey.self] = newValue }
    }
}

@main
struct NUPStudioApp: App {
    @NSApplicationDelegateAdaptor(WorkspaceApplicationDelegate.self) private var appDelegate
    @StateObject private var store = WorkspaceStore()
    @AppStorage(StudioShortcuts.key) private var shortcutData = Data()
    @StateObject private var updates = StudioUpdates()
    @State private var helpNavigation = StudioHelpNavigation()
    @AppStorage(AppLanguage.preferenceKey) private var languageChoice: AppLanguage = .system
    @AppStorage("largerControls") private var largerControls = false

    private var isTestHost: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        #else
        false
        #endif
    }

    var body: some Scene {
        let shortcuts = StudioShortcuts(shortcutData)
        let language = languageChoice.resolved(preferred: Locale.preferredLanguages)
        Window("NUP Studio", id: "main") {
            ContentView(store: store, applicationDelegate: appDelegate)
                .safeAreaInset(edge: .top, spacing: 0) { StudioUpdateBanner(updates: updates) }
                .environment(helpNavigation)
                .frame(minWidth: 980, minHeight: 570)
                .tint(.studioAccent)
                .controlSize(largerControls ? .large : .regular)
                .font(largerControls ? .system(size: 15) : .body)
                .environment(\.appLanguage, language)
                .environment(\.locale, language.locale)
                .task {
                    guard !isTestHost else { return }
                    updates.checkIfEnabled()
                    if !appDelegate.selectingFinderDestination { store.restoreLibraryIfNeeded() }
                    await store.recoverIncompleteOutputs()
                }
                .task(id: store.pendingBatch?.scheduledAt) {
                    guard !isTestHost, store.pendingBatch?.scheduledAt != nil else { return }
                    while !Task.isCancelled {
                        if !appDelegate.selectingFinderDestination { store.startDueBatch() }
                        guard let start = store.pendingBatch?.scheduledAt else { return }
                        do { try await Task.sleep(for: .seconds(max(3, min(15, start.timeIntervalSinceNow)))) }
                        catch { return }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    if !isTestHost { updates.checkIfEnabled() }
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
                    if !isTestHost { Task { await store.recoverIncompleteOutputs() } }
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                    if !isTestHost { Task { await store.recoverIncompleteOutputs() } }
                }
                // SwiftUI owns URL delivery once its scene is running; cold
                // Launch Services requests can arrive at the delegate earlier.
                .onOpenURL { appDelegate.receive([$0]) }
        }
        .defaultSize(width: 1180, height: 780)
        .onChange(of: language) { appDelegate.menuLocalization.update(language) }
        .commands {
            WorkspaceCommands(store: store, language: language, shortcuts: shortcuts)
            CommandGroup(replacing: .newItem) {
                Button(language.text("NUP öffnen …"), action: store.openPanel)
                    .keyboardShortcut(shortcuts[.open].shortcut).disabled(store.busy)
                Button(language.text("NUP-Ordner auswählen …"), action: store.chooseLibrary)
                    .keyboardShortcut(shortcuts[.folders].shortcut).disabled(store.busy)
                Button(language.text("Container erstellen …")) { store.section = .pack }
                    .keyboardShortcut(shortcuts[.pack].shortcut).disabled(store.busy)
            }
            CommandGroup(replacing: .saveItem) {
                Button(language.text("Übernehmen")) { store.applyEdits() }.keyboardShortcut(shortcuts[.save].shortcut).disabled(!store.canApplyEdits)
                Button(language.text("Speichern unter …"), action: store.saveDraftAs).keyboardShortcut(shortcuts[.saveAs].shortcut)
                    .disabled(store.editDraft == nil || store.busy || store.editDraft?.validationError != nil)
            }
            CommandGroup(after: .saveItem) {
                Button(language.text("Fenster schließen")) { store.requestWindowClose() }.keyboardShortcut("w")
            }
            CommandGroup(replacing: .appTermination) {
                Button(language.text("NUP Studio beenden"), action: store.requestQuit).keyboardShortcut("q")
            }
            CommandMenu(language.text("Container")) {
                Button(language.text("NUP diagnostizieren / reparieren …"), action: store.diagnosePanel)
                    .keyboardShortcut(shortcuts[.diagnose].shortcut).disabled(store.busy)
                Button(language.text("Vollständig prüfen")) { store.verify(deep: true) }
                    .keyboardShortcut(shortcuts[.verify].shortcut)
                    .disabled(store.archive == nil || store.busy)
                Button(language.text("Gesamte NUP entpacken …"), action: store.extractAll)
                    .keyboardShortcut(shortcuts[.extract].shortcut)
                    .disabled(store.archive == nil || store.busy)
                Button(language.text("Nur ausgewähltes Paket entpacken …")) { store.extract() }
                    .disabled(store.archive == nil || store.busy)
                Button(language.text("Kompression konvertieren …"), action: store.showConversion)
                    .keyboardShortcut(shortcuts[.convert].shortcut)
                    .disabled(store.archive == nil || store.busy)
                Divider()
                Button(language.text("Abbrechen"), action: store.cancel).keyboardShortcut(".").disabled(!store.busy)
            }
        }
        Window(language.text("NUP Studio-Hilfe"), id: StudioHelpView.windowID) {
            StudioHelpView(navigation: helpNavigation, language: language)
                .tint(.studioAccent)
                .controlSize(largerControls ? .large : .regular)
                .font(largerControls ? .system(size: 15) : .body)
                .environment(\.appLanguage, language)
                .environment(\.locale, language.locale)
        }
        .defaultSize(width: 900, height: 650)
        Settings {
            AppSettingsView(choice: $languageChoice, updates: updates, refreshJobs: appDelegate.refreshJobPresentation)
                .tint(.studioAccent)
                .environment(\.appLanguage, language)
                .environment(\.locale, language.locale)
        }
        .onChange(of: language) { appDelegate.menuLocalization.update(language) }
    }
}

private struct WorkspaceCommands: Commands {
    @ObservedObject var store: WorkspaceStore
    let language: AppLanguage
    let shortcuts: StudioShortcuts
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.focusWorkspaceSearch) private var focusSearch

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button(language.text("NUP Studio-Hilfe")) { openWindow(id: StudioHelpView.windowID) }
                .keyboardShortcut("?")
        }
        CommandGroup(after: .sidebar) {
            Button(language.text("Container")) { store.section = .archive }.keyboardShortcut(shortcuts[.archive].shortcut)
            Button(language.text("Bibliothek")) { store.section = .library }.keyboardShortcut(shortcuts[.library].shortcut)
            Button(language.text("Erstellen")) { store.section = .pack }.keyboardShortcut(shortcuts[.create].shortcut)
            Divider()
            Button(language.text("Suchen")) { focusSearch?() }
                .keyboardShortcut(shortcuts[.search].shortcut).disabled(focusSearch == nil)
            Button(language.text("Neu einlesen"), action: store.refreshLibrary)
                .keyboardShortcut(shortcuts[.refresh].shortcut).disabled(store.section != .library || store.library == nil || store.busy)
        }
    }
}
