import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    let applicationDelegate: WorkspaceApplicationDelegate
    @Environment(\.openWindow) private var openWindow
    private var glassPreference = StudioGlass()
    @State private var libraryArt: NSImage?
    @State private var targeted = false

    init(store: WorkspaceStore, applicationDelegate: WorkspaceApplicationDelegate) {
        self.store = store
        self.applicationDelegate = applicationDelegate
    }

    var body: some View {
        let glass = glassPreference.active
        NavigationSplitView {
            VStack(spacing: 0) {
                List {
                    Section(language.text("Arbeitsbereich")) {
                        ForEach(WorkspaceSection.allCases) { section in
                            let selected = store.section == section
                            let filled = selected && !glass
                            Button { store.section = section } label: {
                                Label {
                                    Text(section.title(in: language))
                                        .fontWeight(selected ? .semibold : .regular)
                                        .foregroundStyle(filled ? Color.white : .primary)
                                        .lineLimit(1).padding(.trailing, selected ? 18 : 0)
                                } icon: {
                                    Image(systemName: section.symbol)
                                        .foregroundStyle(filled ? Color.white : (glass && !selected ? .primary : .studioAccent))
                                }
                                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                                .overlay(alignment: .trailing) {
                                    if selected { Image(systemName: "checkmark").font(.callout.bold()).foregroundStyle(filled ? Color.white : .primary).accessibilityHidden(true) }
                                }
                                .padding(.horizontal, 6)
                                .background(selected ? (glass ? Color.primary.opacity(0.13) : .studioAccent) : .clear,
                                            in: RoundedRectangle(cornerRadius: glass ? 18 : 8))
                                .contentShape(Rectangle())
                                .padding(.horizontal, -6)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .listRowInsets(EdgeInsets())
                        }
                    }
                    if !store.recent.isEmpty {
                        Section(language.text("Zuletzt geöffnet")) {
                            ForEach(store.recent, id: \.self) { path in
                                Button { store.open(URL(fileURLWithPath: path, isDirectory: false)) } label: {
                                    Label {
                                        Text(URL(fileURLWithPath: path, isDirectory: false).deletingPathExtension().lastPathComponent)
                                    } icon: {
                                        NUPDocumentIcon(size: 24)
                                    }
                                    .lineLimit(1).truncationMode(.middle)
                                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                                    .contentShape(Rectangle())
                                    .help(path)
                                    .accessibilityHint(path)
                                }.buttonStyle(.plain).disabled(store.busy)
                            }
                        }
                    }
                }.listStyle(.sidebar)
                .scrollContentBackground(glass ? .hidden : .automatic)
                .padding(.top, glass ? 6 : 0)
                .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                    let sections = WorkspaceSection.allCases
                    guard let current = store.section, let index = sections.firstIndex(of: current) else { return .ignored }
                    let next = index + (key.key == .upArrow ? -1 : 1)
                    guard sections.indices.contains(next) else { return .ignored }
                    store.section = sections[next]
                    return .handled
                }
                Divider().padding(.horizontal, 12).opacity(glass ? 0 : 1)
                HStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 30, height: 30)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("NUP Studio").font(.callout.weight(.medium))
                        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                            Text(verbatim: "v" + version).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    SettingsLink {
                        Label(language.text("NUP Studio-Einstellungen"), systemImage: "gearshape").frame(width: 30, height: 30)
                    }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        .tint(glass ? Color.primary : .studioAccent)
                        .help(language.text("NUP Studio-Einstellungen"))
                }
                .padding(.horizontal, glass ? 8 : 15).padding(.vertical, glass ? 5 : 12)
                .padding(glass ? 7 : 0)
            }
            .studioGlassSurface(glass, radius: 20, clear: true)
            .padding(glass ? 6 : 0)
            .background {
                if glass, let libraryArt {
                    StudioCoverLight(image: libraryArt).opacity(0.19)
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 224, max: 280)
        } detail: {
            VStack(spacing: 0) {
                WorkspaceDetail(store: store)
                Divider().opacity(glass ? 0 : 1)
                VStack(spacing: 0) {
                    ArchiveEditBar(store: store)
                    StatusBar(store: store)
                }
                .studioGlassSurface(glass, radius: 20, clear: true)
                .padding(.horizontal, glass ? 10 : 0)
                .padding(.vertical, glass ? 5 : 0)
            }
            .background(alignment: .top) {
                if glass {
                    // Restrict desktop blending to the controls. A table
                    // needs consistent contrast even over a bright desktop.
                    StudioWindowBackdrop(material: .underWindowBackground)
                        .overlay {
                            if let libraryArt {
                                StudioCoverLight(image: libraryArt).opacity(0.24)
                            }
                        }
                        .overlay {
                            LinearGradient(colors: [Color(nsColor: .windowBackgroundColor).opacity(0.36), Color(nsColor: .windowBackgroundColor)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                        .frame(height: 230)
                        .allowsHitTesting(false)
                }
            }
            .onPreferenceChange(LibraryBackdropKey.self) { libraryArt = $0 }
            .environment(\.studioWindowGlass, glass)
        }
        .onAppear {
            let action = openWindow
            applicationDelegate.attach(store: store, showMainWindow: { action(id: "main") })
        }
        .onChange(of: store.libraryCoverDraft == nil) { _, _ in store.drainPendingOpenIfPossible() }
        .onChange(of: store.repairReport == nil) { _, _ in store.drainPendingOpenIfPossible() }
        .onChange(of: store.pendingNavigation == nil) { _, _ in store.drainPendingOpenIfPossible() }
        .onChange(of: store.showingConversion) { _, _ in store.drainPendingOpenIfPossible() }
        .onChange(of: store.metadataBatch == nil) { _, _ in store.drainPendingOpenIfPossible() }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button(action: store.openPanel) { Label(language.text("Öffnen"), systemImage: "folder") }
                    .disabled(store.busy).help(language.text("NUP öffnen …"))
                if store.section != .library {
                    Button(action: store.chooseLibrary) { Label(language.text("NUP-Ordner"), systemImage: "folder.badge.plus") }
                        .disabled(store.busy).help(language.text("NUP-Ordner auswählen …"))
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    if let archive = store.archive, store.section == .archive { store.inspect(archive.url, deep: false) }
                    else { store.diagnosePanel() }
                } label: { Label(language.text("Diagnose / Reparatur"), systemImage: "wrench.and.screwdriver") }
                    .disabled(store.busy).help(language.text("Diagnose / Reparatur"))
                if store.archive != nil && store.section == .archive {
                    Button { store.verify(deep: true) } label: { Label(language.text("Prüfen"), systemImage: "checkmark.shield") }
                        .disabled(store.busy).help(language.text("Vollständig mit SHA-256 prüfen"))
                    Button(action: store.extractAll) { Label(language.text("Gesamte NUP entpacken …"), systemImage: "square.and.arrow.down") }
                        .disabled(store.busy).help(language.text("Gesamte NUP entpacken …"))
                    Button(action: store.showConversion) { Label(language.text("Konvertieren"), systemImage: "arrow.triangle.2.circlepath") }
                        .disabled(store.busy).help(language.text("Kompression konvertieren …"))
                }
            }
        }
        .overlay {
            if targeted && store.canReceiveFiles && store.libraryCoverDraft == nil {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.studioAccent.opacity(0.1))
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.studioAccent, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.down.doc.fill").font(.system(size: 40))
                        Text(language.text("NUP-Datei hier öffnen")).font(.title2.weight(.semibold))
                        Text(store.section == .pack ? language.text("Oder einen Dump-Quellordner ablegen") : language.text("Oder einen Ordner als NUP-Bibliothek laden"))
                            .foregroundStyle(.secondary)
                    }
                    .padding(28)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
                .padding(8)
                .allowsHitTesting(false)
            }
        }
        .background(WorkspaceWindowGuard(store: store))
        .modifier(LibraryObservation(store: store))
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted, perform: store.receiveDrop)
        .alert(language.text("Vorgang fehlgeschlagen"), isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button(language.text("OK")) { store.error = nil }
        } message: { Text(store.error ?? "") }
        .confirmationDialog(language.text("Nicht übernommene Änderungen"), isPresented: Binding(get: { store.pendingNavigation != nil }, set: { if !$0 { store.pendingNavigation = nil } }), titleVisibility: .visible) {
            Button(language.text("Übernehmen und fortfahren"), action: store.applyAndContinue).disabled(!store.canApplyEdits)
            Button(language.text("Verwerfen und fortfahren"), role: .destructive, action: store.discardAndContinue)
            Button(language.text("Abbrechen"), role: .cancel) { store.pendingNavigation = nil }
        } message: { Text(language.text("Metadaten und Dateiänderungen sind noch nicht gespeichert. Dein Entwurf bleibt bis zur Auswahl erhalten.")) }
        .sheet(item: $store.namingPlan, onDismiss: {
            store.namingReport = nil
            store.drainPendingOpenIfPossible()
        }) { plan in
            LibraryNamingView(store: store, plan: plan)
        }
        .sheet(item: $store.integrityReport, onDismiss: store.drainPendingOpenIfPossible) { report in
            LibraryIntegrityView(store: store, report: report)
        }
        .sheet(item: $store.libraryCoverDraft) { draft in
            LibraryCoverEditor(store: store, draft: draft)
        }
        .sheet(item: $store.repairReport) { report in
            ArchiveRepairView(store: store, report: report).id(report.id)
        }
        .sheet(isPresented: Binding(get: { store.metadataBatch != nil }, set: {
            if !$0 && !store.busy { store.metadataBatch = nil }
        })) {
            LibraryMetadataBatchView(store: store)
        }
        .sheet(isPresented: $store.showingConversion) {
            if !store.batchEntries.isEmpty {
                BatchConversionView(store: store, entries: store.batchEntries)
            } else if let archive = store.archive {
                ArchiveConversionView(store: store, archive: archive)
            }
        }
    }
}

