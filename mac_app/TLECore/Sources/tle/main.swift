// tle: command-line front end for TLECore.
//
//   tle scan <folder>...        scan folders into the library database
//   tle compare <reference>     compare the library with the Python app's reference data
//   tle bench <folder>          time extraction on a folder without touching the database
//   tle index [folder]...       build the visual index (MobileCLIP + Vision) for natural-language search
//   tle search "<query>"        natural-language search over photos and video frames
//   tle mcp                     run the MCP server for AI agents over stdio
//
// All human-readable output goes to stderr so stdout stays clean (required for `tle mcp`,
// and convenient for `--json` output).

import ArgumentParser
import Foundation
import TLEExtraction
import TLELibrary
import TLEMCP
import TLEMetadata
import TLEModels
import TLEStore
import TLEVision

// MARK: - Helpers

func log(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func openStore(_ path: String?) throws -> LibraryStore {
    if let path { return try LibraryStore(url: URL(fileURLWithPath: (path as NSString).expandingTildeInPath)) }
    return try LibraryStore.openDefault()
}

func databaseURL(_ path: String?) throws -> URL {
    if let path { return URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
    return try LibraryStore.defaultURL()
}

func normalizedFolder(_ path: String) -> String { PathNormalizer.normalize(path) }

func formatDuration(_ seconds: TimeInterval) -> String {
    seconds < 60 ? String(format: "%.1fs", seconds) : String(format: "%dm %02ds", Int(seconds) / 60, Int(seconds) % 60)
}

struct Options: ParsableArguments {
    @Option(name: .long, help: "Library database path (default: ~/Library/Application Support/Postcard/library.sqlite).")
    var db: String?
}

// MARK: - Root

@main
struct TLE: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tle",
        abstract: "Travel Location Extractor command-line tool.",
        subcommands: [Scan.self, Compare.self, Bench.self, Index.self, Search.self, MCPCommand.self]
    )
}

// MARK: - scan

struct Scan: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Scan folders into the library database (only new or changed files are read).")

    @OptionGroup var options: Options
    @Argument(help: "Folders to scan (default: every folder already in the library).") var folders: [String] = []
    @Option(help: "Parallel reads (4 suits USB hard drives).") var concurrency = 4
    @Option(help: "Cluster radius in km.") var radius = 10.0
    @Option(help: "Borrow GPS from a geotagged file within this many minutes (0 disables).") var inferMinutes = 30

    func run() async throws {
        let roots = folders.map(normalizedFolder)
        for root in roots {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
                throw ValidationError("Not a folder: \(root)")
            }
        }
        let store = try openStore(options.db)
        let service = LibraryService(store: store)
        for root in roots { try service.addFolder(url: URL(fileURLWithPath: root)) }
        log("Library: \(store.url.path)")

        let settings = ScanSettings(clusterRadiusKm: radius, inferenceWindowMinutes: inferMinutes, concurrency: concurrency)
        let scan = try service.startScan(folders: roots.isEmpty ? nil : roots, settings: settings)

        // Ctrl-C cancels cleanly: in-flight reads finish and the pending batch is saved.
        signal(SIGINT, SIG_IGN)
        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigint.setEventHandler { log("\nCancelling…"); scan.cancel() }
        sigint.resume()

        let progressTask = Task {
            for await p in scan.progress {
                switch p.phase {
                case .reading:
                    let fresh = max(p.filesDone - p.cacheHits, 0)
                    FileHandle.standardError.write(Data(String(
                        format: "\r  %d/%d files (%d cached, %d read, %.0f files/s)   ",
                        p.filesDone, p.filesTotal, p.cacheHits, fresh, p.filesPerSecond).utf8))
                case .scanning: log("Scanning folders…")
                case .clustering: log("\nClustering…")
                default: break
                }
            }
        }

        let summary: ScanSummary
        do {
            summary = try await scan.summary
        } catch is CancellationError {
            _ = await progressTask.result
            log("Cancelled. Files read so far are saved; the next scan continues from there.")
            throw ExitCode(130)
        }
        _ = await progressTask.result
        sigint.cancel()

        let c = summary.counts
        var noLocation = summary.noLocationByExtension.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }
        if summary.noLocationByExtension["insv"] != nil { noLocation.append("insv needs exiftool (phase 3)") }
        log("""
        ------------------------------------------------------------
        Files:        \(c.total)  (\(c.cacheHits) cached, \(c.freshReads) read)
        With GPS:     \(c.located)
        Inferred:     \(c.inferred)
        No location:  \(c.noLocation)\(noLocation.isEmpty ? "" : "  (" + noLocation.joined(separator: ", ") + ")")
        Removed:      \(summary.removedMissing) missing files
        Places:       \(summary.placeCount) in library (\(summary.namesCarried) names carried over)
        Skipped:      \(c.skippedByExtension.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        Time:         \(formatDuration(summary.duration))\(summary.secondsPerRead.map { String(format: " (%.3f s per file read)", $0) } ?? "")
        ------------------------------------------------------------
        """)
    }
}

