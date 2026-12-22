// Settings → You: tag yourself and the things you own, then find them in the library.

import AppCore
import SwiftUI
import TLEModels
import TLEVision

struct SubjectsTab: View {
    @Environment(AppModel.self) private var model
    @State private var tagging: Subject?
    @State private var reviewing: Subject?
    @State private var deleting: Subject?

    var body: some View {
        Form {
            Section {
                if let me = model.subjects.first(where: { $0.kind == .me }) {
                    SubjectRow(subject: me, onTag: { tagging = me }, onReview: { reviewing = me }, onDelete: nil)
                }
                if !model.isFaceModelInstalled {
                    LabeledContent {
                        FaceModelDownloadButton()
                    } label: {
                        Text("Face model needed")
                        Text("A one-time \(FaceModelFiles.downloadBytes.formatted(.byteCount(style: .file))) download.")
                    }
                }
            } header: {
                Text("You")
            } footer: {
                Text("Tag 3 to 5 photos from different angles. Photos are compared on this Mac and nothing is uploaded.").footerLayout()
            }

            Section {
                ForEach(model.subjects.filter { $0.kind == .thing }) { thing in
                    SubjectRow(subject: thing, onTag: { tagging = thing }, onReview: { reviewing = thing }, onDelete: { deleting = thing })
                }
                Button("Add a Thing", systemImage: "plus") { Task { await model.addThing(named: "") } }
            } header: {
                Text("Your things")
            } footer: {
                Text("Your bike, car or helmet. Similar-looking ones are hard to tell apart, so you confirm each match.").footerLayout()
            }

            if model.subjectScan == nil && model.subjectScanOffline > 0 {
                Text("\(model.subjectScanOffline.formatted()) photos are on drives that aren't connected. Connect them and search again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            model.refreshFaceModelInstalled()
            await model.refreshSubjects()
        }
        .sheet(item: $tagging, onDismiss: { model.releaseFaceModel() }) { TagPhotoSheet(subject: $0) }
        .sheet(item: $reviewing) { ReviewSheet(subject: $0) }
        .confirmationDialog("Delete \u{201C}\(deleting?.displayName ?? "")\u{201D}?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { thing in
            Button("Delete", role: .destructive) { Task { await model.deleteThing(thing.id) } }
        } message: { _ in
            Text("Its tags and confirmed matches are removed. Your photos are not touched.")
        }
    }
}

private extension View {
    /// Grouped forms can push a wrapping footer to the trailing edge.
    func footerLayout() -> some View {
        multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct FaceModelDownloadButton: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let progress = model.faceModelProgress {
            HStack(spacing: 8) {
                ProgressView(value: progress).frame(width: 90).accessibilityLabel("Downloading face model")
                Button("Cancel") { model.cancelFaceModelDownload() }.controlSize(.small)
            }
        } else {
            Button("Download") { model.downloadFaceModel() }.controlSize(.small)
        }
    }
}

private struct SubjectRow: View {
    @Environment(AppModel.self) private var model
    let subject: Subject
    let onTag: () -> Void
    let onReview: () -> Void
    let onDelete: (() -> Void)?

    @State private var name = ""
    @FocusState private var isNaming: Bool

    private var isMe: Bool { subject.kind == .me }
    private var isBlocked: Bool { isMe && !model.isFaceModelInstalled }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Name", text: $name, prompt: Text(isMe ? "Your name" : "My bike"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                    .focused($isNaming)
                    .onSubmit(saveName)
                    .onChange(of: isNaming) { _, focused in if !focused { saveName() } }
                Spacer()
                if let onDelete {
                    Button("Delete", systemImage: "trash", action: onDelete)
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("Delete this thing")
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(subject.examples) { example in
                        CoverImage(path: example.path, pixels: 192)
                            .frame(width: 52, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(alignment: .topTrailing) {
                                Button("Remove tag", systemImage: "xmark.circle.fill") {
                                    Task { await model.untag(example.mediaID, from: subject.id) }
                                }
                                .labelStyle(.iconOnly).buttonStyle(.plain)
                                .foregroundStyle(.white, .black.opacity(0.6))
                                .padding(2)
                                .help("Remove this tag")
                            }
                    }
                    Button(action: onTag) {
                        Label("Tag a photo", systemImage: "plus")
                            .labelStyle(.iconOnly)
                            .frame(width: 52, height: 52)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .disabled(isBlocked)
                    .help("Tag a photo")
                }
            }
            HStack {
                if let scan = model.subjectScan, scan.subjectID == subject.id {
                    ProgressView(value: Double(scan.done), total: Double(max(scan.total, 1))).frame(width: 120)
                        .accessibilityLabel("Looking through photos")
                    Text(scan.total == 0 ? "Getting ready…" : "\(scan.done.formatted()) of \(scan.total.formatted())")
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    Button("Stop") { model.cancelSubjectScan() }
                } else {
                    Button(isMe ? "Find Photos of Me" : "Find") { model.findSubject(subject) }
                        .disabled(isBlocked || subject.examples.isEmpty || model.subjectScan != nil || model.isScanning)
                }
                Spacer()
                if subject.foundCount > 0 || subject.suggestedCount > 0 {
                    Text("\(subject.foundCount.formatted()) found").foregroundStyle(.secondary)
                    Button(subject.suggestedCount > 0 ? "Review \(subject.suggestedCount.formatted())" : "Review", action: onReview)
                }
            }
        }
        .padding(.vertical, 4)
        .onAppear { name = subject.name }
        .onDisappear(perform: saveName)
    }

    private func saveName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != subject.name else { return }
        Task { await model.renameSubject(subject.id, to: trimmed) }
    }
}

