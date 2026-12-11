import Foundation

extension WorkspaceStore {
    func showConversion() {
        guard !busy, archive != nil, repairReport == nil, libraryCoverDraft == nil else { return }
        conversionError = nil; showingConversion = true
    }

    func convert(options: ArchiveConversionOptions, destination: URL? = nil) {
        guard !busy, let source = archive else { return }
        guard !hasPendingEdits else {
            conversionError = L10n.text("Vor der Konvertierung Änderungen übernehmen oder verwerfen.")
            return
        }
        guard let target = destination ?? FilePanels.save(
            name: source.url.deletingPathExtension().lastPathComponent + "-" + options.codec.shortName + ".nup",
            title: L10n.text("Konvertierte NUP speichern")) else { return }
        conversionError = nil
        perform(.localized("NUP-Kompression konvertieren"), reportFailure: { [weak self] in self?.conversionError = $0 }) { context in
            let result = try source.converted(to: target, options: options, context: context)
            let old = ByteCountFormatter.string(fromByteCount: Int64(clamping: source.fileSize), countStyle: .file)
            let new = ByteCountFormatter.string(fromByteCount: Int64(clamping: result.fileSize), countStyle: .file)
            let message: AppMessage
            if result.fileSize < source.fileSize {
                let saved = ByteCountFormatter.string(fromByteCount: Int64(clamping: source.fileSize - result.fileSize), countStyle: .file)
                message = .localized("Konvertiert: \(old) → \(new) · \(saved) gespart · SHA-256 geprüft.")
            } else {
                message = .localized("Konvertiert: \(old) → \(new) · Keine Platzersparnis · SHA-256 geprüft.")
            }
            return JobResult(message: message, archive: result, reveal: result.url, converted: true)
        }
    }
}