// MARK: - compare

struct Compare: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Compare the library with reference data exported from the Python app (Scripts/export_reference.py).")

    @OptionGroup var options: Options
    @Argument(help: "reference.json produced by export_reference.py") var reference: String
    @Option(help: "Distance in metres above which coordinates count as different.") var toleranceMeters = 10.0
    @Option(help: "Examples to print per category.") var examples = 5
    @Flag(help: "Print the full report as JSON on stdout.") var json = false

    struct ReferenceRow: Decodable {
        let path: String
        let kind: String?
        let lat: Double?
        let lon: Double?
        let local_date: String?
        let date_source: String?
        let gps_source: String?
    }

    struct Report: Encodable {
        var referenceFiles = 0
        var compared = 0
        var notInLibrary = 0
        var matching = 0
        var missingGPS: [String] = []          // reference has GPS, library has none
        var extraGPS: [String] = []            // library has GPS, reference has none (often an improvement)
        var farApart: [String] = []            // both have GPS, > tolerance apart
        var differentDay: [String] = []        // local capture day differs
        var differentMonth: [String] = []      // month differs (affects places)
    }

    func run() async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: (reference as NSString).expandingTildeInPath))
        let rows = try JSONDecoder().decode([ReferenceRow].self, from: data)
        let store = try openStore(options.db)

        var report = Report(referenceFiles: rows.count)
        let byPath = Dictionary(uniqueKeysWithValues: try store.records(paths: rows.map(\.path)).map { ($0.file.path, $0) })

        for row in rows {
            guard let record = byPath[row.path] else { report.notInLibrary += 1; continue }
            report.compared += 1
            var ok = true
            let mine = record.metadata.gpsSource == .inferred ? nil : record.metadata.coordinate
            // The Python reference stores inferred GPS only in memory, so its lat/lon are real GPS.
            switch (row.lat, row.lon, mine) {
            case let (lat?, lon?, coord?):
                let metres = Haversine.distanceKm(Coordinate(latitude: lat, longitude: lon), coord) * 1000
                if metres > toleranceMeters { report.farApart.append("\(row.path)  (\(Int(metres)) m)"); ok = false }
            case (.some, .some, nil):
                report.missingGPS.append(row.path); ok = false
            case (nil, _, .some), (_, nil, .some):
                report.extraGPS.append("\(row.path)  (\(record.metadata.gpsSource?.rawValue ?? "?"))")
            default: break
            }
            if let refDate = row.local_date.flatMap(LocalDateTime.init(isoString:)), let myDate = record.metadata.captured {
                if refDate.monthKey != myDate.monthKey {
                    report.differentMonth.append("\(row.path)  (python \(refDate), swift \(myDate) via \(record.metadata.dateSource?.rawValue ?? "?"))"); ok = false
                } else if refDate.dayKey != myDate.dayKey {
                    report.differentDay.append("\(row.path)  (python \(refDate), swift \(myDate) via \(record.metadata.dateSource?.rawValue ?? "?"))"); ok = false
                }
            }
            if ok { report.matching += 1 }
        }

        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            FileHandle.standardOutput.write(try encoder.encode(report))
            return
        }
        log("""
        Reference files:   \(report.referenceFiles)
        In library:        \(report.compared)   (not scanned yet: \(report.notInLibrary))
        Matching:          \(report.matching)
        Missing GPS:       \(report.missingGPS.count)
        Coordinates off:   \(report.farApart.count)   (> \(Int(toleranceMeters)) m)
        Different month:   \(report.differentMonth.count)
        Different day:     \(report.differentDay.count)
        Extra GPS (Swift found, Python didn't): \(report.extraGPS.count)
        """)
        for (title, list) in [("Missing GPS", report.missingGPS), ("Coordinates off", report.farApart),
                              ("Different month", report.differentMonth), ("Different day", report.differentDay),
                              ("Extra GPS", report.extraGPS)] where !list.isEmpty {
            log("\n\(title):")
            list.prefix(examples).forEach { log("  \($0)") }
            if list.count > examples { log("  … \(list.count - examples) more") }
        }
        let problems = report.missingGPS.count + report.farApart.count + report.differentMonth.count + report.differentDay.count
        if problems > 0 { throw ExitCode(1) }
    }
}