// MARK: - Tag a photo

/// Pick a photo, then click your face or draw a box around the thing. Given `row`, it opens that
/// photo straight away and closes once it's tagged.
public struct TagPhotoSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let subject: Subject
    let row: MediaGridRow?

    public init(subject: Subject, row: MediaGridRow? = nil) {
        self.subject = subject
        self.row = row
    }

    @State private var query = ""
    @State private var rows: [MediaGridRow] = []
    @State private var isLoading = true
    @State private var photo: TaggingPhoto?
    @State private var isOpening = false
    @State private var message: String?
    @State private var box: CGRect?

    private static let page = 120

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if photo != nil && row == nil { Button("Back", systemImage: "chevron.left") { photo = nil; box = nil; message = nil } }
                Text(title).font(.headline)
                Spacer()
                if isOpening { ProgressView().controlSize(.small) }
                if photo != nil && subject.kind == .thing {
                    Button("Tag") { tagBox() }.keyboardShortcut(.defaultAction).disabled(box == nil || isOpening)
                }
                if let photo, photo.faces.count == 1 {
                    Button("This Is Me") { tag(photo.faces[0], in: photo) }.keyboardShortcut(.defaultAction).disabled(isOpening)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
            if let photo { tagArea(photo) } else if row == nil { picker } else { Spacer() }
        }
        .padding(16)
        .frame(width: 640, height: 520)
        .onAppear { if let row { open(row) } }
    }

    private var title: String {
        guard photo != nil || row != nil else { return "Choose a Photo" }
        return subject.kind == .me ? "Click Your Face" : "Drag a Box Around It"
    }

    private var picker: some View {
        VStack(spacing: 10) {
            TextField("Search photos", text: $query, prompt: Text("Search photos, like \u{201C}beach\u{201D} or a place"))
                .textFieldStyle(.roundedBorder)
            if rows.isEmpty && !isLoading {
                ContentUnavailableView("No Photos Found", systemImage: "photo").frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                        ForEach(rows) { row in
                            Button { open(row) } label: { PhotoTile(path: row.path) }
                                .buttonStyle(.plain)
                                .disabled(isOpening)
                                .task { if row.id == rows.last?.id { await loadMore() } }
                        }
                    }
                }
            }
        }
        .task(id: query) {
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            isLoading = true
            let text = query.trimmingCharacters(in: .whitespaces)
            let found = text.isEmpty
                ? await model.loadMediaPage(filter: MediaGridFilter(kind: .photos), limit: Self.page)
                : await model.searchHybrid(query: text, filter: MediaGridFilter(kind: .photos)).rows
            guard !Task.isCancelled else { return }
            rows = found
            isLoading = false
        }
    }

    private func loadMore() async {
        guard query.isEmpty, rows.count % Self.page == 0 else { return }    // searches return everything at once
        let offset = rows.count
        let more = await model.loadMediaPage(filter: MediaGridFilter(kind: .photos), limit: Self.page, offset: offset)
        if query.isEmpty && rows.count == offset { rows += more }
    }

    private func open(_ row: MediaGridRow) {
        isOpening = true
        message = nil
        Task {
            defer { isOpening = false }
            guard FileManager.default.fileExists(atPath: row.path) else {
                message = "That photo's drive isn't connected."
                return
            }
            do {
                let opened = try await model.openForTagging(row, kind: subject.kind)
                if subject.kind == .me && opened.faces.isEmpty {
                    message = "No clear face in that photo. Try one where you're closer to the camera."
                } else {
                    photo = opened
                }
            } catch {
                message = "Couldn't open that photo: \(error.localizedDescription)"
            }
        }
    }

    private func tagArea(_ photo: TaggingPhoto) -> some View {
        Image(decorative: photo.image, scale: 1)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    ZStack(alignment: .topLeading) {
                        if subject.kind == .thing {
                            Color.clear.contentShape(Rectangle()).gesture(drawBox(in: geo.size))
                            if let box { outline(box, in: geo.size).offset(origin(box, in: geo.size)).allowsHitTesting(false) }
                        } else {
                            ForEach(Array(photo.faces.enumerated()), id: \.offset) { i, face in
                                Button { tag(face, in: photo) } label: {
                                    outline(face.box, in: geo.size).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                // Move the whole button: inside the label, only the drawing would move, not the click area.
                                .offset(origin(face.box, in: geo.size))
                                .disabled(isOpening)
                                .accessibilityLabel("Face \(i + 1) of \(photo.faces.count)")
                                .help("This is me")
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func outline(_ box: CGRect, in size: CGSize) -> some View {
        RoundedRectangle(cornerRadius: 4)
            .strokeBorder(Color.accentColor, lineWidth: 3)
            .shadow(radius: 1)
            .frame(width: box.width * size.width, height: box.height * size.height)
    }

    private func origin(_ box: CGRect, in size: CGSize) -> CGSize {
        CGSize(width: box.minX * size.width, height: box.minY * size.height)
    }

    private func drawBox(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4).onChanged { drag in
            let a = drag.startLocation, b = drag.location
            let drawn = CGRect(x: min(a.x, b.x) / size.width, y: min(a.y, b.y) / size.height,
                               width: abs(a.x - b.x) / size.width, height: abs(a.y - b.y) / size.height)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            // Slivers are slips of the mouse, not a thing.
            box = drawn.width > 0.02 && drawn.height > 0.02 ? drawn : nil
        }
    }

    private func tag(_ face: DetectedFace, in photo: TaggingPhoto) {
        isOpening = true
        Task {
            finishTag(saved: await model.tag(face: face, in: photo, as: subject.id))
        }
    }

    private func tagBox() {
        guard let photo, let box else { return }
        isOpening = true
        Task {
            do {
                finishTag(saved: try await model.tag(box: box, in: photo, as: subject.id))
            } catch {
                isOpening = false
                message = "Couldn't tag that photo: \(error.localizedDescription)"
            }
        }
    }

    /// Back to the picker, so several photos can be tagged in a row.
    private func finishTag(saved: Bool) {
        isOpening = false
        guard saved else {
            message = "Couldn't save that tag. Try again or pick another photo."
            return
        }
        if row != nil { return dismiss() }
        photo = nil
        box = nil
        message = "Tagged. Pick another photo, or choose Done."
    }
}

private struct PhotoTile: View {
    let path: String
    var isSelected = false
    var body: some View {
        CoverImage(path: path, pixels: 192)
            .frame(width: 96, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay { if isSelected { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 4) } }
            .contentShape(Rectangle())
            .help((path as NSString).lastPathComponent)
            .accessibilityLabel((path as NSString).lastPathComponent)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Review matches

private struct ReviewSheet: View {
    private enum Tab: Hashable { case suggested, found, rejected }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let subject: Subject

    @State private var tab: Tab
    @State private var items: [SubjectMedia] = []
    @State private var selected: Set<Int64> = []
    @State private var isBusy = false

    init(subject: Subject) {
        self.subject = subject
        _tab = State(initialValue: subject.suggestedCount > 0 ? .suggested : .found)
    }

    private var isMe: Bool { subject.kind == .me }
    private var rejectTitle: String { isMe ? "Not Me" : "Not Mine" }

    private var states: [SubjectMediaState] {
        switch tab {
        case .suggested: [.suggested]
        // Examples are managed in the row, not here.
        case .found: [.match, .confirmed]
        case .rejected: [.rejected]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Show", selection: $tab) {
                    if !isMe { Text("Suggested").tag(Tab.suggested) }
                    Text(isMe ? "Found" : "Confirmed").tag(Tab.found)
                    Text(rejectTitle).tag(Tab.rejected)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if items.isEmpty {
                ContentUnavailableView("Nothing Here", systemImage: "photo").frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                        ForEach(items) { item in
                            Button { selected.formSymmetricDifference([item.mediaID]) } label: {
                                PhotoTile(path: item.path, isSelected: selected.contains(item.mediaID))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            HStack {
                Text(selected.isEmpty ? "Best matches first. Click photos to select them." : "\(selected.count.formatted()) selected")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if tab != .rejected { Button(rejectTitle) { apply(.rejected) }.disabled(selected.isEmpty || isBusy) }
                if tab == .suggested || tab == .rejected {
                    Button(tab == .rejected ? (isMe ? "This Is Me" : "This Is Mine") : "Confirm") { apply(.confirmed) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(selected.isEmpty || isBusy)
                }
            }
        }
        .padding(16)
        .frame(width: 640, height: 520)
        .task(id: tab) {
            selected = []
            items = await model.subjectMedia(subject.id, states: states)
        }
    }

    private func apply(_ state: SubjectMediaState) {
        isBusy = true
        Task {
            await model.setSubjectState(state, mediaIDs: selected, for: subject.id)
            selected = []
            items = await model.subjectMedia(subject.id, states: states)
            isBusy = false
        }
    }
}
