// Views for trip playback: the stop card with photo strip and transport controls, the pulsing
// "you are here" marker, and an AppKit helper that notices the user touching the map and
// handles the playback keys.

import AppCore
import AppKit
import QuickLook
import SwiftUI
import TLEModels

struct PlaybackOverlay: View {
    @Environment(AppModel.self) private var model
    @Bindable var player: TripPlayer
    let trip: Trip

    private var color: Color { TripStyle.color(trip) }

    var body: some View {
        VStack(spacing: 10) {
            header
            if !player.thumbs.isEmpty { strip.transition(.opacity) }
            if player.phase == .finished { finishedBar } else { controls }
        }
        .padding(14)
        .frame(maxWidth: 560)
        .floatingPanel(RoundedRectangle(cornerRadius: 18, style: .continuous), shadow: 10)
        .quickLookPreview($player.previewURL, in: player.thumbs.map(\.url))
        .animation(.easeInOut(duration: 0.25), value: player.thumbs.isEmpty)
    }

    // MARK: Header

    @ViewBuilder
    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            if let stop = player.currentStop {
                Text("\(player.index + 1) / \(player.stops.count)")
                    .font(.callout.weight(.bold)).monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(color, in: Capsule())
                VStack(alignment: .leading, spacing: 1) {
                    Text(player.title(for: stop)).font(.headline).lineLimit(1)
                    Text(player.arrivalText(stop)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    if let note = player.note(for: stop) {
                        Label(note, systemImage: "text.quote")
                            .font(.callout).italic()
                            .lineLimit(2)
                            .padding(.top, 2)
                    }
                }
                .id(stop.id)
                .transition(.opacity)
            } else if player.phase == .overview {
                Image(systemName: "map").foregroundStyle(color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(trip.displayTitle).font(.headline).lineLimit(1)
                    Text("\(player.stops.count) stops · \(Int(trip.distanceKm).formatted()) km")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if player.isPaused {
                Label("Paused", systemImage: "pause.fill")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: player.index)
    }

    // MARK: Photos

    private var strip: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            LazyHStack(spacing: 8) {
                ForEach(player.thumbs) { thumb in
                    StopThumbCell(thumb: thumb, player: player)
                        .contextMenu { thumbMenu(for: thumb) }
                }
            }
            .padding(.vertical, 1)
        }
        .id(player.currentStop?.id)
        .frame(height: 76)
    }

    @ViewBuilder
    private func thumbMenu(for thumb: StopThumb) -> some View {
        Button("Open", systemImage: "eye") { player.preview(thumb) }
        Button("Reveal in Finder", systemImage: "folder") {
            player.pause()
            model.revealInFinder(paths: [thumb.media.path])
        }
        Button("Copy Path", systemImage: "doc.on.doc") { copyPath(thumb.media.path) }
        Divider()
        if let place = place(for: thumb) {
            Button("Set as Place Cover", systemImage: "photo.artframe") {
                model.setPlaceCover(place, path: thumb.media.path)
            }
        }
        Button("Set as Cover of Trip “\(trip.displayTitle)”", systemImage: "suitcase.rolling") {
            model.setTripCover(trip, path: thumb.media.path)
        }
        if captureText(thumb.media) != nil || gpsSourceText(thumb.media) != nil {
            Divider()
            if let t = captureText(thumb.media) { Text("Captured \(t)") }
            if let g = gpsSourceText(thumb.media) { Text("GPS: \(g)") }
        }
    }

    private func place(for thumb: StopThumb) -> PlaceSummary? {
        guard let id = thumb.media.placeID else { return nil }
        return model.places.first { $0.id == id }
    }

    private func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    private func captureText(_ media: MediaSummary) -> String? {
        guard let s = media.capturedAt, s.count >= 19 else { return media.capturedAt }
        return String(s.prefix(19)).replacingOccurrences(of: "T", with: " ")
    }

    private func gpsSourceText(_ media: MediaSummary) -> String? {
        switch media.gpsSource {
        case .metadata: "Embedded metadata"
        case .srt: "Video subtitle (SRT) file"
        case .exiftool: "Read with exiftool"
        case .inferred: "Location inferred from nearby photos"
        case nil: nil
        }
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 12) {
            Button { player.previous() } label: { Image(systemName: "backward.fill") }
                .disabled(!player.canGoBack)
                .help("Previous stop (←)")
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPaused ? "play.fill" : "pause.fill")
                    .frame(width: 18, height: 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(color)
            .controlSize(.regular)
            .help(player.isPaused ? "Play (Space)" : "Pause (Space)")
            Button { player.next() } label: { Image(systemName: "forward.fill") }
                .disabled(!player.canGoForward)
                .help("Next stop (→)")

            ProgressView(value: player.overallProgress)
                .progressViewStyle(.linear)
                .tint(color)
                .animation(.linear(duration: 0.1), value: player.overallProgress)

            speedMenu

            Button { player.stop() } label: { Image(systemName: "stop.fill") }
                .help("Stop playback (Esc)")
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
    }

