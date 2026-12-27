import SwiftUI

/// The editing, quit, close, help and cancel shortcuts remain native.
enum StudioCommand: String, CaseIterable {
    case open, folders, pack, save, saveAs, diagnose, verify, extract, convert
    case archive, library, create, search, refresh

    var initial: StudioKey {
        switch self {
        case .open: StudioKey("o")
        case .folders: StudioKey("o", .shift)
        case .pack: StudioKey("n")
        case .save: StudioKey("s")
        case .saveAs: StudioKey("s", .shift)
        case .diagnose: StudioKey("d", .shift)
        case .verify: StudioKey("r", .shift)
        case .extract: StudioKey("e", .shift)
        case .convert: StudioKey("k", .shift)
        case .archive: StudioKey("1")
        case .library: StudioKey("2")
        case .create: StudioKey("3")
        case .search: StudioKey("f")
        case .refresh: StudioKey("r")
        }
    }

    func title(_ language: AppLanguage) -> String {
        switch self {
        case .open: language.text("NUP öffnen …")
        case .folders: language.text("NUP-Ordner auswählen …")
        case .pack: language.text("Container erstellen …")
        case .save: language.text("Übernehmen")
        case .saveAs: language.text("Speichern unter …")
        case .diagnose: language.text("NUP diagnostizieren / reparieren …")
        case .verify: language.text("Vollständig prüfen")
        case .extract: language.text("Gesamte NUP entpacken …")
        case .convert: language.text("Kompression konvertieren …")
        case .archive: language.text("Container")
        case .library: language.text("Bibliothek")
        case .create: language.text("Erstellen")
        case .search: language.text("Suchen")
        case .refresh: language.text("Neu einlesen")
        }
    }
}

struct StudioKey: Codable, Hashable {
    enum Chord: String, Codable, CaseIterable {
        case command = "⌘", shift = "⇧⌘", option = "⌥⌘", both = "⌥⇧⌘"

        var flags: EventModifiers {
            switch self {
            case .command: .command
            case .shift: [.command, .shift]
            case .option: [.command, .option]
            case .both: [.command, .option, .shift]
            }
        }
    }

    static let keys = "abcdefghijklmnopqrstuvwxyz0123456789".map { String($0) }
    let key: String
    let chord: Chord

    init(_ key: String, _ chord: Chord = .command) {
        self.key = key
        self.chord = chord
    }

    var label: String { chord.rawValue + key.uppercased() }
    var shortcut: KeyboardShortcut { KeyboardShortcut(KeyEquivalent(Character(key)), modifiers: chord.flags) }

    var allowed: Bool {
        guard Self.keys.contains(key) else { return false }
        switch chord {
        case .command: return !"abceghijmptqvwxz0".contains(key)
        case .shift: return !"acghjmnpqtvwz345".contains(key)
        case .option: return !"cdfhmqtw".contains(key)
        case .both: return !"qvw".contains(key)
        }
    }
}

struct StudioShortcuts {
    static let key = "workspaceShortcutsV1"
    private var custom: [String: StudioKey] = [:]

    init(_ data: Data = Data()) {
        guard !data.isEmpty, let saved = try? PropertyListDecoder().decode([String: StudioKey].self, from: data) else { return }
        var seen = Set<StudioKey>()
        for command in StudioCommand.allCases {
            let value = saved[command.rawValue] ?? command.initial
            guard value.allowed, seen.insert(value).inserted else { return }
        }
        custom = saved
    }

    subscript(_ command: StudioCommand) -> StudioKey { custom[command.rawValue] ?? command.initial }

    func assigning(_ key: StudioKey, to command: StudioCommand) -> Data? {
        guard key.allowed, !StudioCommand.allCases.contains(where: { $0 != command && self[$0] == key }) else { return nil }
        var changed = custom
        changed[command.rawValue] = key == command.initial ? nil : key
        return try? PropertyListEncoder().encode(changed)
    }
}

struct ShortcutSettings: View {
    @Environment(\.appLanguage) private var language
    @AppStorage(StudioShortcuts.key) private var config = Data()
    @State private var editing = StudioCommand.open
    @State private var chord = StudioKey.Chord.command
    @State private var letter = "o"

    var body: some View {
        let shortcuts = StudioShortcuts(config)
        let newKey = StudioKey(letter, chord)
        let change = shortcuts.assigning(newKey, to: editing)
        Section(language.text("Tastaturkurzbefehle")) {
            Picker(language.text("Befehl"), selection: $editing) {
                ForEach(StudioCommand.allCases, id: \.self) { entry in
                    Text(entry.title(language) + "   " + shortcuts[entry].label).tag(entry)
                }
            }
            .onChange(of: editing, initial: true) { load(shortcuts[editing]) }
            HStack {
                Picker(language.text("Kombination"), selection: $chord) {
                    ForEach(StudioKey.Chord.allCases, id: \.self) { chord in
                        Text(verbatim: chord.rawValue).tag(chord)
                    }
                }.pickerStyle(.segmented)
                Picker(language.text("Taste"), selection: $letter) {
                    ForEach(StudioKey.keys, id: \.self) { key in
                        Text(verbatim: key.uppercased()).tag(key)
                    }
                }.labelsHidden().frame(width: 64)
                Button(language.text("Übernehmen")) {
                    if let change { config = change }
                }.disabled(change == nil || shortcuts[editing] == newKey)
            }
            if change == nil {
                Text(language.text("Dieser Kurzbefehl ist reserviert oder bereits belegt."))
                    .foregroundStyle(.orange).font(.callout)
            }
            Button(language.text("Alle Kurzbefehle zurücksetzen")) {
                config = Data()
                load(editing.initial)
            }.disabled(config.isEmpty)
            LabeledContent(language.text("Abbrechen"), value: "⌘.")
        }
    }

    private func load(_ value: StudioKey) {
        chord = value.chord
        letter = value.key
    }
}
