// tle index / tle search: the visual index for natural-language search.

import ArgumentParser
import Foundation
import TLELibrary
import TLEMCP
import TLEModels
import TLEStore
import TLEVision

struct ModelOptions: ParsableArguments {
    @Option(name: .long, help: "Folder with the MobileCLIP .mlpackage files, vocab.json and merges.txt (default: $TLE_MODELS_DIR, or a Models folder in the current directory or a parent).")
    var models: String?

    @Option(name: .long, help: "MobileCLIP variant: s0, s1, s2, blt.")
    var variant = ClipModelFiles.defaultVariant

    func load() throws -> ClipModel {
        let files = try ClipModelFiles.locate(explicit: models, variant: variant)
        let t0 = Date()
        let model = try ClipModel(files: files)
        log("Model: \(files.modelID) from \(files.directory.path) (\(formatDuration(Date().timeIntervalSince(t0))))")
        return model
    }
}

// MARK: - index

struct Index: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Build the visual index for natural-language search (only new or changed files are analysed).",
        discussion: "Run `tle scan` first: the index covers media already in the library database.")

    @OptionGroup var options: Options
    @OptionGroup var modelOptions: ModelOptions
    @Argument(help: "Only index media under these folders (default: the whole library).") var folders: [String] = []
    @Option(help: "Files analysed in parallel.") var concurrency = 4
    @Option(help: "Seconds between sampled video frames.") var interval = 2.0
    @Option(help: "Stop after this many files (to try it out).") var limit: Int?
    @Flag(help: "Only print how many files are pending.") var dryRun = false

    func run() async throws {
        let store = try openStore(options.db)
        log("Library: \(store.url.path)")
        let model = try modelOptions.load()
        var samplerOptions = FrameSamplerOptions()
        samplerOptions.interval = interval
        let analyzer = MediaAnalyzer(model: model, sampler: FrameSampler(options: samplerOptions))
        let indexer = VisualIndexer(store: store, analyzer: analyzer, concurrency: concurrency)
        let roots = folders.isEmpty ? nil : folders.map(normalizedFolder)

        let pending = try indexer.pending(folders: roots)
        let videos = pending.filter { $0.file.kind == .video }.count
        log("Pending: \(pending.count) files (\(pending.count - videos) photos, \(videos) videos)")
        if dryRun || pending.isEmpty { return }

        let task = Task {
            try await indexer.run(folders: roots, limit: limit) { p in
                FileHandle.standardError.write(Data(String(
                    format: "\r  %d/%d files, %d frames, %d failed, %d offline (%.1f files/s)   ",
                    p.done, p.total, p.frames, p.failed, p.offline, p.filesPerSecond).utf8))
            }
        }
        signal(SIGINT, SIG_IGN)
        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigint.setEventHandler { log("\nCancelling…"); task.cancel() }
        sigint.resume()

        let s: VisualIndexSummary
        do {
            s = try await task.value
        } catch is CancellationError {
            log("\nCancelled. Files analysed so far are saved; the next run continues from there.")
            throw ExitCode(130)
        }
        sigint.cancel()
        let status = try store.visualIndexStatus(model: model.files.modelID)
        log("""

        ------------------------------------------------------------
        Analysed:   \(s.indexed)  (\(s.photos) photos\(s.photos > 0 ? String(format: ", %.2f s each", s.photoSeconds / Double(s.photos)) : ""); \(s.videos) videos\(s.videos > 0 ? String(format: ", %.1f s each", s.videoSeconds / Double(s.videos)) : ""))
        Frames:     \(s.frames) stored
        Failed:     \(s.failed)
        Offline:    \(s.offline) (drive not connected; indexed next time)
        Time:       \(formatDuration(s.duration))\(s.duration > 0 ? String(format: " (%.1f files/s)", Double(s.indexed + s.failed) / s.duration) : "")
        Index:      \(status.indexedMedia) media, \(status.frames) frames, \(status.pendingMedia) still pending
        ------------------------------------------------------------
        """)
        for (path, error) in s.errors.sorted(by: { $0.key < $1.key }).prefix(10) { log("  failed: \(path): \(error)") }
    }
}

// MARK: - search

