// Resumable Stage B (SoundAnalysis + WhisperKit) and Stage C (MLXVLM) runner on AppModel.

import Foundation
import TLELibrary
import TLEModels
import TLEStore
import TLEVision

/// Live progress for Stage B (audio/speech) and Stage C (VLM story) in `DrivesIndexingPopover`.
public struct PostcardPipelineState: Sendable, Hashable {
    public var stage: PostcardIndexStage
    public var done: Int
    public var total: Int
    public var currentPath: String?
    /// When this stage began in the current run; drives the ETA estimate.
    public var startedAt: Date

    public init(stage: PostcardIndexStage, done: Int, total: Int, currentPath: String? = nil, startedAt: Date = .now) {
        self.stage = stage
        self.startedAt = startedAt
        self.done = done
        self.total = total
        self.currentPath = currentPath
    }

    /// Seconds left at the average rate so far; nil until there is a rate to go on.
    public var etaSeconds: TimeInterval? {
        let elapsed = Date.now.timeIntervalSince(startedAt)
        guard done > 0, elapsed > 5, total > done else { return nil }
        return Double(total - done) * elapsed / Double(done)
    }
}

extension AppModel {
    /// Starts or resumes the full Postcard V2 indexing pipeline (Scan -> Stage A Visual -> Stage B Audio -> Stage C VLM).
    public func startPostcardPipeline(rescan: Bool = false) {
        guard !isScanning, !isVisualIndexing, !isPostcardPipelineRunning else { return }
        postcardPipelineNotice = nil

        let totalMedia = libraryStatus?.totalMedia ?? 0
        if totalMedia == 0 || rescan {
            shouldRunPostcardStagesAfterVisual = true
            startScan()
            return
        }

        if settings.visualSearchEnabled {
            shouldRunPostcardStagesAfterVisual = true
            startVisualIndexIfEnabled()
            if visualIndexTask != nil {
                return
            }
            shouldRunPostcardStagesAfterVisual = false
        }

        startPostcardStagesBCIfNeeded()
    }

