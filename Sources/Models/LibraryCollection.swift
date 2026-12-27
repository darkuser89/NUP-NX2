import Foundation

/// Local, file-specific annotations. Identical titles on separate drives can
/// belong to different collections. No metadata is written back to a game.
struct LibraryCollection: Codable, Sendable, Equatable {
    private static let key = "libraryCollections.v1"
    private(set) var favorites = Set<String>()
    private(set) var categories = [String: Set<String>]()

    static func load(_ defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key),
              let value = try? PropertyListDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }

    func save(to defaults: UserDefaults) {
        if let data = try? PropertyListEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    var names: [String] { categories.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    func containsAll(_ urls: Set<URL>, in category: String? = nil) -> Bool {
        let members = category.flatMap { categories[$0] } ?? favorites
        return !urls.isEmpty && urls.allSatisfy { members.contains($0.path) }
    }

    mutating func toggle(_ urls: Set<URL>, in category: String? = nil) {
        guard !urls.isEmpty else { return }
        let paths = urls.map(\.path)
        let remove = containsAll(urls, in: category)
        if let category {
            guard categories[category] != nil else { return }
            if remove { categories[category]?.subtract(paths) }
            else { categories[category]?.formUnion(paths) }
        } else if remove { favorites.subtract(paths) }
        else { favorites.formUnion(paths) }
    }

    func validName(_ name: String) -> String? {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 64, value.rangeOfCharacter(from: .controlCharacters) == nil,
              !categories.keys.contains(where: { $0.localizedCaseInsensitiveCompare(value) == .orderedSame }) else { return nil }
        return value
    }

    mutating func add(_ name: String, selecting urls: Set<URL>) {
        if let value = validName(name) { categories[value] = Set(urls.map(\.path)) }
    }

    mutating func remove(_ name: String) { categories.removeValue(forKey: name) }

    mutating func move(_ changes: [URL: URL]) {
        func moved(_ members: Set<String>) -> Set<String> {
            var new = members
            for (old, target) in changes where members.contains(old.path) {
                new.remove(old.path)
                new.insert(target.path)
            }
            return new
        }
        favorites = moved(favorites)
        categories = categories.mapValues(moved)
    }
}
