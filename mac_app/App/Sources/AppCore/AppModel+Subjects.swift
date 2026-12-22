// "You" and "Your things": tagging, the on-demand scan, and the face model download.

import CoreGraphics
import Foundation
import TLELibrary
import TLEModels
import TLEStore
import TLEVision

/// The scan started from Settings; one runs at a time.
public struct SubjectScanState: Sendable, Hashable {
    public var subjectID: Int64
    public var done = 0
    public var total = 0
}

/// A photo opened for tagging. `faces` is empty for things, where the user draws a box.
public struct TaggingPhoto: @unchecked Sendable {   // CGImage is immutable
    public let mediaID: Int64
    public let image: CGImage
    public let faces: [DetectedFace]
}

extension AppModel {
    public func refreshSubjects() async {
        guard let store else { return }
        subjects = await Task.detached(priority: .userInitiated) { (try? store.subjects()) ?? [] }.value
    }

    /// Runs a write off the main actor, then refreshes the list and the grid. False if it wasn't saved.
    @discardableResult
    private func changeSubjects(_ change: @escaping @Sendable (LibraryStore) throws -> Void) async -> Bool {
        guard let store else { return false }
        var saved = true
        do {
            try await Task.detached(priority: .userInitiated) { try change(store) }.value
        } catch {
            saved = false
            alertMessage = "Couldn't save the change: \(error.localizedDescription)"
        }
        await refreshSubjects()
        NotificationCenter.default.post(name: .postcardGridShouldReload, object: nil)
        return saved
    }

    public func addThing(named name: String) async { await changeSubjects { try $0.addThing(name: name) } }
    public func deleteThing(_ id: Int64) async { await changeSubjects { try $0.deleteThing(id: id) } }

    public func renameSubject(_ id: Int64, to name: String) async {
        await changeSubjects { try $0.renameSubject(id: id, name: name) }
    }

    /// Clears one photo's tag, then matches again without it.
    public func untag(_ mediaID: Int64, from id: Int64) async {
        await changeSubjects {
            try $0.removeSubjectMedia(subjectID: id, mediaID: mediaID)
            try SubjectScanner.rematch(store: $0, subjectID: id)
        }
    }

    /// Records the user's yes or no; every answer re-ranks the rest.
    public func setSubjectState(_ state: SubjectMediaState, mediaIDs: Set<Int64>, for id: Int64) async {
        await changeSubjects {
            try $0.setSubjectMediaState(subjectID: id, mediaIDs: mediaIDs, state: state)
            try SubjectScanner.rematch(store: $0, subjectID: id)
        }
    }

    public func subjectMedia(_ id: Int64, states: [SubjectMediaState]) async -> [SubjectMedia] {
        guard let store else { return [] }
        return await Task.detached(priority: .userInitiated) { (try? store.subjectMedia(subjectID: id, states: states)) ?? [] }.value
    }

    public func subjectStates(mediaID: Int64) async -> [Int64: SubjectMediaState] {
        guard let store else { return [:] }
        return await Task.detached(priority: .userInitiated) { (try? store.subjectStates(mediaID: mediaID)) ?? [:] }.value
    }

    // MARK: - Tagging

    public func openForTagging(_ row: MediaGridRow, kind: SubjectKind) async throws -> TaggingPhoto {
        let faceModel = kind == .me ? try await loadFaceModel() : nil
        return try await Task.detached(priority: .userInitiated) {
            let image = try await SubjectMatcher.loadPhoto(MediaFile(path: row.path, size: row.size, mtime: row.mtime, kind: row.kind))
            return TaggingPhoto(mediaID: row.id, image: image, faces: try faceModel?.faces(in: image) ?? [])
        }.value
    }

    /// False if it wasn't saved.
    @discardableResult
    public func tag(face: DetectedFace, in photo: TaggingPhoto, as id: Int64) async -> Bool {
        await saveExample(face.embedding, mediaID: photo.mediaID, as: id)
    }

    /// `box` is normalized, origin top-left. False if it wasn't saved.
    @discardableResult
    public func tag(box: CGRect, in photo: TaggingPhoto, as id: Int64) async throws -> Bool {
        let clip = try await subjectClipModel()
        let embedding = try await Task.detached(priority: .userInitiated) {
            try SubjectMatcher.objectEmbedding(in: photo.image, box: box, model: clip)
        }.value
        guard let embedding else { return false }
        return await saveExample(embedding, mediaID: photo.mediaID, as: id)
    }

