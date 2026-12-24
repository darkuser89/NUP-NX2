import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    let applicationDelegate: WorkspaceApplicationDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var targeted = false

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List {
                    Section(language.text("Arbeitsbereich")) {
                        ForEach(WorkspaceSection.allCases) { section in
                            let selected = store.section == section
                            Button { store.section = section } label: {
                                Label {
                                    Text(section.title(in: language))
                                        .fontWeight(selected ? .semibold : .regular)
                                        .foregroundStyle(selected ? Color.white : .primary)
                                } icon: {
                                    Image(systemName: section.symbol)
                                        .foregroundStyle(selected ? Color.white : .studioAccent)
                                }
                                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                                .padding(.horizontal, 6)
                                .background(selected ? Color.studioAccent : .clear, in: RoundedRectangle(cornerRadius: 8))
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
                                Button { store.open(URL(fileURLWithPath: path)) } label: {
                                    Label {
                                        Text(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
                                    } icon: {
                                        Image(systemName: "doc.zipper").foregroundStyle(Color.studioAccent)
                                    }
                                    .font(.callout).padding(.vertical, 2)
                                    .lineLimit(1).help(path)
                                }.buttonStyle(.plain).disabled(store.busy)
                            }
                        }
                    }
                }.listStyle(.sidebar)
                .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                    let sections = WorkspaceSection.allCases
                    guard let current = store.section, let index = sections.firstIndex(of: current) else { return .ignored }
                    let next = index + (key.key == .upArrow ? -1 : 1)
                    guard sections.indices.contains(next) else { return .ignored }
                    store.section = sections[next]
                    return .handled
                }
                Divider().padding(.horizontal, 12)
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
                        Label(language.text("NUP Studio-Einstellungen"), systemImage: "gearshape")
                    }.labelStyle(.iconOnly).buttonStyle(.borderless).help(language.text("NUP Studio-Einstellungen"))
                }.padding(.horizontal, 15).padding(.vertical, 12)
            }.navigationSplitViewColumnWidth(min: 190, ideal: 224, max: 280)
        } detail: {
            VStack(spacing: 0) {
                Group {
                    if store.section == .pack { PackView(store: store) }
                    else if store.section == .library { LibraryView(store: store) }
                    else if let archive = store.archive { ArchiveView(store: store, archive: archive).id(archive.snapshotID) }
                    else { WelcomeView(store: store) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                ArchiveEditBar(store: store)
                StatusBar(store: store)
            }
        }
        .onAppear {
            let action = openWindow
            applicationDelegate.attach(store: store, showMainWindow: { action(id: "main") })
        }
        .onChange(of: store.libraryCoverDraft == nil) { _, _ in store.drainPendingOpenIfPossible() }
        .onChange(of: store.repairReport == nil) { _, _ in store.drainPendingOpenIfPossible() }
        .onChange(of: store.pendingNavigation == nil) { _, _ in store.drainPendingOpenIfPossible() }
        .onChange(of: store.showingConversion) { _, _ in store.drainPendingOpenIfPossible() }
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
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted, perform: store.receiveDrop)
        .alert(language.text("Vorgang fehlgeschlagen"), isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button(language.text("OK")) { store.error = nil }
        } message: { Text(store.error ?? "") }
        .confirmationDialog(language.text("Nicht übernommene Änderungen"), isPresented: Binding(get: { store.pendingNavigation != nil }, set: { if !$0 { store.pendingNavigation = nil } }), titleVisibility: .visible) {
            Button(language.text("Übernehmen und fortfahren"), action: store.applyAndContinue).disabled(!store.canApplyEdits)
            Button(language.text("Verwerfen und fortfahren"), role: .destructive, action: store.discardAndContinue)
            Button(language.text("Abbrechen"), role: .cancel) { store.pendingNavigation = nil }
        } message: { Text(language.text("Metadaten und Dateiänderungen sind noch nicht gespeichert. Dein Entwurf bleibt bis zur Auswahl erhalten.")) }
        .sheet(item: $store.libraryCoverDraft) { draft in
            LibraryCoverEditor(store: store, draft: draft)
        }
        .sheet(item: $store.repairReport) { report in
            ArchiveRepairView(store: store, report: report).id(report.id)
        }
        .sheet(isPresented: $store.showingConversion) {
            if let archive = store.archive { ArchiveConversionView(store: store, archive: archive) }
        }
    }
}

private struct StatusBar: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    @State private var showActivity = false
    var body: some View {
        HStack(spacing: 12) {
            if store.busy {
                ProgressView(value: store.fraction).frame(width: 100)
                Text(store.fraction, format: .percent.precision(.fractionLength(0)))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            else { Image(systemName: store.fraction == 1 ? "checkmark.circle.fill" : "circle.dotted").foregroundStyle(.secondary) }
            Text(store.status.text(in: language)).font(.caption).lineLimit(2)
                .textSelection(.enabled).help(store.status.text(in: language))
            Spacer(minLength: 8)
            if store.busy { Button(language.text("Abbrechen"), action: store.cancel).controlSize(.small) }
            else if store.lastOutput != nil { Button(language.text("Im Finder"), action: store.reveal).controlSize(.small) }
            Button { showActivity.toggle() } label: { Image(systemName: "list.bullet.rectangle") }
                .buttonStyle(.borderless).help(language.text("Sitzungsprotokoll"))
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
                }
        }.padding(.horizontal, 18).padding(.vertical, 10)
    }
}

private struct WelcomeView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 90, height: 90)
                    .accessibilityHidden(true)
                Text("NUP Studio").font(.system(size: 28, weight: .bold))
                Text(language.text("NUP-Datei oder NUP-Ordner aus dem Finder ins Fenster ziehen"))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Button(action: store.openPanel) {
                Label(language.text("NUP öffnen …"), systemImage: "folder").frame(minWidth: 155)
            }.buttonStyle(.borderedProminent).controlSize(.large)
            HStack(spacing: 22) {
                Button(action: store.chooseLibrary) {
                    Label(language.text("NUP-Ordner auswählen …"), systemImage: "books.vertical")
                }
                Button { store.section = .pack } label: {
                    Label(language.text("Container erstellen"), systemImage: "plus.square")
                }
            }.buttonStyle(.link)
        }
        .padding(42)
        .background(.tint.opacity(0.035), in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .strokeBorder(Color.studioAccent.opacity(0.32), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .allowsHitTesting(false)
        }
        .disabled(store.busy).padding(24)
    }
}
