import Foundation
import TLEModels
@testable import TLEExtraction

final class TempDir: @unchecked Sendable {
    let url: URL
    init() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        url = base.appendingPathComponent("tle-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    var path: String { url.path }
    @discardableResult
    func touch(_ rel: String, bytes: Int = 4) throws -> String {
        let f = url.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: f)
        return f.path
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

/// Fake reader: canned metadata by path, counts calls and tracks max in-flight.
final class FakeReader: MetadataReader, @unchecked Sendable {
    private let lock = NSLock()
    private var canned: [String: ExtractedMetadata]
    private var _calls = 0
    private var inFlight = 0
    private var _maxInFlight = 0
    let delayMs: UInt64
    init(canned: [String: ExtractedMetadata] = [:], delayMs: UInt64 = 0) {
        self.canned = canned; self.delayMs = delayMs
    }
    private func begin(_ path: String) -> ExtractedMetadata {
        lock.withLock {
            _calls += 1; inFlight += 1; _maxInFlight = max(_maxInFlight, inFlight)
            return canned[path] ?? .empty
        }
    }
    private func end() { lock.withLock { inFlight -= 1 } }
    func read(_ file: MediaFile) async -> ExtractedMetadata {
        let m = begin(file.path)
        if delayMs > 0 { try? await Task.sleep(nanoseconds: delayMs * 1_000_000) }
        end()
        return m
    }
    var callCount: Int { lock.withLock { _calls } }
    var maxInFlight: Int { lock.withLock { _maxInFlight } }
}

final class Collector<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func add(_ t: T) { lock.lock(); items.append(t); lock.unlock() }
    var all: [T] { lock.lock(); defer { lock.unlock() }; return items }
}

func rec(_ path: String, lat: Double? = nil, lon: Double = 0, at d: LocalDateTime? = nil,
         source: DateSource = .exifOriginal) -> MediaRecord {
    MediaRecord(file: MediaFile(path: path, size: 1, mtime: 1, kind: .photo),
                metadata: ExtractedMetadata(
                    coordinate: lat.map { Coordinate(latitude: $0, longitude: lon) },
                    gpsSource: lat == nil ? nil : .metadata, captured: d, dateSource: d == nil ? nil : source))
}

func dt(_ h: Int, _ m: Int, day: Int = 3) -> LocalDateTime {
    LocalDateTime(year: 2025, month: 5, day: day, hour: h, minute: m, second: 0)
}
