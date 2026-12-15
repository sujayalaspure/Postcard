// Lightweight performance & main-thread hang logger.
//
// Writes timestamped timings and main-thread stall warnings (>250 ms) to:
//   ~/Library/Logs/TravelLocationExtractor/perf.log
// and mirrors them to os.Logger (subsystem com.sujayalaspure.TravelLocationExtractor, category perf).

import Foundation
import os

public enum PerfLog: Sendable {
    private static let logger = Logger(subsystem: "com.sujayalaspure.TravelLocationExtractor", category: "perf")
    private static let writeQueue = DispatchQueue(label: "com.sujayalaspure.tle.perflog.write", qos: .utility)
    private static let watchdogQueue = DispatchQueue(label: "com.sujayalaspure.tle.perflog.watchdog", qos: .userInitiated)
    private static let maxLogBytes: UInt64 = 5 * 1024 * 1024

    private struct WatchdogState: Sendable {
        var started = false
        var timerSuspended = false
        var pingSentAt: ContinuousClock.Instant?
        var lastReportedTierMs = 0
        var breadcrumbs: [String] = []
        var timer: DispatchSourceTimer?
    }

    private struct WriterState {
        var dirCreated = false
        var handle: FileHandle?
    }

    private static let state = OSAllocatedUnfairLock(initialState: WatchdogState())
    private static let writer = OSAllocatedUnfairLock(initialState: WriterState())
    private static let timestampLock = OSAllocatedUnfairLock(initialState: ())
    nonisolated(unsafe) private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f
    }()

    public static let logFileURL: URL = {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("TravelLocationExtractor", isDirectory: true)
            .appendingPathComponent("perf.log", isDirectory: false)
    }()

    /// Starts the background main-thread stall detector (safe to call multiple times).
    public static func startWatchdog() {
        let shouldStart = state.withLock { s -> Bool in
            guard !s.started else { return false }
            s.started = true
            let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
            timer.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(200), leeway: .milliseconds(50))
            timer.setEventHandler { checkWatchdog() }
            s.timer = timer
            timer.resume()
            return true
        }
        if shouldStart {
            rotateIfNeeded()
            NotificationCenter.default.addObserver(
                forName: Notification.Name("NSApplicationDidResignActiveNotification"),
                object: nil, queue: nil
            ) { _ in setWatchdogPaused(true) }
            NotificationCenter.default.addObserver(
                forName: Notification.Name("NSApplicationDidBecomeActiveNotification"),
                object: nil, queue: nil
            ) { _ in setWatchdogPaused(false) }
            event("APP", "watchdog started log=\(logFileURL.path)")
        }
    }

    private static func setWatchdogPaused(_ paused: Bool) {
        state.withLock { s in
            guard s.started, let timer = s.timer else { return }
            if paused && !s.timerSuspended {
                s.timerSuspended = true
                s.pingSentAt = nil
                s.lastReportedTierMs = 0
                timer.suspend()
            } else if !paused && s.timerSuspended {
                s.timerSuspended = false
                timer.resume()
            }
        }
    }

    /// Records an event and appends it to the breadcrumb ring buffer + log file.
    public static func event(_ tag: String, _ detail: String = "", warn: Bool = false) {
        let lineDetail = detail.isEmpty ? tag : "\(tag) | \(detail)"
        recordBreadcrumb(lineDetail)
        appendLine(level: warn ? "WARN" : "INFO", message: lineDetail, warn: warn)
    }

    /// Measures synchronous work; logs when duration >= `slowMs` (pass `slowMs: 0` to always log).
    public static func measure<T>(_ name: String, slowMs: Double = 16, detail: String = "",
                                  _ body: () throws -> T) rethrows -> T {
        let crumb = detail.isEmpty ? name : "\(name) (\(detail))"
        recordBreadcrumb("-> \(crumb)")
        let start = ContinuousClock.now
        let result = try body()
        let ms = elapsedMs(since: start)
        recordBreadcrumb("<- \(name) \(String(format: "%.1fms", ms))")
        if ms >= slowMs {
            let warn = ms >= 250
            let msg = String(format: "%@ %.1fms%@", name, ms, detail.isEmpty ? "" : " | \(detail)")
            appendLine(level: warn ? "SLOW" : "PERF", message: msg, warn: warn)
        }
        return result
    }

    /// Measures asynchronous work; logs when duration >= `slowMs`.
    public static func measureAsync<T>(_ name: String, slowMs: Double = 50, detail: String = "",
                                       isolation: isolated (any Actor)? = #isolation,
                                       _ body: () async throws -> T) async rethrows -> T {
        let crumb = detail.isEmpty ? name : "\(name) (\(detail))"
        recordBreadcrumb("-> \(crumb)")
        let start = ContinuousClock.now
        let result = try await body()
        let ms = elapsedMs(since: start)
        recordBreadcrumb("<- \(name) \(String(format: "%.1fms", ms))")
        if ms >= slowMs {
            let warn = ms >= 250
            let msg = String(format: "%@ %.1fms%@", name, ms, detail.isEmpty ? "" : " | \(detail)")
            appendLine(level: warn ? "SLOW" : "PERF", message: msg, warn: warn)
        }
        return result
    }

    /// Logs only if elapsed time since `start` exceeds `slowMs`.
    public static func recordIfSlow(_ name: String, since start: ContinuousClock.Instant,
                                    slowMs: Double = 16, detail: String = "") {
        let ms = elapsedMs(since: start)
        guard ms >= slowMs else { return }
        let warn = ms >= 250
        let msg = String(format: "%@ %.1fms%@", name, ms, detail.isEmpty ? "" : " | \(detail)")
        recordBreadcrumb(msg)
        appendLine(level: warn ? "SLOW" : "PERF", message: msg, warn: warn)
    }

    public static func elapsedMs(since start: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
    }

    // MARK: Internals

    private static func recordBreadcrumb(_ text: String) {
        let stamp = shortTime()
        state.withLock { s in
            s.breadcrumbs.append("\(stamp) \(text)")
            if s.breadcrumbs.count > 10 {
                s.breadcrumbs.removeFirst(s.breadcrumbs.count - 10)
            }
        }
    }

    private static func checkWatchdog() {
        enum Action {
            case sendPing
            case reportStall(ms: Int, trail: String)
            case none
        }
        let action: Action = state.withLock { s in
            guard let sent = s.pingSentAt else {
                s.pingSentAt = .now
                s.lastReportedTierMs = 0
                return .sendPing
            }
            let ms = Int(elapsedMs(since: sent))
            let nextTier: Int
            if s.lastReportedTierMs == 0 { nextTier = 250 }
            else if s.lastReportedTierMs < 1000 { nextTier = 1000 }
            else if s.lastReportedTierMs < 3000 { nextTier = 3000 }
            else if s.lastReportedTierMs < 5000 { nextTier = 5000 }
            else { nextTier = s.lastReportedTierMs + 5000 }

            guard ms >= nextTier else { return .none }
            s.lastReportedTierMs = ms
            return .reportStall(ms: ms, trail: s.breadcrumbs.joined(separator: " ; "))
        }

        switch action {
        case .sendPing:
            DispatchQueue.main.async { acknowledgePing() }
        case .reportStall(let ms, let trail):
            appendLine(level: "HANG", message: "MAIN THREAD STALLED \(ms)ms | trail: [\(trail)]", warn: true)
        case .none:
            break
        }
    }

    private static func acknowledgePing() {
        let recovered: (ms: Int, trail: String)? = state.withLock { s in
            defer {
                s.pingSentAt = nil
                s.lastReportedTierMs = 0
            }
            guard let sent = s.pingSentAt else { return nil }
            let ms = Int(elapsedMs(since: sent))
            guard ms >= 250 else { return nil }
            return (ms, s.breadcrumbs.joined(separator: " ; "))
        }
        if let recovered {
            appendLine(level: "HANG", message: "MAIN THREAD RECOVERED after \(recovered.ms)ms | trail: [\(recovered.trail)]", warn: true)
        }
    }

    private static func appendLine(level: String, message: String, warn: Bool) {
        if warn {
            logger.warning("[\(level, privacy: .public)] \(message, privacy: .public)")
        } else {
            logger.info("[\(level, privacy: .public)] \(message, privacy: .public)")
        }
        let thread = Thread.isMainThread ? "main" : "bg"
        let line = "\(fullTimestamp()) [\(level)] [\(thread)] \(message)\n"
        writeQueue.async {
            guard let data = line.data(using: .utf8) else { return }
            writer.withLock { w in
                let fm = FileManager.default
                if !w.dirCreated {
                    let dir = logFileURL.deletingLastPathComponent()
                    if !fm.fileExists(atPath: dir.path) {
                        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    }
                    w.dirCreated = true
                }
                if w.handle == nil {
                    if !fm.fileExists(atPath: logFileURL.path) {
                        fm.createFile(atPath: logFileURL.path, contents: nil)
                    }
                    w.handle = try? FileHandle(forWritingTo: logFileURL)
                    _ = try? w.handle?.seekToEnd()
                }
                if let handle = w.handle {
                    try? handle.write(contentsOf: data)
                }
            }
        }
    }

    private static func rotateIfNeeded() {
        writeQueue.async {
            writer.withLock { w in
                let fm = FileManager.default
                guard let attrs = try? fm.attributesOfItem(atPath: logFileURL.path),
                      let size = attrs[.size] as? UInt64,
                      size >= maxLogBytes else { return }
                try? w.handle?.close()
                w.handle = nil
                let prev = logFileURL.deletingLastPathComponent().appendingPathComponent("perf.prev.log")
                try? fm.removeItem(at: prev)
                try? fm.moveItem(at: logFileURL, to: prev)
            }
        }
    }

    private static func fullTimestamp() -> String {
        let now = Date()
        let ms = Int((now.timeIntervalSince1970.truncatingRemainder(dividingBy: 1)) * 1000)
        let formatted = timestampLock.withLock { _ in isoFormatter.string(from: now) }
        return "\(formatted).\(String(format: "%03d", abs(ms)))"
    }

    private static func shortTime() -> String {
        let now = Date()
        let sec = Int(now.timeIntervalSince1970) % 86400
        let h = (sec / 3600) % 24
        let m = (sec / 60) % 60
        let s = sec % 60
        let ms = Int((now.timeIntervalSince1970.truncatingRemainder(dividingBy: 1)) * 1000)
        return String(format: "%02d:%02d:%02d.%03d", h, m, s, abs(ms))
    }
}
