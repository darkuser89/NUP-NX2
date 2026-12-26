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
    @State private var helpNavigation = StudioHelpNavigation()
    @AppStorage(AppLanguage.preferenceKey) private var languageChoice: AppLanguage = .system
    @AppStorage("largerControls") private var largerControls = false

    var body: some Scene {
        let language = languageChoice.resolved(preferred: Locale.preferredLanguages)
        Window("NUP Studio", id: "main") {
            ContentView(store: store, applicationDelegate: appDelegate)
                .environment(helpNavigation)
                .frame(minWidth: 980, minHeight: 680)
                .tint(.studioAccent)
                .controlSize(largerControls ? .large : .regular)
                .font(largerControls ? .system(size: 15) : .body)
                .environment(\.appLanguage, language)
                .environment(\.locale, language.locale)
                .task {
                    await store.recoverIncompleteOutputs()
                    store.restoreLibraryIfNeeded()
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
                    Task { await store.recoverIncompleteOutputs() }
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                    Task { await store.recoverIncompleteOutputs() }
                }
                // SwiftUI owns URL delivery once its scene is running; cold
                // Launch Services requests can arrive at the delegate earlier.
                .onOpenURL { appDelegate.receive([$0]) }
        }
        .defaultSize(width: 1180, height: 780)
        .onChange(of: language) { appDelegate.menuLocalization.update(language) }
        .commands {
            WorkspaceCommands(store: store, language: language)
            CommandGroup(replacing: .newItem) {
                Button(language.text("NUP öffnen …"), action: store.openPanel)
                    .keyboardShortcut("o").disabled(store.busy)
                Button(language.text("NUP-Ordner auswählen …"), action: store.chooseLibrary)
                    .keyboardShortcut("o", modifiers: [.command, .shift]).disabled(store.busy)
                Button(language.text("Container erstellen …")) { store.section = .pack }
                    .keyboardShortcut("n").disabled(store.busy)
            }
            CommandGroup(replacing: .saveItem) {
                Button(language.text("Übernehmen")) { store.applyEdits() }.keyboardShortcut("s").disabled(!store.canApplyEdits)
                Button(language.text("Speichern unter …"), action: store.saveDraftAs).keyboardShortcut("s", modifiers: [.command, .shift])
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
                    .keyboardShortcut("d", modifiers: [.command, .shift]).disabled(store.busy)
                Button(language.text("Vollständig prüfen")) { store.verify(deep: true) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(store.archive == nil || store.busy)
                Button(language.text("Gesamte NUP entpacken …"), action: store.extractAll)
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(store.archive == nil || store.busy)
                Button(language.text("Nur ausgewähltes Paket entpacken …")) { store.extract() }
                    .disabled(store.archive == nil || store.busy)
                Button(language.text("Kompression konvertieren …"), action: store.showConversion)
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
            AppSettingsView(choice: $languageChoice)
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
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.focusWorkspaceSearch) private var focusSearch

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button(language.text("NUP Studio-Hilfe")) { openWindow(id: StudioHelpView.windowID) }
                .keyboardShortcut("?")
        }
        CommandGroup(after: .sidebar) {
            Button(language.text("Container")) { store.section = .archive }.keyboardShortcut("1")
            Button(language.text("Bibliothek")) { store.section = .library }.keyboardShortcut("2")
            Button(language.text("Erstellen")) { store.section = .pack }.keyboardShortcut("3")
            Divider()
            Button(language.text("Suchen")) { focusSearch?() }
                .keyboardShortcut("f").disabled(focusSearch == nil)
            Button(language.text("Neu einlesen"), action: store.refreshLibrary)
                .keyboardShortcut("r").disabled(store.section != .library || store.library == nil || store.busy)
        }
    }
}
