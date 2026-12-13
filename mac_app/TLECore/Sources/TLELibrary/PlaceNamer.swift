// Background reverse geocoding of places.
// macOS 26+: MapKit's MKReverseGeocodingRequest. Older macOS: CLGeocoder.

import CoreLocation
import Foundation
import MapKit
import TLEExtraction
import TLEModels
import TLEStore

public final class PlaceNamer: Sendable {
    public let store: LibraryStore
    private let requestsPerMinute: Int
    typealias GeocodeFn = @Sendable (_ latitude: Double, _ longitude: Double) async throws -> Geocoded
    private let geocodeFn: GeocodeFn

    /// - Parameter requestsPerMinute: geocoder rate limit (Apple allows roughly 50/min).
    public convenience init(store: LibraryStore, requestsPerMinute: Int = 40) {
        self.init(store: store, requestsPerMinute: requestsPerMinute, geocodeFn: { lat, lon in
            try await Self.geocode(latitude: lat, longitude: lon)
        })
    }

    init(store: LibraryStore, requestsPerMinute: Int = 40, geocodeFn: @escaping GeocodeFn) {
        self.store = store
        self.requestsPerMinute = max(1, requestsPerMinute)
        self.geocodeFn = geocodeFn
    }

    struct Geocoded: Sendable {
        var name: String?
        var country: String?
    }

    enum GeocodeFailure: Error {
        case noResult          // the geocoder has nothing here: do not retry
        case transient         // throttled or offline: back off and retry
    }

    /// Names every place that has no name yet (never overwrites manual names). Calls `progress`
    /// with (named so far, total to name). Returns the number of places named. Stops promptly
    /// when the surrounding task is cancelled.
    public func nameUnnamedPlaces(progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async -> Int {
        guard let unnamed = try? store.unnamedPlaces(), !unnamed.isEmpty else { return 0 }
        let total = unnamed.count

        // Names already known for a cluster (any month), so those places need no request.
        var known: [String: (geo: Geocoded, coord: Coordinate)] = [:]
        if let all = try? store.makeQueries().allPlaces() {
            for p in all {
                if let name = p.name, !name.isEmpty, known[p.clusterID] == nil || p.nameIsManual {
                    known[p.clusterID] = (Geocoded(name: name, country: p.country),
                                          Coordinate(latitude: p.latitude, longitude: p.longitude))
                }
            }
        }

        let interval = 60.0 / Double(requestsPerMinute)
        var lastRequest: ContinuousClock.Instant?
        var failed = Set<String>()
        var named = 0
        progress(0, total)

        for place in unnamed {
            if Task.isCancelled { break }
            if failed.contains(place.clusterID) { continue }

            let here = Coordinate(latitude: place.latitude, longitude: place.longitude)
            var result: Geocoded?
            if let entry = known[place.clusterID], Haversine.distanceKm(entry.coord, here) <= 15.0 {
                result = entry.geo
            }
            if result == nil {
                result = await geocodeWithRetry(latitude: place.latitude, longitude: place.longitude,
                                                interval: interval, lastRequest: &lastRequest)
                if Task.isCancelled { break }
                guard let r = result, r.name != nil else { failed.insert(place.clusterID); continue }
                known[place.clusterID] = (r, here)
            }
            guard let r = result, let name = r.name else { continue }
            // Match by stable (cluster_id, month) + coordinate rather than integer `id`, because
            // a concurrent `replacePlaces` deletes and reassigns all row IDs.
            if (try? store.setPlaceName(clusterID: place.clusterID, month: place.month, near: here,
                                        name: name, country: r.country)) == true {
                named += 1
                progress(named, total)
            }
        }
        return named
    }

    // MARK: Rate limiting and retries

    private func geocodeWithRetry(latitude: Double, longitude: Double, interval: Double,
                                  lastRequest: inout ContinuousClock.Instant?) async -> Geocoded? {
        let backoffs: [Double] = [10, 30, 90]
        var attempt = 0
        while true {
            // Keep at least `interval` seconds between request starts.
            if let last = lastRequest {
                let wait = interval - (ContinuousClock.now - last).seconds
                if wait > 0 { guard await sleep(wait) else { return nil } }
            }
            if Task.isCancelled { return nil }
            lastRequest = .now
            do {
                return try await geocodeFn(latitude, longitude)
            } catch GeocodeFailure.noResult {
                return nil
            } catch is CancellationError {
                return nil
            } catch {
                if Task.isCancelled || attempt >= backoffs.count { return nil }
                guard await sleep(backoffs[attempt]) else { return nil }
                attempt += 1
            }
        }
    }

    /// Returns false when cancelled.
    private func sleep(_ seconds: Double) async -> Bool {
        do { try await Task.sleep(for: .seconds(seconds)); return true } catch { return false }
    }

    // MARK: Geocoder access

    static func geocode(latitude: Double, longitude: Double) async throws -> Geocoded {
        let location = CLLocation(latitude: latitude, longitude: longitude)
        if #available(macOS 26, *) {
            return try await geocodeWithMapKit(location)
        } else {
            return try await geocodeWithCoreLocation(location)
        }
    }

