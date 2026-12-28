import SwiftUI

struct ArchiveSourceRepairView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    let report: ArchiveRepairReport

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(language.text("Reparatur mit zweiter NUP"), systemImage: "doc.on.doc")
                    .font(.headline)
                Spacer()
                Button(language.text("Zweite NUP wählen …")) {
                    if let url = FilePanels.repairSource() { store.checkRepairSource(report, donor: url) }
                }
                if store.sourceRepair?.reportID == report.id, store.sourceRepair?.complete == true {
                    Button(language.text("Reparierte Kopie sichern …")) {
                        let name = report.url.deletingPathExtension().lastPathComponent + "-repaired.nup"
                        if let url = FilePanels.save(name: name, title: language.text("Reparierte Kopie sichern …"),
                            detail: language.text("Beide NUPs bleiben unverändert. Die Kopie wird vollständig geprüft.")) {
                            store.saveRepairedCopy(report, to: url)
                        }
                    }.buttonStyle(.borderedProminent)
                }
            }
            if let plan = store.sourceRepair, plan.reportID == report.id {
                Text(plan.donorURL.path).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary).help(plan.donorURL.path).textSelection(.enabled)
                Label(language.text("\(String(plan.matched)) von \(String(plan.total)) Ersatzdateien geprüft und passend."),
                      systemImage: plan.complete ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(plan.complete ? Color.green : .orange)
                if !plan.complete {
                    Text(language.text("Für eine vollständige Kopie müssen alle Dateifehler abgedeckt sein. Wähle eine andere Quelle."))
                }
            } else {
                Text(language.text("Die App vergleicht Titel-ID, Paketart, Version, Pfad, Größe und SHA-256 für alle beschädigten Dateien."))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
        .padding(12).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        .disabled(store.busy || store.hasPendingEdits)
    }
}
