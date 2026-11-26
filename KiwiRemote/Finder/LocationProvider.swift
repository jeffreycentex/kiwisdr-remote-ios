import CoreLocation
import Foundation
import KiwiRemoteCore

enum LocationError: Error, Equatable {
    case denied
    case busy
    case failed(String)

    var message: String {
        switch self {
        case .denied:
            return "Location access is off. Allow it in Settings > Privacy & Security > Location Services, or type a place or grid square."
        case .busy:
            return "Already finding your location."
        case .failed(let detail):
            return "Couldn't find your location: \(detail)"
        }
    }
}

/// One-shot "where am I" with when-in-use authorization.
///
/// Swift 6: the provider is main-actor isolated and creates its
/// `CLLocationManager` on the main thread, so delegate callbacks arrive on
/// the main thread. The delegate methods are `nonisolated` (the protocol is
/// not main-actor isolated); they copy plain Sendable values out of their
/// arguments and hop to the main actor with `Task { @MainActor in … }`.
@MainActor
final class LocationProvider: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var authorizationContinuation: CheckedContinuation<Void, Never>?
    private var locationContinuation: CheckedContinuation<GeoPoint, any Error>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    /// Asks for permission if needed, then returns the current location.
    /// Throws `LocationError`.
    func currentLocation() async throws -> GeoPoint {
        guard locationContinuation == nil, authorizationContinuation == nil else {
            throw LocationError.busy
        }
        if manager.authorizationStatus == .notDetermined {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                authorizationContinuation = continuation
                manager.requestWhenInUseAuthorization()
            }
        }
        switch manager.authorizationStatus {
        case .denied, .restricted, .notDetermined:
            throw LocationError.denied
        default:
            break
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<GeoPoint, any Error>) in
            locationContinuation = continuation
            manager.requestLocation()
        }
    }

    // MARK: Main-actor completion

    private func authorizationChanged(_ status: CLAuthorizationStatus) {
        guard status != .notDetermined, let continuation = authorizationContinuation else { return }
        authorizationContinuation = nil
        continuation.resume()
    }

    private func finish(_ result: Result<GeoPoint, LocationError>) {
        guard let continuation = locationContinuation else { return }
        locationContinuation = nil
        continuation.resume(with: result.mapError { $0 as any Error })
    }

    // MARK: CLLocationManagerDelegate (nonisolated)

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorizationChanged(status)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        let point = GeoPoint(latitude: last.coordinate.latitude, longitude: last.coordinate.longitude)
        Task { @MainActor in
            self.finish(.success(point))
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        let isDenied = (error as? CLError)?.code == .denied
        let detail = error.localizedDescription
        Task { @MainActor in
            self.finish(.failure(isDenied ? .denied : .failed(detail)))
        }
    }
}
