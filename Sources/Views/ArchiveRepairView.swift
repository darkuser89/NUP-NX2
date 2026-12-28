import SwiftUI

struct ArchiveRepairView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: WorkspaceStore
    let report: ArchiveRepairReport
    @State private var selection: Set<ArchiveRepairTarget>
    @State private var validatedSelection: Set<ArchiveRepairTarget>?
    @State private var selectionError: String?

    init(store: WorkspaceStore, report: ArchiveRepairReport) {
        self.store = store; self.report = report
        _selection = State(initialValue: report.repairTargets)
    }

    private var repairTitle: String {
        if !report.metadataRepairs.isEmpty { return language.text("Metadaten reparieren") }
        if report.repairsOrder { return language.text("Sortierung reparieren") }
        if report.layoutPlan != nil { return language.text("Containeraufbau reparieren") }
        if report.uuidOnly { return language.text("UUID reparieren") }
        return language.text("NUP prüfen und reparieren")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WorkspaceHeading(title: repairTitle, symbol: "checkmark.shield",
                             subtitle: report.url.path)
                .help(report.url.path)
            Divider()
            if report.deepInspection, let check = report.fileCheck, check.failed > 0 {
                ArchiveSourceRepairView(store: store, report: report)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if report.fileCheck != nil || report.source != nil {
                        summary
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
                    }
                    if report.source?.revision.hasNoWriteBits == true {
                        Label(language.text("Dateirechte stehen auf „Nur Lesen“. Zum Ändern im Finder die Schreibrechte prüfen und die NUP erneut öffnen."), systemImage: "lock")
                            .font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                    }
                    if report.repairsOrder, let plan = report.layoutPlan, let source = report.source {
                        VStack(alignment: .leading, spacing: 8) {
                            LabeledContent(language.text("Betroffene Verzeichnisse"), value: String(source.orderRepairs.count))
                            if report.uuidChanged, let corrected = try? plan.header.bytes(80, 16) {
                                LabeledContent(language.text("Gespeicherte UUID"), value: source.uuid.hex)
                                LabeledContent(language.text("Berechnete UUID"), value: corrected.hex)
                            }
                            LabeledContent(language.text("Temporäres Rücknahmeprotokoll"), value: ByteCountFormatter.string(fromByteCount: Int64(208 + plan.prefixSize + UInt64(plan.toc.count)), countStyle: .file))
                        }.font(.callout)
                    } else if let plan = report.layoutPlan, let source = report.source {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(language.text("Containeraufbau korrigieren")).font(.headline)
                            Text(language.text("Das Inhaltsverzeichnis wird an den Dateianfang gesetzt. Größenangaben und Datenverweise werden korrigiert; vorhandene Inhalte bleiben erhalten."))
                            LabeledContent(language.text("Zu verschiebende Daten"), value: ByteCountFormatter.string(fromByteCount: Int64(clamping: plan.moves.reduce(UInt64(0)) { $0 + $1.source.count }), countStyle: .file))
                            let finalSize = (try? plan.header.uint(64, 8)) ?? source.fileSize
                            LabeledContent(language.text("Zusätzlicher Platz für Daten"), value: ByteCountFormatter.string(fromByteCount: Int64(clamping: max(source.fileSize, finalSize) - source.fileSize), countStyle: .file))
                            LabeledContent(language.text("Temporäres Rücknahmeprotokoll"), value: ByteCountFormatter.string(fromByteCount: Int64(clamping: 208 + plan.prefixSize + UInt64(source.toc.count + plan.toc.count)), countStyle: .file))
                        }.font(.callout)
                    }
                    if let check = report.fileCheck, check.failed > 0 {
                        ArchiveFileFailuresView(store: store, report: report, check: check)
                        Divider()
                    }
                    if let error = report.originalError, !report.blockers.contains(error) {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    ForEach(report.romfs) { finding in
                        VStack(alignment: .leading, spacing: 8) {
                            repairToggle(language.text("Paket \(String(describing: finding.package + 1)) · /romfs wieder verbinden"), target: .romfs(finding.id))
                            field(language.text("Direkte Einträge"), before: "0", after: String(finding.count))
                            Text(language.text("Vorhandene Kindknotenplätze \(String(describing: finding.first))–\(String(describing: finding.first + finding.count - 1)) sind eindeutig diesem leeren RomFS zugeordnet. TOC-SHA-256 und vollständiger Dateibaum wurden geprüft."))
                                .font(.callout).foregroundStyle(.secondary)
                            Text(finding.names.joined(separator: ", ") + (finding.count > finding.names.count ? language.text(", …") : ""))
                                .font(.caption.monospaced()).textSelection(.enabled)
                            Text(language.text("Nur die Eintragszahl wird korrigiert; Dateien und Unterordner werden wieder erreichbar."))
                                .font(.callout).foregroundStyle(.secondary)
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    }
                    ForEach(report.packages) { finding in
                        VStack(alignment: .leading, spacing: 8) {
                            if let fields = report.metadataRepairs[finding.id] {
                                metadataPreview(finding, fields: fields)
                            } else if finding.changed { repairToggle(language.text("Paket \(String(describing: finding.id + 1)) · Paketangaben korrigieren"), target: .package(finding.id)) }
                            else { Text(language.text("Paket \(String(describing: finding.id + 1)) · Keine Änderung")).font(.headline) }
                            field(language.text("Titel-ID"), before: finding.before.title, after: finding.proposed.title)
                            field(language.text("Paketart"), before: finding.before.kindName(in: language),
                                  after: finding.proposed.kindName(in: language))
                            field(language.text("Interne NCM-Version"), before: finding.before.versionText, after: finding.proposed.versionText)
                            field(language.text("Standalone-Update"), before: finding.before.flags & 1 == 0 ? language.text("Nein") : language.text("Ja"),
                                  after: finding.proposed.flags & 1 == 0 ? language.text("Nein") : language.text("Ja"))
                            ForEach(finding.evidence, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    }
                    if report.repairTargets.contains(.uuid), let source = report.source {
                        VStack(alignment: .leading, spacing: 8) {
                            if report.uuidOnly { Text(language.text("Abweichende Container-UUID korrigieren")).font(.headline) }
                            else { repairToggle(language.text("Abweichende Container-UUID korrigieren"), target: .uuid) }
                            LabeledContent(language.text("Gespeicherte UUID"), value: source.uuid.hex)
                            if let proposed = report.proposed, let uuid = try? proposed.header.bytes(80, 16) {
                                LabeledContent(language.text("Berechnete UUID"), value: uuid.hex)
                            }
                            Text(language.text("Die berechnete UUID ergibt sich aus den vorhandenen Paketangaben."))
                                .font(.callout).foregroundStyle(.secondary)
                        }.font(.callout.monospaced()).textSelection(.enabled)
                    }
                    if report.layoutPlan == nil && !report.uuidOnly && !report.repairTargets.isEmpty {
                        if report.metadataRepairs.isEmpty {
                            Text(language.text("Zugehörige Prüfsummen und die UUID werden passend zur Auswahl aktualisiert. Abhängige Strukturfehler müssen gemeinsam ausgewählt werden."))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        HStack {
                            Button(language.text("Alle Korrekturen auswählen")) { selection = report.repairTargets }
                            Button(language.text("Keine Korrektur auswählen")) { selection.removeAll() }
                        }.disabled(store.busy || !report.canRepair)
                    }
                    ForEach(report.warnings, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                    ForEach(report.blockers, id: \.self) { Label($0, systemImage: "exclamationmark.octagon").foregroundStyle(.primary).textSelection(.enabled) }
                    if report.blockers.isEmpty && !report.canRepair && (report.fileCheck?.failed ?? 0) == 0 {
                        Label(language.text("Keine sicher korrigierbaren Abweichungen gefunden."), systemImage: "checkmark.circle")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 195, idealHeight: 330, maxHeight: 365)
            Divider()
            Text((report.fileCheck?.failed ?? 0) > 0
                 ? language.text("Die Kopie übernimmt Metadaten und intakte Dateien der geprüften NUP. Beide Eingaben bleiben unverändert. Separate Strukturkorrekturen betreffen das Original.")
                 : report.repairsOrder
                 ? language.text("Die App sortiert die Einträge nach UTF-8 und korrigiert bei Bedarf die UUID. Ein Rücknahmeprotokoll schützt den Vorgang. Metadaten und Spieldaten bleiben unverändert.")
                 : report.layoutPlan != nil
                 ? language.text("„Containeraufbau reparieren“ aktualisiert diese NUP direkt, ohne erneute Kompression. Betroffene Datenblöcke werden kopiert und zurückgeprüft. Ein Rücknahmeprotokoll schützt den Vorgang. Nach erfolgreicher Reparatur ist der Container bearbeitbar.")
                 : report.uuidOnly
                 ? language.text("„UUID reparieren“ speichert nur die berechnete UUID direkt in dieser NUP. Paketangaben, Metadaten und Spieldaten bleiben unverändert. Ein Rücknahmeprotokoll schützt den Vorgang.")
                 : language.text("Die Prüfung verändert nichts und liest den gespeicherten Stand. „Auswahl reparieren“ schreibt nur ausgewählte, belegte Korrekturen direkt in dieselbe NUP; kein erneutes Packen. Defekte Dateiinhalte und ihre Hashes werden nicht umgeschrieben. Ein Rücknahmeprotokoll schützt die Reparatur."))
                .font(.callout).foregroundStyle(.secondary)
            if store.hasPendingEdits { Text(language.text("Dein Entwurf bleibt erhalten. Vor einer Reparatur Änderungen erst übernehmen oder verwerfen und erneut prüfen.")).font(.callout).foregroundStyle(.orange) }
            if let selectionError { Text(selectionError).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            if let error = store.repairError { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if store.busy {
                    WorkspaceProgress(store: store)
                    Spacer()
                    Button(language.text("Abbrechen"), action: store.cancel)
                } else {
                    Button(language.text("Schließen")) { store.repairReport = nil; store.repairError = nil }.keyboardShortcut(.cancelAction)
                    Button(report.deepInspection ? language.text("Erneut vollständig prüfen") : language.text("Vollständig prüfen")) { store.inspect(report.url, deep: true) }
                    Spacer()
                    if store.isProtected(report.url) {
                        Label(language.text("Nur lesen"), systemImage: "lock.fill").foregroundStyle(.secondary)
                    }
                    if report.canRepair || (report.fileCheck?.failed ?? 0) == 0 {
                        Button(report.layoutPlan != nil || report.uuidOnly ? repairTitle : language.text("Auswahl reparieren (\(String(describing: selection.count)))")) { store.repair(report, selection: selection) }
                            .buttonStyle(.borderedProminent)
                            .disabled(store.isProtected(report.url) || !report.canRepair || selection.isEmpty || validatedSelection != selection || store.hasPendingEdits)
                    }
                }
            }
        }.padding(24).frame(width: 810).interactiveDismissDisabled(store.busy)
            .task(id: selection) {
                validatedSelection = nil; selectionError = nil
                guard report.canRepair, !selection.isEmpty else { return }
                let selected = selection, snapshot = report
                do {
                    try await Task.detached(priority: .userInitiated) {
                        if snapshot.metadataRepairs.isEmpty { _ = try snapshot.selectedLayout(selected) }
                        else { _ = try snapshot.selectedMetadata(selected) }
                    }.value
                    guard !Task.isCancelled else { return }
                    validatedSelection = selected
                } catch {
                    guard !Task.isCancelled else { return }
                    selectionError = error.localizedDescription
                }
            }
    }

    @ViewBuilder private var summary: some View {
        if let check = report.fileCheck {
            Label(language.text("\(String(describing: check.checked)) von \(String(describing: report.source?.files.count ?? 0)) Dateien geprüft · \(String(describing: check.failed)) Dateifehler"),
                  systemImage: check.failed == 0 ? "checkmark.circle" : "exclamationmark.triangle")
                .font(.headline).foregroundStyle(check.failed == 0 ? Color.green : Color.orange)
        } else if report.source != nil {
            Text(report.layoutPlan != nil || report.uuidOnly
                 ? language.text("Containerstruktur und UUID geprüft. Dateiinhalte wurden dabei nicht vollständig geprüft.")
                 : (report.deepInspection ? language.text("Dateiinhalte konnten wegen der Strukturfehler nicht geprüft werden.") : language.text("Struktur und Paketbelege geprüft. Noch keine vollständige Prüfung der Dateiinhalte.")))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func metadataPreview(_ finding: ArchivePackageFinding, fields: [UInt16: Data]) -> some View {
        let legacy = report.source.map { ArchiveMetadataEvidence.isCandidate($0.packages[finding.id]) } ?? false
        repairToggle(legacy
            ? language.text("Paket \(String(describing: finding.id + 1)) · Metadaten richtig zuordnen")
            : language.text("Paket \(String(describing: finding.id + 1)) · Anwendungsdaten aktualisieren"),
            target: .metadata(finding.id))
        if legacy {
            Text(language.text("Die Feldnummern weichen von der Spezifikation ab. Die Reparatur ordnet Anwendungsdaten, Cover und Sprachdaten richtig zu."))
                .font(.callout).foregroundStyle(.secondary)
        }
        if let source = report.source {
            ArchiveMetadataComparison(before: source.packages[finding.id].metadata, after: fields)
                .id(report.id)
        }
        if let changes = finding.applicationChanges {
            if changes.titlesAdded > 0 || changes.iconsChanged > 0 {
                Text(language.text("Neue Sprachtitel: \(String(changes.titlesAdded)) · Aktualisierte Sprach-Cover: \(String(changes.iconsChanged))"))
            }
            if changes.newCover != nil || changes.iconsChanged > 0 {
                Text(language.text("Die Original-Icons des Spiels ersetzen abweichende Cover auch bei gleicher oder geringerer Auflösung."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func repairToggle(_ title: String, target: ArchiveRepairTarget) -> some View {
        let automaticUUID = target == .uuid && selection.contains { if case .package = $0 { return true }; return false }
        return Toggle(title + (automaticUUID ? language.text(" (automatisch)") : ""), isOn: Binding(
            get: { automaticUUID || selection.contains(target) },
            set: { if $0 { selection.insert(target) } else { selection.remove(target) } }
        )).toggleStyle(.checkbox).font(.headline).disabled(store.busy || !report.canRepair || automaticUUID)
    }

    private func field(_ label: String, before: String, after: String) -> some View {
        HStack(alignment: .top) {
            Text(label).frame(width: 170, alignment: .leading)
            Text(before).monospaced().textSelection(.enabled)
            if before != after {
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Text(after).monospaced().foregroundStyle(.tint).textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }.font(.callout)
    }
}
