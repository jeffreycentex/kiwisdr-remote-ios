import Foundation
import KiwiRemoteCore
import Observation

/// Downloads and caches the public receiver list
/// (`http://rx.linkfanel.net/kiwisdr_com.js`, a volunteer-run mirror).
///
/// - The raw file is cached in Caches; its modification date is the fetch
///   date. `ReceiverListCachePolicy` decides when to download again (1 hour;
///   5 minutes for pull-to-refresh).
/// - File I/O and parsing run off the main actor (`Task.detached`).
@MainActor
@Observable
final class ReceiverListService {
    static let listURL = URL(string: "http://rx.linkfanel.net/kiwisdr_com.js")!

    private(set) var receivers: [PublicReceiver] = []
    /// "File generation timestamp" from the list header.
    private(set) var generatedAt: String?
    /// When the cached copy was downloaded.
    private(set) var lastFetched: Date?
    private(set) var isLoading = false
    private(set) var errorMessage: String?

    private let policy = ReceiverListCachePolicy()
    @ObservationIgnored private var didReadCache = false
    @ObservationIgnored private var cachedLocator: LocationProvider?
    @ObservationIgnored private var cachedPlaceSearch: PlaceSearch?

    /// Created on first use and kept, so a Finder view rebuild doesn't make a
    /// new CLLocationManager.
    var locator: LocationProvider {
        if let cachedLocator { return cachedLocator }
        let made = LocationProvider()
        cachedLocator = made
        return made
    }

    /// Created on first use and kept.
    var placeSearch: PlaceSearch {
        if let cachedPlaceSearch { return cachedPlaceSearch }
        let made = PlaceSearch()
        cachedPlaceSearch = made
        return made
    }

    /// Loads the cached list (once), then downloads a new copy if the cache
    /// policy allows. `force` is pull-to-refresh (still rate-limited).
    func load(force: Bool = false) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        if !didReadCache {
            didReadCache = true
            if let cached = await Self.readCache() {
                receivers = cached.list.receivers
                generatedAt = cached.list.generatedAt
                lastFetched = cached.fetchedAt
            }
        }

        guard policy.shouldRefresh(lastFetched: lastFetched, now: Date(), force: force) else { return }

        do {
            var request = URLRequest(url: Self.listURL)
            request.timeoutInterval = 30
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw ListLoadError.http(http.statusCode)
            }
            let text = String(decoding: data, as: UTF8.self)
            let list = try await Self.parse(text)
            receivers = list.receivers
            generatedAt = list.generatedAt
            lastFetched = Date()
            errorMessage = nil
            await Self.writeCache(text)
        } catch let error as ReceiverListError {
            errorMessage = switch error {
            case .noArray: "The receiver list has an unexpected format."
            case .malformed(let detail): "Couldn't read the receiver list (\(detail))."
            }
        } catch let error as ListLoadError {
            errorMessage = error.message
        } catch {
            errorMessage = receivers.isEmpty
                ? "Couldn't download the receiver list: \(error.localizedDescription)"
                : "Couldn't update the receiver list: \(error.localizedDescription)"
        }
    }

    // MARK: - Off-main helpers

    private struct ParsedList: Sendable {
        var receivers: [PublicReceiver]
        var generatedAt: String?
    }

    private struct CachedList: Sendable {
        var list: ParsedList
        var fetchedAt: Date
    }

    private enum ListLoadError: Error {
        case http(Int)
        var message: String {
            switch self {
            case .http(let code): return "The receiver list server answered HTTP \(code)."
            }
        }
    }

    private nonisolated static var cacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("kiwisdr_com.js", isDirectory: false)
    }

    private nonisolated static func parse(_ text: String) async throws -> ParsedList {
        try await Task.detached(priority: .userInitiated) {
            let result = try ReceiverListParser.parse(text)
            return ParsedList(receivers: result.receivers, generatedAt: result.generatedAt)
        }.value
    }

    private nonisolated static func readCache() async -> CachedList? {
        await Task.detached(priority: .userInitiated) { () -> CachedList? in
            guard let url = cacheURL,
                  let data = try? Data(contentsOf: url),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let modified = attributes[.modificationDate] as? Date else { return nil }
            let text = String(decoding: data, as: UTF8.self)
            guard let result = try? ReceiverListParser.parse(text) else { return nil }
            return CachedList(
                list: ParsedList(receivers: result.receivers, generatedAt: result.generatedAt),
                fetchedAt: modified
            )
        }.value
    }

    private nonisolated static func writeCache(_ text: String) async {
        await Task.detached(priority: .utility) {
            guard let url = cacheURL else { return }
            try? Data(text.utf8).write(to: url, options: .atomic)
        }.value
    }
}
