// Background reverse geocoding of places.
// macOS 26+: MapKit's MKReverseGeocodingRequest. Older macOS: CLGeocoder.

import CoreLocation
import Foundation
import MapKit
import TLEModels
import TLEStore

public final class PlaceNamer: Sendable {
    public let store: LibraryStore
    private let requestsPerMinute: Int

    /// - Parameter requestsPerMinute: geocoder rate limit (Apple allows roughly 50/min).
    public init(store: LibraryStore, requestsPerMinute: Int = 40) {
        self.store = store
        self.requestsPerMinute = max(1, requestsPerMinute)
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
        var known: [String: Geocoded] = [:]
        if let all = try? store.makeQueries().allPlaces() {
            for p in all {
                if let name = p.name, !name.isEmpty, known[p.clusterID] == nil || p.nameIsManual {
                    known[p.clusterID] = Geocoded(name: name, country: p.country)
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

            var result = known[place.clusterID]
            if result == nil {
                result = await geocodeWithRetry(latitude: place.latitude, longitude: place.longitude,
                                                interval: interval, lastRequest: &lastRequest)
                if Task.isCancelled { break }
                guard let r = result, r.name != nil else { failed.insert(place.clusterID); continue }
                known[place.clusterID] = r
            }
            guard let r = result, let name = r.name else { continue }
            if (try? store.setPlaceName(id: place.id, name: name, country: r.country)) == true {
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
                return try await Self.geocode(latitude: latitude, longitude: longitude)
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
        let box = CancelBox { request.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Geocoded, Error>) in
                request.getMapItems { items, error in
                    if let error {
                        cont.resume(throwing: classify(error))
                        return
                    }
                    guard let item = items?.first, let reps = item.addressRepresentations else {
                        cont.resume(throwing: GeocodeFailure.noResult)
                        return
                    }
                    var name = reps.cityName
                    if name == nil || name?.isEmpty == true {
                        // "Cupertino, CA": the first part is the nearest named region.
                        name = reps.cityWithContext?.split(separator: ",").first
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                    }
                    if name?.isEmpty == true { name = nil }
                    cont.resume(returning: Geocoded(name: name, country: reps.regionName))
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    private static func geocodeWithCoreLocation(_ location: CLLocation) async throws -> Geocoded {
        let geocoder = CLGeocoder()
        let box = CancelBox { geocoder.cancelGeocode() }
        return try await withTaskCancellationHandler {
            do {
                let marks = try await geocoder.reverseGeocodeLocation(location)
                guard let mark = marks.first else { throw GeocodeFailure.noResult }
                let name = [mark.locality, mark.subAdministrativeArea, mark.administrativeArea]
                    .compactMap { $0 }.first { !$0.isEmpty }
                return Geocoded(name: name, country: mark.country)
            } catch let error as GeocodeFailure {
                throw error
            } catch {
                throw classify(error)
            }
        } onCancel: {
            box.cancel()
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

/// Lets the cancellation handler reach a non-Sendable framework object (cancel is thread-safe).
private final class CancelBox: @unchecked Sendable {
    let cancel: () -> Void
    init(_ cancel: @escaping () -> Void) { self.cancel = cancel }
}

private extension Duration {
    var seconds: Double {
        let c = components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
}