struct WorkspaceDetail: View {
    @ObservedObject var store: WorkspaceStore

    var body: some View {
        let showingLibrary = store.section == .library
        ZStack {
            // Keep the native table/grid and its scroll offset alive while a
            // document is open. Only a different library resets this state.
            if showingLibrary || store.library != nil {
                LibraryView(store: store)
                    .id(store.library?.folders)
                    .opacity(showingLibrary ? 1 : 0)
                    .disabled(!showingLibrary)
                    .allowsHitTesting(showingLibrary)
                    .accessibilityHidden(!showingLibrary)
            }
            if !showingLibrary {
                if store.section == .pack { PackView(store: store) }
                else if let archive = store.archive { ArchiveView(store: store, archive: archive).id(archive.snapshotID) }
                else { WelcomeView(store: store) }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct StatusBar: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.studioWindowGlass) private var glass
    @ObservedObject var store: WorkspaceStore
    @State private var showActivity = false
    @AppStorage(TaskMonitor.enabledKey) private var charts = true
    var body: some View {
        HStack(spacing: 12) {
            if store.busy {
                ProgressView(value: store.fraction).frame(width: 100).accessibilityLabel(store.status.text(in: language))
                Text(store.fraction, format: .percent.precision(.fractionLength(0)))
                    .font(.callout.monospacedDigit()).accessibilityHidden(true)
            }
            else {
                switch store.outcome {
                case .idle: Image(systemName: "circle.dotted").foregroundStyle(.secondary)
                case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary)
                case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                case .cancelled: Image(systemName: "stop.circle").foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(store.status.text(in: language)).font(.callout).lineLimit(2).truncationMode(.middle)
                    .textSelection(.enabled).help(store.status.text(in: language))
                if store.busy, !store.showingConversion, let meter = store.context?.meter {
                    TransferReadout(meter: meter)
                }
                if charts && store.busy && !store.showingConversion && store.workspaceWindow?.attachedSheet == nil {
                    TaskCharts()
                }
            }
            Spacer(minLength: 8).frame(maxWidth: glass && !store.busy ? 12 : nil)
            if store.busy, !store.showingConversion, store.context?.meter != nil { PauseControl(store: store) }
            if store.busy, !store.showingConversion { CompactJobButton(store: store) }
            if store.busy { Button(language.text("Abbrechen"), action: store.cancel) }
            else if store.lastOutput != nil { Button(language.text("Im Finder"), action: store.reveal) }
            Button { showActivity.toggle() } label: { Label(language.text("Sitzungsprotokoll"), systemImage: "list.bullet.rectangle").labelStyle(.iconOnly).frame(width: 30, height: 28) }
                .buttonStyle(.borderless).tint(glass ? Color.primary : .studioAccent)
                .help(language.text("Sitzungsprotokoll"))
                .popover(isPresented: $showActivity) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(language.text("Diese Sitzung")).font(.headline)
                        if store.activity.isEmpty { Text(language.text("Noch keine Vorgänge.")).foregroundStyle(.secondary) }
                        else {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(Array(store.activity.enumerated()), id: \.offset) { index, message in
                                        if index > 0 { Divider() }
                                        Text(message.text(in: language)).font(.callout).textSelection(.enabled)
                                    }
                                }
                            }.frame(maxHeight: 320)
                        }
                    }.padding(20).frame(width: 420)
                        .studioPopover()
                }
        }.padding(.horizontal, glass ? 8 : 18).padding(.vertical, glass ? 5 : 10)
    }
}