struct Search: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Natural-language search over indexed photos and video frames, e.g. tle search \"standing on a road\".")

    @OptionGroup var options: Options
    @OptionGroup var modelOptions: ModelOptions
    @Argument(help: "What to look for.") var query: [String]
    @Option(help: "Number of results.") var limit = 20
    @Option(help: "photo or video.") var kind: MediaKind?
    @Flag(help: "Only frames where a person was detected (on automatically when the query mentions a person).") var person = false
    @Flag(help: "Don't switch on --person automatically for queries like \"me on a road\".") var noAutoPerson = false
    @Option(help: "Captured on or after (YYYY-MM-DD).") var from: String?
    @Option(help: "Captured on or before (YYYY-MM-DD).") var to: String?
    @Option(name: .customLong("folder"), help: "Only media under this folder (repeatable).") var folders: [String] = []
    @Option(help: "Hide results below this similarity.") var minScore: Float = 0
    @Flag(help: "Print results as JSON on stdout.") var json = false

    struct Row: Encodable {
        var path: String
        var kind: String
        var score: Float
        var time: Double?
        var moments: [Double]
        var captured: String?
        var place: String?
        var people: Int
        var tags: [String]
    }

    func run() async throws {
        let text = query.joined(separator: " ")
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { throw ValidationError("Empty query.") }
        let store = try openStore(options.db)
        let model = try modelOptions.load()
        let t0 = Date()
        let service = try VisualSearchService(store: store, model: model)
        let loaded = Date().timeIntervalSince(t0)
        guard service.frameCount > 0 else {
            log("The visual index is empty. Run `tle index` first.")
            throw ExitCode(1)
        }

        var filter = FrameSearchFilter(requirePerson: person)
        if kind != nil || from != nil || to != nil || !folders.isEmpty {
            filter.mediaIDs = try store.mediaIDs(kind: kind, fromLocal: from, toLocal: to,
                                                 underFolders: folders.isEmpty ? nil : folders.map(normalizedFolder))
        }
        let t1 = Date()
        let results = try service.search(text, limit: limit, minScore: minScore, filter: filter, autoPerson: !noAutoPerson)
        let peopleOnly = person || (!noAutoPerson && QueryHints.mentionsPerson(text))
        let searched = Date().timeIntervalSince(t1)

        let rows = results.map { r in
            Row(path: r.media.path, kind: r.media.kind.rawValue, score: r.hit.score, time: r.hit.timeSec,
                moments: r.hit.moments, captured: r.media.captured?.isoString, place: r.media.placeName,
                people: r.hit.people, tags: r.tags.prefix(5).map(\.label))
        }
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            FileHandle.standardOutput.write(try encoder.encode(rows))
            return
        }
        log(String(format: "%d frames searched in %.0f ms (index loaded in %.0f ms)%@\n", service.frameCount, searched * 1000,
                   loaded * 1000, peopleOnly ? ", only frames with people" : ""))
        if rows.isEmpty { log("No matches."); return }
        for (i, r) in rows.enumerated() {
            let at = r.time.map { "  @ " + Self.clock($0) } ?? ""
            let more = r.moments.count > 1 ? "  (also " + r.moments.filter { $0 != r.time }.prefix(4).map(Self.clock).joined(separator: ", ") + ")" : ""
            log(String(format: "%2d. %.3f  ", i + 1, r.score) + r.path + at + more)
            let details = [r.captured.map { String($0.prefix(16)).replacingOccurrences(of: "T", with: " ") }, r.place,
                           r.people > 0 ? "\(r.people) people" : nil, r.tags.isEmpty ? nil : r.tags.joined(separator: ", ")]
                .compactMap { $0 }.joined(separator: " · ")
            if !details.isEmpty { log("           " + details) }
        }
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

extension MediaKind: ExpressibleByArgument {}

// MARK: - MCP

/// `find_moments` for `tle mcp`, when the model files can be found (next to the app's `tle`
/// they are in Contents/Resources/Models). The model and index load on the first call.
func visualTools(url: URL) -> [MCPToolDefinition] {
    let execDir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
    let bundled = execDir.deletingLastPathComponent().appendingPathComponent("Resources/Models").path
    guard let files = (try? ClipModelFiles.locate(explicit: bundled)) ?? (try? ClipModelFiles.locate()) else {
        log("tle mcp: MobileCLIP models not found; find_moments is not offered.")
        return []
    }
    let loader = VisualSearchLoader(files: files, url: url)
    return TravelMCPVisualTools.tools { request in
        let (store, service) = try await loader.get()
        var filter = FrameSearchFilter(requirePerson: request.personOnly)
        if request.kind != nil || request.from != nil || request.to != nil {
            filter.mediaIDs = try store.mediaIDs(kind: request.kind, fromLocal: request.from, toLocal: request.to)
        }
        return try service.search(request.query, limit: request.limit, minScore: 0.12, filter: filter).map { r in
            TravelMCPVisualTools.Hit(path: r.media.path, kind: r.media.kind.rawValue, score: r.hit.score, timeSec: r.hit.timeSec,
                                     moments: r.hit.moments, captured: r.media.captured?.isoString, placeId: r.media.placeID,
                                     placeName: r.media.placeName, people: r.hit.people, tags: r.tags.prefix(5).map(\.label))
        }
    }
}

/// Loads the model and the frame index once, and reloads the index when it is older than a
/// minute (the app keeps indexing while an agent is connected).
actor VisualSearchLoader {
    let files: ClipModelFiles
    let url: URL
    private var model: ClipModel?
    private var store: LibraryStore?
    private var service: VisualSearchService?
    private var loadedAt = Date.distantPast
    private var loadedFingerprint: (count: Int, maxIndexedAt: String?)?

    init(files: ClipModelFiles, url: URL) { self.files = files; self.url = url }

    func get() throws -> (LibraryStore, VisualSearchService) {
        let model = try self.model ?? ClipModel(files: files)
        self.model = model
        let store = try self.store ?? LibraryStore(url: url)
        self.store = store
        if service == nil {
            loadedFingerprint = try store.visualIndexFingerprint(model: files.modelID)
            service = try VisualSearchService(store: store, model: model)
            loadedAt = Date()
        } else if Date().timeIntervalSince(loadedAt) > 60 {
            let fp = try store.visualIndexFingerprint(model: files.modelID)
            if loadedFingerprint == nil || fp.count != loadedFingerprint!.count || fp.maxIndexedAt != loadedFingerprint!.maxIndexedAt {
                service = try VisualSearchService(store: store, model: model)
                loadedFingerprint = fp
            }
            loadedAt = Date()
        }
        return (store, service!)
    }
}
