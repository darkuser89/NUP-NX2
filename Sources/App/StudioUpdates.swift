import SwiftUI

struct StudioRelease: Sendable, Equatable {
    let tag: String
    private let version: [Int]

    var page: URL {
        URL(string: "https://github.com/darkuser89/NUP-NX2/releases/tag/" + tag)!
    }

    init?(_ tag: String) {
        let digits = tag.hasPrefix("v") ? tag.dropFirst() : tag[...]
        let parts = digits.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
              numbers.map(String.init).joined(separator: ".") == digits else { return nil }
        version = numbers
        self.tag = tag
    }

    func newer(than local: StudioRelease) -> Bool {
        local.version.lexicographicallyPrecedes(version)
    }

    static func decode(_ data: Data) throws -> StudioRelease {
        struct Response: Decodable {
            let tag_name: String
            let draft, prerelease: Bool
        }
        let reply = try JSONDecoder().decode(Response.self, from: data)
        guard !reply.draft, !reply.prerelease, let release = StudioRelease(reply.tag_name) else {
            throw URLError(.cannotParseResponse)
        }
        return release
    }

    static func latest() async throws -> StudioRelease {
        let url = URL(string: "https://api.github.com/repos/darkuser89/NUP-NX2/releases/latest")!
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("NUP-Studio-macOS", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200, response.url == url else {
            throw URLError(.badServerResponse)
        }
        return try decode(data)
    }
}

@MainActor
final class StudioUpdates: ObservableObject {
    enum State: Equatable { case idle, checking, current, available(StudioRelease), failed }
    @Published private(set) var state = State.idle
    @Published var showsBanner = false
    private let defaults: UserDefaults
    private let version: String
    private let fetch: @Sendable () async throws -> StudioRelease
    private var task: Task<Void, Never>?
    private var automaticRequest = false
    private static let lastCheck = "lastStudioReleaseCheck"

    init(defaults: UserDefaults = .standard,
         version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         fetch: @escaping @Sendable () async throws -> StudioRelease = { try await StudioRelease.latest() }) {
        self.defaults = defaults
        self.version = version
        self.fetch = fetch
    }

    // Run on activation, not on a timer. Rate-limit failures as well as
    // successes so that changing windows offline never causes a retry loop.
    func checkIfEnabled(now: Date = Date()) {
        guard defaults.bool(forKey: StudioPreferences.updates) else {
            if automaticRequest {
                task?.cancel()
                task = nil
                state = .idle
                showsBanner = false
                automaticRequest = false
            }
            return
        }
        if let last = defaults.object(forKey: Self.lastCheck) as? Date,
           (0..<86_400).contains(now.timeIntervalSince(last)) { return }
        check(automatic: true, now: now)
    }

    func checkNow() {
        check(automatic: false, now: Date())
    }

    private func check(automatic: Bool, now: Date) {
        guard task == nil else { return }
        guard let local = StudioRelease(version) else { state = .failed; return }
        automaticRequest = automatic
        defaults.set(now, forKey: Self.lastCheck)
        showsBanner = false
        state = .checking
        task = Task { [weak self, fetch] in
            do {
                try Task.checkCancellation()
                let release = try await fetch()
                guard let self, !Task.isCancelled else { return }
                if release.newer(than: local) {
                    self.state = .available(release)
                    self.showsBanner = automatic
                } else {
                    self.state = .current
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.state = .failed
            }
            self?.task = nil
        }
    }
}

struct StudioUpdateBanner: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var updates: StudioUpdates

    var body: some View {
        if updates.showsBanner, case let .available(release) = updates.state {
            HStack {
                Label(language.text("NUP Studio \(release.tag) ist verfügbar."), systemImage: "arrow.down.circle")
                Spacer()
                Link(language.text("Auf GitHub ansehen"), destination: release.page)
                Button {
                    updates.showsBanner = false
                } label: { Label(language.text("Schließen"), systemImage: "xmark").labelStyle(.iconOnly) }
                    .buttonStyle(.borderless)
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
            .background(.bar)
        }
    }
}