    /// Runs `PostcardIndexingPipeline` Stage B (`SoundTagAnalyzer` + `WhisperKitTranscriber`)
    /// followed by Stage C (`MLXVLMEngine` configured from `settings.vlmVariant`), guaranteeing
    /// model `unload()` on completion or cancellation.
    public func startPostcardStagesBCIfNeeded() {
        guard !isScanning, !isVisualIndexing, postcardPipelineTask == nil, let store else { return }
        postcardPipelineNotice = nil

        let selectedVariant = VLMVariant(rawValue: settings.vlmVariant.rawValue) ?? .qwen3VL4B
        let modelManager = PostcardModelManager()

        postcardPipelineTask = Task { [weak self] in
            defer {
                self?.postcardPipelineTask = nil
                self?.postcardPipelineState = nil
                self?.isPostcardPipelineRunning = false
                NotificationCenter.default.post(name: .postcardLibraryDidMutate, object: nil)
                NotificationCenter.default.post(name: .postcardGridShouldReload, object: nil)
            }
            guard let self else { return }

            let audioPending = await Task.detached(priority: .utility) {
                do {
                    return try store.fetchAudioIndexCandidates().count
                } catch {
                    PerfLog.event("PIPELINE", "fetchAudioIndexCandidates failed: \(error.localizedDescription)", warn: true)
                    return 0
                }
            }.value
            let vlmPending = await Task.detached(priority: .utility) {
                do {
                    return try store.fetchVLMStoryCandidates(vlmModel: selectedVariant.rawValue).count
                } catch {
                    PerfLog.event("PIPELINE", "fetchVLMStoryCandidates failed: \(error.localizedDescription)", warn: true)
                    return 0
                }
            }.value

            guard (audioPending > 0 || vlmPending > 0), !Task.isCancelled else { return }

            self.isPostcardPipelineRunning = true
            if audioPending > 0 {
                self.postcardPipelineState = PostcardPipelineState(stage: .audio, done: 0, total: audioPending)
            } else {
                self.postcardPipelineState = PostcardPipelineState(stage: .vlm, done: 0, total: vlmPending)
            }

            let (updates, continuation) = AsyncStream.makeStream(
                of: PostcardIndexProgress.self,
                bufferingPolicy: .bufferingNewest(1)
            )

            let work = Task.detached(priority: .utility) { () -> String? in
                defer { continuation.finish() }
                var notices: [String] = []

                // Stage B: SoundAnalysis + WhisperKit
                if audioPending > 0 && !Task.isCancelled {
                    let soundAnalyzer = SoundTagAnalyzer()
                    let whisperInstalled = modelManager.whisperStatus().isInstalled
                    let speech: WhisperKitTranscriber? = whisperInstalled
                        ? WhisperKitTranscriber(modelManager: modelManager)
                        : nil
                    if !whisperInstalled {
                        notices.append("WhisperKit weights not installed; sound tags indexed without speech transcription.")
                    }

                    let audioPipeline = PostcardIndexingPipeline(
                        store: store,
                        soundAnalyzer: soundAnalyzer,
                        speechTranscriber: speech
                    )
                    do {
                        _ = try await audioPipeline.run(stages: [.audio]) { progress in
                            continuation.yield(progress)
                        }
                    } catch is CancellationError {
                        await speech?.unload()
                        return nil
                    } catch let error as LocalAIModelError {
                        // If WhisperKit failed to load/transcribe, fall back to SoundAnalysis alone.
                        if speech != nil && !Task.isCancelled {
                            await speech?.unload()
                            notices.append("WhisperKit unavailable (\(error.description)); indexed sound tags only.")
                            let fallbackPipeline = PostcardIndexingPipeline(
                                store: store,
                                soundAnalyzer: soundAnalyzer,
                                speechTranscriber: nil
                            )
                            do {
                                _ = try await fallbackPipeline.run(stages: [.audio]) { progress in
                                    continuation.yield(progress)
                                }
                            } catch is CancellationError {
                                return nil
                            } catch {
                                PerfLog.event("PIPELINE", "audio fallback failed: \(error.localizedDescription)", warn: true)
                            }
                        } else {
                            notices.append(error.description)
                        }
                    } catch {
                        notices.append("Audio indexing error: \(error.localizedDescription)")
                    }
                    await speech?.unload()
                }

                // Stage C: MLXVLMEngine
                if vlmPending > 0 && !Task.isCancelled {
                    let vlmEngine = MLXVLMEngine(variant: selectedVariant, modelManager: modelManager)
                    let vlmPipeline = PostcardIndexingPipeline(
                        store: store,
                        vlmGenerator: vlmEngine
                    )
                    do {
                        _ = try await vlmPipeline.run(stages: [.vlm]) { progress in
                            continuation.yield(progress)
                        }
                    } catch is CancellationError {
                        await vlmEngine.unload()
                        return nil
                    } catch let error as LocalAIModelError {
                        notices.append(error.description)
                    } catch {
                        notices.append("VLM story error: \(error.localizedDescription)")
                    }
                    await vlmEngine.unload()
                }

                return notices.isEmpty ? nil : notices.joined(separator: " ")
            }

            await withTaskCancellationHandler {
                var lastGridRefreshAt: ContinuousClock.Instant = .now
                var lastStage: PostcardIndexStage?
                for await progress in updates {
                    let existingStart: Date
                    if let current = self.postcardPipelineState, current.stage == progress.stage {
                        existingStart = current.startedAt
                    } else {
                        existingStart = .now
                    }
                    self.postcardPipelineState = PostcardPipelineState(
                        stage: progress.stage,
                        done: progress.done,
                        total: progress.total,
                        currentPath: progress.currentPath,
                        startedAt: existingStart
                    )
                    let now = ContinuousClock.now
                    let elapsed = now - lastGridRefreshAt
                    if progress.stage != lastStage || elapsed >= .milliseconds(2500) {
                        lastStage = progress.stage
                        lastGridRefreshAt = now
                        NotificationCenter.default.post(name: .postcardGridShouldReload, object: nil)
                    }
                }
            } onCancel: {
                work.cancel()
            }

            if let notice = await work.value, !Task.isCancelled {
                self.postcardPipelineNotice = notice
            }
        }
    }

    public func cancelPostcardPipeline() {
        shouldRunPostcardStagesAfterVisual = false
        postcardPipelineTask?.cancel()
    }

    public func dismissPostcardPipelineNotice() {
        postcardPipelineNotice = nil
    }
}
