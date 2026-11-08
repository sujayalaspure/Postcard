// Live speech-to-text for note fields (the mic button).
//
// macOS 26+: Apple's newer on-device model (SpeechAnalyzer + SpeechTranscriber), which is much
// more accurate than the old recognizer. The model downloads once on first use.
// macOS 14–15: SFSpeechRecognizer (Apple's servers allowed, which is more accurate than its
// on-device mode).
//
// Both use the regional English of this Mac when available (e.g. en-IN for an Indian region),
// plus hints such as place names so they come out spelled right.

import AVFoundation
import Observation
import Speech

@MainActor
@Observable
public final class SpeechDictation {
    public private(set) var isRecording = false
    /// True while the speech model is being prepared/downloaded (first use).
    public private(set) var isPreparing = false
    /// Why dictation couldn't start (permission denied, no recognizer…), for an alert.
    public var errorMessage: String?

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var stopHandler: (() -> Void)?
    @ObservationIgnored private var cancelHandler: (() -> Void)?
    /// Bumped on every start/cancel so callbacks from an older session are ignored.
    @ObservationIgnored private var session = 0

    public init() {}

    /// Starts listening; `onText` receives the whole transcription so far (each call replaces
    /// the previous one). `hints` are words likely to be said (place names), used to bias
    /// recognition.
    public func start(hints: [String] = [], onText: @escaping @MainActor (String) -> Void) async {
        guard !isRecording, !isPreparing else { return }
        errorMessage = nil
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            errorMessage = "Microphone access is off for this app. Turn it on in System Settings ▸ Privacy & Security ▸ Microphone."
            return
        }
        session += 1
        let current = session
        let hints = Array(Set(hints.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })).prefix(100)
        if #available(macOS 26, *), SpeechTranscriber.isAvailable {
            await startModern(session: current, hints: Array(hints), onText: onText)
        } else {
            await startLegacy(session: current, hints: Array(hints), onText: onText)
        }
    }

    /// Stops listening; the last words are still transcribed and delivered through `onText`.
    public func stop() {
        guard isRecording else { return }
        stopAudio()
        isRecording = false
        stopHandler?()
        stopHandler = nil
    }

    /// Stops and discards anything still pending (e.g. the field went away).
    public func cancel() {
        session += 1
        stopAudio()
        cancelHandler?()
        cancelHandler = nil
        stopHandler = nil
        isRecording = false
        isPreparing = false
    }

    private func stopAudio() {
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
    }

    private func finished(session: Int) {
        guard self.session == session else { return }
        stopAudio()
        stopHandler = nil
        cancelHandler = nil
        isRecording = false
    }

    /// The recognition locale: this Mac's language in its region (en-US + India → en-IN) when
    /// that's supported, else the language as set.
    static func preferredLocales() -> [Locale] {
        let current = Locale.autoupdatingCurrent
        var result: [Locale] = []
        if let lang = current.language.languageCode?.identifier, let region = current.region?.identifier {
            result.append(Locale(identifier: "\(lang)_\(region)"))
        }
        result.append(current)
        return result
    }

    // MARK: macOS 26+: SpeechAnalyzer

    @available(macOS 26, *)
    private func startModern(session: Int, hints: [String], onText: @escaping @MainActor (String) -> Void) async {
        isPreparing = true
        defer { if self.session == session { isPreparing = false } }

        var locale: Locale?
        for candidate in Self.preferredLocales() {
            if let supported = await SpeechTranscriber.supportedLocale(equivalentTo: candidate) { locale = supported; break }
        }
        guard let locale else {
            errorMessage = "Dictation doesn't support your language yet."
            return
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()   // first use: fetch the on-device model
            }
        } catch {
            errorMessage = "Could not download the speech model: \(error.localizedDescription)"
            return
        }
        guard self.session == session else { return }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 else { errorMessage = "No microphone found."; return }
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber],
                                                                                 considering: inputFormat) else {
            errorMessage = "Speech recognition isn't available right now."
            return
        }
        let converter = inputFormat == analyzerFormat ? nil : AVAudioConverter(from: inputFormat, to: analyzerFormat)

        let context = AnalysisContext()
        if !hints.isEmpty { context.contextualStrings[.general] = hints }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let analyzer = SpeechAnalyzer(inputSequence: stream, modules: [transcriber], analysisContext: context)

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat,
                         block: Self.modernTap(converter: converter, format: analyzerFormat, continuation: continuation))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            continuation.finish()
            errorMessage = "Could not start the microphone: \(error.localizedDescription)"
            return
        }
        guard self.session == session else { engine.stop(); input.removeTap(onBus: 0); continuation.finish(); return }
        self.engine = engine
        isRecording = true

        // Final text accumulates; the latest volatile (still-changing) part is shown after it.
        let results = Task { @MainActor [weak self] in
            var finalized = ""
            do {
                for try await result in transcriber.results {
                    guard let self, self.session == session else { return }
                    let text = String(result.text.characters)
                    if result.isFinal {
                        finalized += text
                        onText(finalized)
                    } else {
                        onText(finalized + text)
                    }
                }
            } catch {}
            self?.finished(session: session)
        }
        stopHandler = {
            continuation.finish()
            Task { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
        }
        cancelHandler = {
            continuation.finish()
            results.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    @available(macOS 26, *)
    private nonisolated static func modernTap(converter: AVAudioConverter?, format: AVAudioFormat,
                                              continuation: AsyncStream<AnalyzerInput>.Continuation) -> AVAudioNodeTapBlock {
        converter?.primeMethod = .none
        return { buffer, _ in
            guard let converter else {
                continuation.yield(AnalyzerInput(buffer: buffer))
                return
            }
            let ratio = format.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            var supplied = false
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                if supplied { status.pointee = .noDataNow; return nil }
                supplied = true
                status.pointee = .haveData
                return buffer
            }
            if error == nil, output.frameLength > 0 { continuation.yield(AnalyzerInput(buffer: output)) }
        }
    }

    // MARK: macOS 14–15: SFSpeechRecognizer

    private func startLegacy(session: Int, hints: [String], onText: @escaping @MainActor (String) -> Void) async {
        guard await Self.speechAuthorized() else {
            errorMessage = "Speech recognition is off for this app. Turn it on in System Settings ▸ Privacy & Security ▸ Speech Recognition."
            return
        }
        let recognizer = Self.preferredLocales().lazy.compactMap { SFSpeechRecognizer(locale: $0) }.first ?? SFSpeechRecognizer()
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "Speech recognition isn't available right now."
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.contextualStrings = hints

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { errorMessage = "No microphone found."; return }
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.legacyTap(for: request))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            errorMessage = "Could not start the microphone: \(error.localizedDescription)"
            return
        }
        self.engine = engine
        isRecording = true
        let task = recognizer.recognitionTask(with: request, resultHandler: Self.legacyResultHandler { [weak self] text, isFinal in
            guard let self, self.session == session else { return }
            if let text { onText(text) }
            if isFinal { self.finished(session: session) }
        })
        nonisolated(unsafe) let unsafeRequest = request
        nonisolated(unsafe) let unsafeTask = task
        stopHandler = { unsafeRequest.endAudio() }
        cancelHandler = { unsafeTask.cancel() }
    }

    private nonisolated static func legacyTap(for request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        nonisolated(unsafe) let request = request
        return { buffer, _ in request.append(buffer) }
    }

    private nonisolated static func legacyResultHandler(
        _ deliver: @escaping @MainActor (String?, Bool) -> Void
    ) -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = (result?.isFinal ?? false) || error != nil
            Task { @MainActor in deliver(text, isFinal) }
        }
    }

    private nonisolated static func speechAuthorized() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
            }
        default: return false
        }
    }
}
