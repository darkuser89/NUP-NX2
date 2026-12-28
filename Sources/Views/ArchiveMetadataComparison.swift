import SwiftUI

/// Compare actual stored fields, including legacy assignments. Keep only
/// thumbnails and display strings in the UI once the comparison is built.
struct ArchiveMetadataDifference: Identifiable, Sendable {
    struct Value: Sendable {
        var text: String
        var thumbnail: Data?
    }

    let id: String
    let title: String
    let before: Value
    let after: Value

    static func rows(before: [UInt16: Data], after: [UInt16: Data], language: AppLanguage) throws -> [Self] {
        let labels: [UInt16: String] = [
            1: "NPDM", 2: "NACP", 3: language.text("Cover"), 4: language.text("Angezeigte Version"),
            5: language.text("Titel"), 6: language.text("Publisher"), 7: "Build-ID", 8: language.text("Quelle"),
            9: language.text("Sprachtitel"), 10: language.text("Sprach-Cover")
        ]
        func display(_ type: UInt16, _ bytes: Data?, raw: Bool = false) -> Value {
            guard let bytes, !bytes.isEmpty else { return Value(text: "—") }
            if !raw {
                if [3, 10].contains(type), let size = LibraryMetadataReader.imageSize(bytes),
                   let thumbnail = LibraryMetadataReader.makeThumbnail(bytes) {
                    return Value(text: size.label, thumbnail: thumbnail)
                }
                if [4, 5, 6, 8, 9].contains(type), let text = LibraryMetadataReader.readableText(bytes) {
                    return Value(text: text)
                }
            }
            return Value(text: ByteCountFormatter.string(fromByteCount: Int64(bytes.count), countStyle: .file)
                         + " · " + String(bytes.sha256.hex.prefix(10)))
        }
        var rows: [Self] = []
        for type in Set(before.keys).union(after.keys).sorted() where before[type] != after[type] {
            try Task.checkCancellation()
            let label = labels[type] ?? "TLV \(type)"
            if type == 9 || type == 10,
               let old = try? before[type].map(MetadataCodec.localized) ?? [:],
               let new = try? after[type].map(MetadataCodec.localized) ?? [:] {
                let start = rows.count
                for tag in Set(old.keys).union(new.keys).sorted() where old[tag] != new[tag] {
                    try Task.checkCancellation()
                    rows.append(Self(id: "\(type)-\(tag)", title: label + " · " + tag.uppercased(),
                                     before: display(type, old[tag]), after: display(type, new[tag])))
                }
                if rows.count > start { continue }
            }
            rows.append(Self(id: String(type), title: label,
                             before: display(type, before[type], raw: type >= 9),
                             after: display(type, after[type], raw: type >= 9)))
        }
        return rows
    }
}

struct ArchiveMetadataComparison: View {
    @Environment(\.appLanguage) private var language
    let before: [UInt16: Data]
    let after: [UInt16: Data]
    @State private var differences: [ArchiveMetadataDifference]?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let differences {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        Text(language.text("Vorher")).foregroundStyle(.secondary)
                        Text(language.text("Nachher")).foregroundStyle(.tint)
                    }.font(.callout.weight(.semibold))
                    ForEach(differences) { row in
                        GridRow {
                            Text(row.title).fontWeight(.medium).frame(width: 150, alignment: .leading)
                            value(row.before)
                            value(row.after)
                        }.accessibilityElement(children: .combine)
                    }
                }
                .textSelection(.enabled)
            } else { ProgressView().controlSize(.small) }
        }
        .task(id: language) {
            let old = before, new = after, locale = language
            let task = Task.detached(priority: .userInitiated) {
                try ArchiveMetadataDifference.rows(before: old, after: new, language: locale)
            }
            let loaded = try? await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            if !Task.isCancelled { differences = loaded }
        }
    }

    private func value(_ value: ArchiveMetadataDifference.Value) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let thumbnail = value.thumbnail, let image = NSImage(data: thumbnail) {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 6)).accessibilityHidden(true)
            }
            Text(value.text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BatchMetadataComparison: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    let item: LibraryMetadataBatch.Item
    let policy: LibraryMetadataBatch.Policy
    @State private var report: ArchiveRepairReport?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkspaceHeading(title: language.text("Reparaturvorschau"), symbol: "rectangle.split.2x1",
                             subtitle: item.id.path)
            Divider()
            if let report, let source = report.source {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(report.metadataRepairs.keys.sorted(), id: \.self) { index in
                            if let fields = report.metadataRepairs[index] {
                                Text(language.text("Paket \(String(index + 1))") + " · " + source.packages[index].titleIDString)
                                    .font(.headline)
                                ArchiveMetadataComparison(before: source.packages[index].metadata, after: fields)
                                Divider()
                            }
                        }
                    }
                }
            } else if let error {
                Label(error, systemImage: "exclamationmark.triangle").textSelection(.enabled)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Spacer(minLength: 0)
            Button(language.text("Schließen")) { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(22).frame(width: 630, height: 472)
        .task {
            let context = JobContext(), target = item, selection = policy
            do {
                let result = try await withTaskCancellationHandler {
                    try await Task.detached(priority: .userInitiated) {
                        try LibraryMetadataBatch.validatedReport(target, policy: selection, context: context)
                    }.value
                } onCancel: { context.cancel() }
                if !Task.isCancelled { report = result }
            } catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
    }
}