    private var speedMenu: some View {
        Menu {
            Picker("Speed", selection: $player.speed) {
                ForEach([0.5, 1.0, 2.0], id: \.self) { Text(Self.speedLabel($0)).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Text(Self.speedLabel(player.speed)).monospacedDigit()
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Playback speed")
    }

    private static func speedLabel(_ speed: Double) -> String {
        speed == 0.5 ? "0.5×" : "\(Int(speed))×"
    }

    private var finishedBar: some View {
        HStack(spacing: 10) {
            Label("Trip complete", systemImage: "flag.checkered")
                .font(.callout.weight(.medium))
            Spacer()
            Button { player.previous() } label: { Label("Last stop", systemImage: "backward.fill") }
            Button { player.replay() } label: { Label("Replay", systemImage: "arrow.counterclockwise") }
                .buttonStyle(.borderedProminent)
                .tint(color)
            Button("Done") { player.stop() }
        }
        .controlSize(.regular)
    }
}

private struct StopThumbCell: View {
    let thumb: StopThumb
    let player: TripPlayer
    @State private var image: NSImage?

    var body: some View {
        Button { player.preview(thumb) } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.quaternary)
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 96, height: 72)
                        .clipped()
                } else {
                    Image(systemName: thumb.isVideo ? "video" : "photo")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 96, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(alignment: .bottomLeading) {
                if thumb.isVideo {
                    Image(systemName: "video.fill")
                        .font(.caption2).foregroundStyle(.white)
                        .padding(4).shadow(radius: 2)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.25)))
        }
        .buttonStyle(.plain)
        .help("Open with Quick Look")
        .task(id: thumb.id) {
            image = await player.thumbnail(for: thumb.media)
        }
    }
}

/// Pulsing dot in the trip colour marking where playback currently is.
struct PlaybackMarker: View {
    let color: Color
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.4))
                .frame(width: 36, height: 36)
                .scaleEffect(pulse ? 1.4 : 0.4)
                .opacity(pulse ? 0 : 1)
            Circle()
                .fill(color)
                .frame(width: 16, height: 16)
                .overlay(Circle().strokeBorder(.white, lineWidth: 3))
                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
        }
        .allowsHitTesting(false)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}

/// Invisible view behind the map. While enabled it reports hand-driven map gestures (drag,
/// pinch, rotate) and handles the playback keys (Space, ←, →, Esc) unless a text field is being
/// edited. Scroll-wheel zoom is reported by `ScrollZoomCatcher`, which consumes those events.
struct PlaybackInputCatcher: NSViewRepresentable {
    var isEnabled: Bool
    var onInteract: () -> Void
    var onKey: (UInt16) -> Bool

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.update(isEnabled: isEnabled, onInteract: onInteract, onKey: onKey)
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.update(isEnabled: isEnabled, onInteract: onInteract, onKey: onKey)
    }

    static func dismantleNSView(_ view: CatcherView, coordinator: ()) { view.stopMonitoring() }

    final class CatcherView: NSView {
        private var isEnabled = false
        private var onInteract: (() -> Void)?
        private var onKey: ((UInt16) -> Bool)?
        private var monitor: Any?
        private var dragStartedInside = false

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func update(isEnabled: Bool, onInteract: @escaping () -> Void, onKey: @escaping (UInt16) -> Bool) {
            self.isEnabled = isEnabled
            self.onInteract = onInteract
            self.onKey = onKey
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .leftMouseDragged, .magnify, .rotate, .keyDown]
            ) { [weak self] event in
                guard let self, self.isEnabled, let window = self.window, event.window === window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                switch event.type {
                case .leftMouseDown:
                    self.dragStartedInside = self.bounds.contains(point)
                case .leftMouseDragged:
                    if self.dragStartedInside { self.onInteract?() }
                case .magnify, .rotate:
                    if self.bounds.contains(point) { self.onInteract?() }
                case .keyDown:
                    guard window.isKeyWindow,
                          event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
                          !(window.firstResponder is NSText) else { return event }
                    if self.onKey?(event.keyCode) == true { return nil }
                default:
                    break
                }
                return event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
