import AppCore
import SwiftUI
import TLEModels

struct PlaceHeader: View {
    @Environment(AppModel.self) private var model
    let place: PlaceSummary
    let offlineCount: Int
    /// Photos/videos actually shown in the gallery (nil while loading: the place totals are used).
    var counts: (photos: Int, videos: Int)?
    let revealPaths: () -> [String]

    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let ann = model.annotation(for: place.id), let cover = ann.coverPath {
                CoverImage(path: cover, pixels: 768)
                    .frame(height: 150)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(alignment: .topLeading) {
                        if ann.coverSource == .auto {
                            Text("Auto")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(.ultraThinMaterial, in: Capsule())
                                .padding(6)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        Button {
                            model.setPlaceCover(place, path: nil)
                        } label: {
                            Image(systemName: "xmark").font(.caption.weight(.bold))
                                .padding(6).background(.ultraThinMaterial, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(6)
                        .help("Remove cover photo")
                    }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                titleView
                Spacer(minLength: 0)
                Button {
                    model.selectedPlaceID = nil
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Close")
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close place details")
            }

            if let subtitle {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Text(GalleryDates.monthTitle(place.month))
                if let range = GalleryDates.rangeTitle(first: place.firstCaptured, last: place.lastCaptured) {
                    Text("·"); Text(range)
                }
            }
            .font(.callout)

            HStack(spacing: 12) {
                Label("\(counts?.photos ?? place.photoCount)", systemImage: "photo")
                Label("\(counts?.videos ?? place.videoCount)", systemImage: "video")
                Spacer(minLength: 0)
                Button {
                    model.revealInFinder(paths: revealPaths())
                } label: {
                    Label("Reveal All in Finder", systemImage: "folder")
                }
                .controlSize(.small)
                .help("Show every available file of this place in Finder")
            }
            .font(.callout)
            .labelStyle(.titleAndIcon)

            NoteField(text: model.annotation(for: place.id)?.note,
                      placeholder: "Add a note about this place… (e.g. best dosa here)",
                      hints: [place.name, place.country].compactMap { $0 }) { note in
                model.setPlaceNote(place, note)
            }
            .id(place.id)   // a fresh field per place, so the old note never carries over

            if offlineCount > 0 {
                Label("\(offlineCount) item\(offlineCount == 1 ? "" : "s") on a drive that isn't connected",
                      systemImage: "externaldrive.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .onChange(of: place.id) { isEditing = false }
    }

    private var coordinateText: String {
        String(format: "%.4f, %.4f", place.latitude, place.longitude)
    }

    private var subtitle: String? {
        var parts: [String] = []
        if let c = place.country, !c.isEmpty { parts.append(c) }
        if place.name == nil || place.name?.isEmpty == true { parts.append(coordinateText) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder private var titleView: some View {
        if isEditing {
            TextField("Place name", text: $draft)
                .textFieldStyle(.roundedBorder)
                .font(.title3.weight(.semibold))
                .focused($nameFocused)
                .onSubmit(commit)
                .onExitCommand { isEditing = false }
        } else {
            let hasName = !(place.name ?? "").isEmpty
            HStack(spacing: 6) {
                Text(hasName ? place.name! : "Unnamed place")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(hasName ? .primary : .secondary)
                    .lineLimit(2)
                    .textSelection(.disabled)
                    .onTapGesture(count: 2, perform: beginEditing)
                Button(action: beginEditing) {
                    Image(systemName: "pencil").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Rename place")
                .accessibilityLabel("Rename place")
            }
        }
    }

    private func beginEditing() {
        draft = place.name ?? ""
        isEditing = true
        nameFocused = true
    }

    private func commit() {
        isEditing = false
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != place.name { model.renamePlace(id: place.id, name: trimmed) }
    }
}