    private func saveExample(_ embedding: [Float], mediaID: Int64, as id: Int64) async -> Bool {
        let data = EmbeddingCodec.encode(embedding)
        return await changeSubjects {
            try $0.addSubjectExample(subjectID: id, mediaID: mediaID, embedding: data)
            try SubjectScanner.rematch(store: $0, subjectID: id)
        }
    }

    // MARK: - Models

    /// Held only while something uses it: the tagging sheet or a scan.
    private func loadFaceModel() async throws -> FaceModel {
        if let faceModel { return faceModel }
        let loaded = try await Task.detached(priority: .userInitiated) { try FaceModel() }.value
        faceModel = loaded
        return loaded
    }

    /// Frees the face model's memory once nothing needs it.
    public func releaseFaceModel() {
        if subjectScan == nil { faceModel = nil }
    }

    private func subjectClipModel() async throws -> ClipModel {
        if let clipModel { return clipModel }
        return try await Task.detached(priority: .userInitiated) { try ClipModel(files: try ClipModelFiles.locate()) }.value
    }

    public func refreshFaceModelInstalled() { isFaceModelInstalled = FaceModelFiles.isInstalled }

    public func downloadFaceModel() {
        guard faceModelProgress == nil else { return }
        faceModelProgress = 0
        faceModelTask = Task {
            do {
                try await FaceModelFiles.download { fraction in
                    Task { @MainActor in
                        // Late updates must not bring the bar back after it finished.
                        if let shown = self.faceModelProgress, fraction - shown >= 0.01 { self.faceModelProgress = fraction }
                    }
                }
            } catch {
                if !Task.isCancelled { alertMessage = "Couldn't download the face model: \(error.localizedDescription)" }
            }
            faceModelProgress = nil
            refreshFaceModelInstalled()
        }
    }

    public func cancelFaceModelDownload() { faceModelTask?.cancel() }

    // MARK: - Scan

    /// Looks for a subject in photos not scanned yet, then matches it against all scanned photos.
    public func findSubject(_ subject: Subject) {
        guard subjectScan == nil, !isScanning, !subject.examples.isEmpty, let store else { return }
        let id = subject.id, kind = subject.kind.regionKind
        subjectScan = SubjectScanState(subjectID: id)
        subjectScanTask = Task {
            do {
                let analyze: @Sendable (CGImage) throws -> [[Float]]
                var likely: Set<Int64>?
                switch kind {
                case .face:
                    let face = try await loadFaceModel()
                    analyze = { try face.faces(in: $0).map(\.embedding) }
                case .object:
                    let clip = try await subjectClipModel()
                    let index = visualSearch?.index
                    likely = try await Task.detached(priority: .utility) {
                        let index = try index ?? FrameSearch(embeddings: try store.frameEmbeddings(model: clip.files.modelID))
                        return try SubjectScanner.likelyPhotos(store: store, index: index, model: clip, subject: subject)
                    }.value
                    analyze = { try SubjectMatcher.objectEmbeddings(in: $0, model: clip) }
                }
                let (updates, continuation) = AsyncStream.makeStream(of: SubjectScanState.self, bufferingPolicy: .bufferingNewest(1))
                let work = Task.detached(priority: .utility) { [likely] in
                    defer { continuation.finish() }
                    let candidates = try store.regionScanCandidates(kind: kind, mediaIDs: likely)
                    return try await SubjectScanner.scan(store: store, kind: kind, candidates: candidates, analyze: analyze) {
                        continuation.yield(SubjectScanState(subjectID: id, done: $0, total: $1))
                    }
                }
                let summary = try await withTaskCancellationHandler {
                    for await state in updates { subjectScan = state }
                    return try await work.value
                } onCancel: { work.cancel() }
                subjectScanOffline = summary.offline
            } catch is CancellationError {
                // Everything scanned before the stop is kept and matched below.
            } catch {
                alertMessage = "Couldn't finish looking through your photos: \(error.localizedDescription)"
            }
            await changeSubjects { try SubjectScanner.rematch(store: $0, subjectID: id) }
            subjectScan = nil
            subjectScanTask = nil
            releaseFaceModel()
        }
    }

    public func cancelSubjectScan() { subjectScanTask?.cancel() }
}
