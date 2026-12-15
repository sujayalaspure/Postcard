import AppKit
import SwiftUI

/// Multi-line journal note field. Saves automatically ~0.8 s after typing stops, on Return
/// (⌥Return for a new line) and when focus leaves; an empty note removes it. The mic button
/// dictates into the note (appended to what's already there).
///
/// Give each note owner its own identity at the call site (`.id(place.id)`), so switching to
/// another place or trip starts a fresh field instead of carrying the old draft over.
public struct NoteField: View {
    let text: String?
    let placeholder: String
    /// Words likely to be dictated (place names), to help recognition spell them.
    let hints: [String]
    let onSave: (String) -> Void

    @State private var draft = ""
    @State private var saveTask: Task<Void, Never>?
    @State private var dictation = SpeechDictation()
    /// Note text before dictation started; transcriptions are appended to it.
    @State private var dictationBase = ""
    @State private var showDictationError = false
    @FocusState private var focused: Bool

    public init(text: String?, placeholder: String = "Add a note…", hints: [String] = [],
                onSave: @escaping (String) -> Void) {
        self.hints = hints
        self.text = text
        self.placeholder = placeholder
        self.onSave = onSave
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "text.quote")
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            TextField("Note", text: $draft, prompt: Text(dictation.isPreparing ? "Getting dictation ready…" : dictation.isRecording ? "Listening…" : placeholder), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($focused)
                .onSubmit(save)
            micButton
        }
        .padding(8)
        .background(.quaternary.opacity(focused || dictation.isRecording ? 0.8 : 0.45),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            if dictation.isRecording {
                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.red.opacity(0.6), lineWidth: 1)
            }
        }
        .onAppear { draft = text ?? "" }
        .onChange(of: text) { _, new in if !focused && !dictation.isRecording { draft = new ?? "" } }
        .onChange(of: draft) { _, _ in
            guard !dictation.isRecording else { return }
            saveTask?.cancel()
            saveTask = Task {
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled else { return }
                save()
            }
        }
        .onChange(of: focused) { _, isFocused in if !isFocused { save() } }
        .onDisappear {
            // Leaving this place/trip: keep what was typed or dictated so far, with this field's
            // own save action (it belongs to the place/trip being left).
            dictation.cancel()
            save()
        }
        .alert("Can't dictate", isPresented: $showDictationError) {
            Button("Open System Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!)
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(dictation.errorMessage ?? "")
        }
    }

    private var micButton: some View {
        Button {
            toggleDictation()
        } label: {
            Image(systemName: dictation.isRecording || dictation.isPreparing ? "mic.fill" : "mic")
                .foregroundStyle(dictation.isRecording ? Color.red : Color.secondary)
                .symbolEffect(.pulse, isActive: dictation.isRecording || dictation.isPreparing)
                .frame(width: 18, height: 18)
        }
        .buttonStyle(.plain)
        .padding(.top, 1)
        .help(dictation.isRecording ? "Stop dictation" : "Dictate a note")
        .accessibilityLabel(dictation.isRecording ? "Stop dictation" : "Dictate a note")
    }

    private func toggleDictation() {
        if dictation.isPreparing { dictation.cancel(); return }
        if dictation.isRecording {
            dictation.stop()
            save()
            return
        }
        dictationBase = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            await dictation.start(hints: hints) { transcript in
                let spoken = transcript.trimmingCharacters(in: .whitespaces)
                guard !spoken.isEmpty else { return }
                draft = dictationBase.isEmpty ? spoken : dictationBase + " " + spoken
            }
            if dictation.errorMessage != nil { showDictationError = true }
        }
    }

    private func save() {
        saveTask?.cancel()
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (text ?? "") else { return }
        onSave(trimmed)
    }
}