// MARK: - bench

struct Bench: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Time metadata extraction on folders without using the database or cache.")

    @Argument(help: "Folders to read.") var folders: [String]
    @Option(help: "Parallel reads.") var concurrency = 4

    func run() async throws {
        var options = ExtractionOptions()
        options.concurrency = concurrency
        let engine = ExtractionEngine(reader: CompositeReader(), options: options)
        let result = try await engine.run(folders: folders.map(normalizedFolder))
        let c = result.counts
        let perFile = c.total > 0 ? result.duration / Double(c.total) : 0
        log(String(format: "%d files in %@ — %.1f files/s, %.3f s per file (concurrency %d). Located %d, inferred %d, no location %d.",
                   c.total, formatDuration(result.duration), c.total > 0 ? Double(c.total) / result.duration : 0,
                   perFile, concurrency, c.located, c.inferred, c.noLocation))
    }
}

// MARK: - mcp

struct MCPCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Run the MCP server over stdio (for Claude Desktop, Claude Code and other MCP clients).",
        discussion: """
        Read-only by default. With --allow-writes the server also offers rename_place, which still \
        refuses unless 'Allow agents to rename places' is on in the app's Settings.
        """)

    @OptionGroup var options: Options

    @Flag(name: .long, help: "Offer write tools (rename_place). They also need the app's Settings switch.")
    var allowWrites = false

    func run() async throws {
        let url = try databaseURL(options.db)
        guard FileManager.default.fileExists(atPath: url.path) else {
            log("No library database at \(url.path). Run `tle scan <folder>` or open the app first.")
            throw ExitCode(1)
        }
        let queries = try LibraryQueries(url: url)
        var writeTools: [MCPToolDefinition] = []
        if allowWrites {
            let store = try LibraryStore(url: url)
            writeTools = TravelMCPWriteTools.tools(
                writesEnabled: {
                    (try? store.setting(TravelMCPWriteTools.allowWritesSettingKey, as: Bool.self)) == true
                },
                renamePlace: { id, name in try store.renamePlace(id: id, name: name) })
            log("tle mcp: write tools offered (they work only while enabled in the app's Settings).")
        }
        try await TravelMCPServer(
            queries: queries,
            additionalTools: writeTools + visualTools(url: url) + TravelMCPVLMTools.tools(queries: queries)
        ).run()
    }
}
