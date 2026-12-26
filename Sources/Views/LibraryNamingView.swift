import SwiftUI

struct LibraryNamingView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    let plan: LibraryNaming.Plan
    @State private var template = UserDefaults.standard.string(forKey: LibraryNaming.templateKey) ?? LibraryNaming.standard
    @State private var excluded = Set<URL>()

    var body: some View {
        let report = store.namingReport
        let rows = report?.rows ?? plan.rows(template: template)
        let count = rows.count { $0.destination != nil && !excluded.contains($0.id) }
        VStack(alignment: .leading, spacing: 14) {
            WorkspaceHeading(title: language.text("Vorschau der Dateinamen"), symbol: "pencil.line",
                subtitle: report == nil ? language.text("Nur die ausgewählten Dateien werden umbenannt. Ordner und Inhalte bleiben unverändert.")
                    : store.status.text(in: language))
            if report == nil {
                HStack {
                    TextField(language.text("Namensvorlage"), text: $template).textFieldStyle(.roundedBorder)
                    Button(language.text("Standard")) { template = LibraryNaming.standard }
                }
                .disabled(store.busy)
                Text(language.text("{title} Titel · {id} Titel-ID · {version} Version · {dlc} Anzahl DLCs · {codec} Kompression"))
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            List(rows) { row in
                HStack(spacing: 12) {
                    if report == nil && row.destination != nil {
                        Toggle(isOn: Binding(get: { !excluded.contains(row.id) }, set: { keep in
                            if keep { excluded.remove(row.id) } else { excluded.insert(row.id) }
                        })) { Text(row.id.lastPathComponent) }
                        .labelsHidden().toggleStyle(.checkbox).disabled(store.busy)
                    } else {
                        Image(systemName: row.renamed ? "checkmark.circle.fill" : "minus.circle")
                            .foregroundStyle(row.renamed ? Color.green : Color.secondary)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.id.path).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).help(row.id.path)
                        if let reason = row.reason {
                            Text(reason).fixedSize(horizontal: false, vertical: true)
                        } else if report != nil && !row.renamed {
                            Text(language.text("Abgebrochen"))
                        } else if let target = row.destination {
                            Label(target.lastPathComponent, systemImage: "arrow.right").fontWeight(.medium)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }.padding(.vertical, 5)
            }
            .listStyle(.inset)
            if store.busy { ProgressView(value: store.fraction) }
            HStack {
                if store.busy {
                    Button(language.text("Abbrechen"), action: store.cancel).keyboardShortcut(.cancelAction)
                } else {
                    Button(language.text("Schließen")) { store.namingPlan = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if report == nil {
                        Button(language.text("Umbenennen") + " (\(count))") {
                            store.applyNames(template: template, excluding: excluded)
                        }.buttonStyle(.borderedProminent).disabled(count == 0)
                    }
                }
            }
        }
        .padding(24).frame(width: 720, height: 530)
        .interactiveDismissDisabled(store.busy)
    }
}
