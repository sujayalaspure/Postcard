import AppCore
import LibraryFeature
import SwiftUI
import TLEModels

/// The photo page's "You and your things": who and what is in this photo, and a menu to tag more.
struct PhotoSubjectsSection: View {
    @Environment(AppModel.self) private var model
    let mediaID: Int64
    let isOffline: Bool

    @State private var states: [Int64: SubjectMediaState] = [:]
    @State private var tagging: Tagging?

    private struct Tagging: Identifiable {
        let subject: Subject
        let row: MediaGridRow
        var id: Int64 { subject.id }
    }

    private struct LoadKey: Hashable {
        let mediaID: Int64
        let subjects: [Subject]
    }

    private func isFound(_ subject: Subject) -> Bool { states[subject.id].map(SubjectMediaState.found.contains) ?? false }

    var body: some View {
        let found = model.subjects.filter(isFound)
        let others = model.subjects.filter { !isFound($0) }

        VStack(alignment: .leading, spacing: 10) {
            Text("You and your things")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PostcardTheme.primaryInk)

            if !found.isEmpty {
                TagFlowLayout(spacing: 6) { ForEach(found, content: chip) }
            }

            if !others.isEmpty {
                Menu {
                    ForEach(others) { subject in
                        Button(subject.displayName) { open(subject) }
                            .disabled(subject.kind == .me && !model.isFaceModelInstalled)
                    }
                } label: {
                    Label("Tag in This Photo", systemImage: "plus")
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(isOffline)
                .help(isOffline ? "Connect this photo's drive to tag it" : "Tag yourself or something you own")
            }

            if !model.isFaceModelInstalled || others.isEmpty || !model.subjects.contains(where: { $0.kind == .thing }) {
                Text(model.isFaceModelInstalled ? "Add more things in Settings \u{2192} You." : "To tag yourself, download the face model in Settings \u{2192} You.")
                    .font(.caption)
                    .foregroundStyle(PostcardTheme.secondaryInk)
            }
        }
        .task {
            model.refreshFaceModelInstalled()
            await model.refreshSubjects()
        }
        .task(id: LoadKey(mediaID: mediaID, subjects: model.subjects)) {
            let loaded = await model.subjectStates(mediaID: mediaID)
            if !Task.isCancelled { states = loaded }
        }
        .sheet(item: $tagging, onDismiss: { model.releaseFaceModel() }) { TagPhotoSheet(subject: $0.subject, row: $0.row) }
    }

    private func chip(_ subject: Subject) -> some View {
        HStack(spacing: 4) {
            Label(subject.displayName, systemImage: subject.kind == .me ? "person.crop.circle" : "tag")
                .font(.caption)
                .foregroundStyle(PostcardTheme.primaryInk)
                .lineLimit(1)
            Button("Remove \(subject.displayName) from this photo", systemImage: "xmark") { remove(subject) }
                .labelStyle(.iconOnly)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(PostcardTheme.secondaryInk)
                .buttonStyle(.plain)
                .help(subject.kind == .me ? "Not me" : "Not mine")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(PostcardTheme.activePillFill.opacity(0.28), in: Capsule())
        .overlay(Capsule().strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1))
    }

    private func open(_ subject: Subject) {
        Task {
            guard let row = await model.loadMediaRows(ids: [mediaID]).first, row.id == mediaID else { return }
            tagging = Tagging(subject: subject, row: row)
        }
    }

    /// A hand-made tag is just taken back, as in Settings; an automatic match is remembered as wrong.
    private func remove(_ subject: Subject) {
        let state = states[subject.id]
        Task {
            if state == .example {
                await model.untag(mediaID, from: subject.id)
            } else {
                await model.setSubjectState(.rejected, mediaIDs: [mediaID], for: subject.id)
            }
        }
    }
}
