import SwiftUI

struct ArchiveEditBar: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.studioWindowGlass) private var glass
    @ObservedObject var store: WorkspaceStore
    @State private var confirmDiscard = false
    var body: some View {
        if let draft = store.editDraft, draft.hasChanges {
            let error = draft.validationError
            let message = error ?? draft.summary.text(in: language)
            HStack(spacing: 12) {
                Image(systemName: error == nil ? "pencil.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title3).foregroundStyle(error == nil ? Color.studioAccent : Color.orange)
                VStack(alignment: .leading, spacing: 3) {
                    if store.section != .archive {
                        Text(draft.archive.url.lastPathComponent).font(.callout.bold()).lineLimit(1).truncationMode(.middle)
                    }
                    // Bound wrapping when the split view measures its minimum column width.
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        .help(message)
                }
                Spacer(minLength: 12)
                Button(language.text("Speichern unter …"), action: store.saveDraftAs)
                    .help(language.text("Erstellt eine vollständige neue NUP einschließlich der Spieldaten. Übernehmen bearbeitet die Originaldatei direkt.")).disabled(store.busy || error != nil)
                Button(language.text("Verwerfen"), role: .destructive) { confirmDiscard = true }.disabled(store.busy)
                Button(language.text("Übernehmen")) { store.applyEdits() }.buttonStyle(.borderedProminent).disabled(!store.canApplyEdits)
            }.padding(.horizontal, glass ? 10 : 20).padding(.vertical, 11)
                .background(.tint.opacity(glass ? 0 : 0.08))
                .confirmationDialog(language.text("Vorgemerkte Änderungen verwerfen?"), isPresented: $confirmDiscard) {
                    Button(language.text("Verwerfen"), role: .destructive, action: store.discardEdits)
                } message: { Text(language.text("Nur der ungespeicherte Entwurf wird zurückgesetzt. Die NUP bleibt unverändert.")) }
        }
    }
}
