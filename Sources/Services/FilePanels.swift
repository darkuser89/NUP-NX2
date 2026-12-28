import AppKit
import UniformTypeIdentifiers

@MainActor
enum FilePanels {
    static func archive(forDiagnosis: Bool = false) -> URL? {
        let panel = NSOpenPanel()
        panel.title = L10n.text("NUP-Container öffnen")
        if !forDiagnosis {
            panel.message = L10n.text("Beim Öffnen korrigiert NUP Studio die Sortierung und UUID bei Bedarf direkt in der Datei. Für eine Prüfung ohne Änderungen wähle „Diagnose / Reparatur“.")
        }
        panel.prompt = L10n.text("Öffnen")
        panel.allowedContentTypes = [UTType(filenameExtension: "nup") ?? .data]
        return panel.runModal() == .OK ? panel.url : nil
    }
    static func repairSource() -> URL? {
        let panel = NSOpenPanel()
        panel.title = L10n.text("Zweite NUP wählen …")
        panel.message = L10n.text("Wähle eine intakte NUP mit den passenden Dateien. Beide NUPs bleiben unverändert.")
        panel.prompt = L10n.text("Prüfen")
        panel.allowedContentTypes = [UTType(filenameExtension: "nup") ?? .data]
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func folder(title: String) async -> URL? {
        let panel = NSOpenPanel()
        panel.title = title; panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.prompt = L10n.text("Auswählen …")
        panel.canCreateDirectories = true
        return await withCheckedContinuation { continuation in
            panel.begin { response in continuation.resume(returning: response == .OK ? panel.url : nil) }
        }
    }
    static func image() -> URL? {
        let panel = NSOpenPanel()
        panel.title = L10n.text("Paket-Icon auswählen")
        panel.prompt = L10n.text("Auswählen …")
        panel.allowedContentTypes = [.png, .jpeg] + [UTType(filenameExtension: "dat")].compactMap { $0 }
        return panel.runModal() == .OK ? panel.url : nil
    }
    static func applicationControl() -> URL? {
        let panel = NSOpenPanel()
        panel.title = L10n.text("NACP-Datei auswählen")
        panel.prompt = L10n.text("Auswählen …")
        panel.allowedContentTypes = [UTType(filenameExtension: "nacp") ?? .data]
        return panel.runModal() == .OK ? panel.url : nil
    }
    static func filesToAdd(target: String) -> [URL] {
        let panel = NSOpenPanel()
        panel.title = L10n.text("Dateien zur NUP hinzufügen")
        panel.prompt = L10n.text("Dateien hinzufügen …")
        panel.message = L10n.text("Ziel im ausgewählten Paket: \(String(describing: target))")
        panel.canChooseFiles = true; panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        return panel.runModal() == .OK ? panel.urls : []
    }
    static func save(name: String, title: String, folder: Bool = false, detail: String? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.title = title; panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        if !folder { panel.allowedContentTypes = [UTType(filenameExtension: "nup") ?? .data] }
        let hint = folder ? L10n.text("Ein neuer Unterordner wird erstellt. Vorhandene Ordner werden nicht ersetzt.") : L10n.text("Bitte einen neuen Dateinamen wählen. Vorhandene Dateien werden nicht ersetzt.")
        panel.message = [detail, hint].compactMap { $0 }.joined(separator: "\n")
        return panel.runModal() == .OK ? panel.url : nil
    }
}
