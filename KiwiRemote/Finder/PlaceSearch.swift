import Foundation
import KiwiRemoteCore
import MapKit

/// A place found by name.
struct PlaceResult: Sendable, Equatable {
    var name: String
    var point: GeoPoint
}

enum PlaceSearchError: Error, Equatable {
    case notFound
    case failed(String)

    var message: String {
        switch self {
        case .notFound: return "No place found with that name."
        case .failed(let detail): return "Place search failed: \(detail)"
        }
    }
}

/// Place-name search with `MKLocalSearch`.
///
/// Swift 6: uses the completion-handler API and copies only Sendable values
/// (name, latitude, longitude) out of the response inside the handler, so no
/// MapKit object crosses an isolation boundary. The search object is kept
/// alive by `current` until it finishes.
@MainActor
final class PlaceSearch {
    private var current: MKLocalSearch?

    func find(_ text: String) async throws -> PlaceResult {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw PlaceSearchError.notFound }
        current?.cancel()

        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = [.address, .pointOfInterest]
        let search = MKLocalSearch(request: request)
        current = search
        defer {
            if current === search { current = nil }
        }

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PlaceResult, any Error>) in
            search.start { response, error in
                if let item = response?.mapItems.first {
                    let coordinate = item.placemark.coordinate
                    let result = PlaceResult(
                        name: item.name ?? query,
                        point: GeoPoint(latitude: coordinate.latitude, longitude: coordinate.longitude)
                    )
                    continuation.resume(returning: result)
                } else if let error {
                    let mkCode = (error as? MKError)?.code
                    if mkCode == .placemarkNotFound {
                        continuation.resume(throwing: PlaceSearchError.notFound)
                    } else {
                        continuation.resume(throwing: PlaceSearchError.failed(error.localizedDescription))
                    }
                } else {
                    continuation.resume(throwing: PlaceSearchError.notFound)
                }
            }
        }
    }
}