    @available(macOS 26, *)
    private static func geocodeWithMapKit(_ location: CLLocation) async throws -> Geocoded {
        guard let request = MKReverseGeocodingRequest(location: location) else { throw GeocodeFailure.noResult }
        // MKReverseGeocodingRequest.cancel() suppresses the completion handler, so resume with
        // CancellationError immediately on cancel via OnceContinuation.
        let cancelState = CancelState { request.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Geocoded, Error>) in
                let once = OnceContinuation(cont)
                guard cancelState.arm(onCancel: { once.resume(with: .failure(CancellationError())) }) else { return }
                request.getMapItems { items, error in
                    if let error {
                        once.resume(with: .failure(classify(error)))
                        return
                    }
                    guard let item = items?.first, let reps = item.addressRepresentations else {
                        once.resume(with: .failure(GeocodeFailure.noResult))
                        return
                    }
                    var name = reps.cityName
                    if name == nil || name?.isEmpty == true {
                        // "Cupertino, CA": the first part is the nearest named region.
                        name = reps.cityWithContext?.split(separator: ",").first
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                    }
                    if name?.isEmpty == true { name = nil }
                    once.resume(with: .success(Geocoded(name: name, country: reps.regionName)))
                }
            }
        } onCancel: {
            cancelState.cancel()
        }
    }

    private static func geocodeWithCoreLocation(_ location: CLLocation) async throws -> Geocoded {
        let geocoder = CLGeocoder()
        let cancelState = CancelState { geocoder.cancelGeocode() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Geocoded, Error>) in
                let once = OnceContinuation(cont)
                guard cancelState.arm(onCancel: { once.resume(with: .failure(CancellationError())) }) else { return }
                geocoder.reverseGeocodeLocation(location) { marks, error in
                    if let error {
                        once.resume(with: .failure(classify(error)))
                        return
                    }
                    guard let mark = marks?.first else {
                        once.resume(with: .failure(GeocodeFailure.noResult))
                        return
                    }
                    let name = [mark.locality, mark.subAdministrativeArea, mark.administrativeArea]
                        .compactMap { $0 }.first { !$0.isEmpty }
                    once.resume(with: .success(Geocoded(name: name, country: mark.country)))
                }
            }
        } onCancel: {
            cancelState.cancel()
        }
    }

    /// Maps framework errors to "nothing here" (skip) or "try again later" (back off).
    private static func classify(_ error: Error) -> Error {
        let ns = error as NSError
        if ns.domain == kCLErrorDomain {
            switch CLError.Code(rawValue: ns.code) {
            case .geocodeFoundNoResult, .geocodeFoundPartialResult: return GeocodeFailure.noResult
            case .geocodeCanceled: return CancellationError()
            default: return GeocodeFailure.transient
            }
        }
        if ns.domain == MKError.errorDomain, MKError.Code(rawValue: UInt(ns.code)) == .placemarkNotFound {
            return GeocodeFailure.noResult
        }
        if ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError { return CancellationError() }
        return GeocodeFailure.transient
    }
}

/// Ensures a CheckedContinuation is resumed exactly once even when cancellation races with a callback.
private final class OnceContinuation<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Error>?

    init(_ cont: CheckedContinuation<T, Error>) { self.cont = cont }

    func resume(with result: Result<T, Error>) {
        lock.lock()
        let c = cont
        cont = nil
        lock.unlock()
        c?.resume(with: result)
    }
}

/// Coordinates Task cancellation with framework cancel calls and continuation resumption.
private final class CancelState: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private let cancelAction: () -> Void
    private var resumeCancel: (() -> Void)?

    init(_ cancelAction: @escaping () -> Void) { self.cancelAction = cancelAction }

    func arm(onCancel: @escaping () -> Void) -> Bool {
        lock.lock()
        let alreadyCancelled = cancelled
        if !alreadyCancelled { resumeCancel = onCancel }
        lock.unlock()
        if alreadyCancelled { onCancel() }
        return !alreadyCancelled
    }

    func cancel() {
        lock.lock()
        let first = !cancelled
        cancelled = true
        let resume = resumeCancel
        resumeCancel = nil
        lock.unlock()
        if first {
            cancelAction()
            resume?()
        }
    }
}

private extension Duration {
    var seconds: Double {
        let c = components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
}