private struct WelcomeView: View {
    @AppStorage(StudioShortcuts.key) private var shortcutData = Data()
    @Environment(\.appLanguage) private var language
    @Environment(\.studioWindowGlass) private var glass
    @ObservedObject var store: WorkspaceStore
    var body: some View {
        let shortcuts = StudioShortcuts(shortcutData)
        VStack(spacing: 24) {
            VStack(spacing: 8) {
                NUPDocumentIcon(size: 112)
                Text("NUP Studio").font(.largeTitle.bold()).accessibilityHeading(.h1)
                Text(language.text("NUP-Datei oder NUP-Ordner aus dem Finder ins Fenster ziehen"))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            VStack(spacing: 0) {
                action(language.text("NUP öffnen …"), symbol: "folder", shortcut: shortcuts[.open].label, perform: store.openPanel)
                Divider().padding(.leading, 54)
                action(language.text("NUP-Ordner auswählen …"), symbol: "books.vertical", shortcut: shortcuts[.folders].label, perform: store.chooseLibrary)
                Divider().padding(.leading, 54)
                action(language.text("Container erstellen"), symbol: "plus.square", shortcut: shortcuts[.pack].label) { store.section = .pack }
            }
            .background {
                if !glass { RoundedRectangle(cornerRadius: 15).fill(.background) }
            }
            .overlay {
                if !glass { RoundedRectangle(cornerRadius: 15).strokeBorder(.separator).allowsHitTesting(false) }
            }
            .studioGlassSurface(glass, radius: 15)
            .frame(maxWidth: 440)
        }
        .padding(32).disabled(store.busy)
    }

    private func action(_ title: String, symbol: String, shortcut: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 14) {
                Image(systemName: symbol).foregroundStyle(.tint).font(.title3).frame(width: 24).accessibilityHidden(true)
                Text(title).font(.body.weight(.medium))
                Spacer()
                Text(shortcut).font(.body.monospaced()).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .padding(.horizontal, 18).frame(minHeight: 54).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).foregroundStyle(.primary)
    }
}
