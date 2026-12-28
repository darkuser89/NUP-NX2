import SwiftUI

struct ArchiveFileFailuresView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    let report: ArchiveRepairReport
    let check: ArchiveFileCheck
    @State private var selection = Set<Int>()
    @State private var search = ""

    private var filtered: [ArchiveFileFailure] {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return check.failures }
        return check.failures.filter {
            $0.path.localizedStandardContains(text) || $0.message.localizedStandardContains(text) ||
                String($0.package + 1) == text
        }
    }

    private var singlePackage: Bool {
        Set(check.failures.filter { selection.contains($0.id) }.map(\.package)).count == 1
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(language.text("\(String(describing: check.failed)) Dateifehler"), systemImage: "exclamationmark.doc").font(.headline).foregroundStyle(.red)
            Text(language.text("Die Auswahl markiert Dateien in der Inhaltsliste. Die Reparatur prüft immer alle Dateifehler."))
                .font(.callout).foregroundStyle(.secondary)
            let visible = filtered
            TextField(language.text("Dateipfad oder Fehler suchen"), text: $search)
                .textFieldStyle(.roundedBorder)
                .onChange(of: search) { selection.formIntersection(filtered.map(\.id)) }
            Table(visible, selection: $selection) {
                TableColumn("") { failure in
                    Toggle(language.text("Paket \(String(describing: failure.package + 1)): \(String(describing: failure.path)) auswählen"), isOn: Binding(
                        get: { selection.contains(failure.id) },
                        set: { if $0 { selection.insert(failure.id) } else { selection.remove(failure.id) } }
                    )).labelsHidden().toggleStyle(.checkbox)
                        .background(WorkspaceRowHighlight(selected: selection.contains(failure.id)))
                }.width(24)
                TableColumn(language.text("Paket")) { failure in Text(String(failure.package + 1)).foregroundStyle(selection.contains(failure.id) ? Color.white : .primary) }.width(65)
                TableColumn(language.text("Pfad")) { failure in Text(failure.path).foregroundStyle(selection.contains(failure.id) ? Color.white : .primary).lineLimit(2).help(failure.path) }.width(min: 180, ideal: 250)
                TableColumn(language.text("Fehler")) { failure in Text(failure.message).foregroundStyle(selection.contains(failure.id) ? Color.white : .primary).lineLimit(3).help(failure.message) }
                TableColumn(language.text("Zweite NUP")) { failure in
                    if let plan = store.sourceRepair {
                        if let issue = plan.issues[failure.id] {
                            Text(issue.title(in: language)).foregroundStyle(.orange)
                                .lineLimit(3).help(issue.title(in: language))
                        } else {
                            Label(language.text("Passend"), systemImage: "checkmark.circle").foregroundStyle(.green)
                        }
                    } else { Text("—").foregroundStyle(.secondary) }
                }.width(min: 110, ideal: 160)
            }.frame(height: 210).accessibilityLabel(language.text("Prüfbefunde"))
            HStack {
                Button(language.text("Alle auswählen")) { selection = Set(visible.map(\.id)) }
                Button(language.text("Keine")) { selection.removeAll() }
                Spacer()
                Text(verbatim: "\(visible.count) / \(check.failures.count)").monospacedDigit()
                Button(language.text("In Dateiliste auswählen")) { store.selectFailedFiles(report, files: selection) }
                    .disabled(selection.isEmpty || !singlePackage || !store.canSelectFailedFiles(report))
            }.disabled(store.busy)
            if !selection.isEmpty && !singlePackage {
                Text(language.text("Für die Inhaltsliste bitte Dateien eines Pakets auswählen.")).font(.callout).foregroundStyle(.secondary)
            }
            if !store.canSelectFailedFiles(report) {
                Text(language.text("Die Inhaltsliste ist nur für den unverändert geöffneten Container verfügbar. Die Befunde bleiben hier lesbar."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if check.failed > check.failures.count {
                Text(language.text("Alle Dateien wurden geprüft. Angezeigt werden die ersten \(String(describing: check.failures.count)) Dateifehler."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
