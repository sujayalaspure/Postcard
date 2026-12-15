// Sheet that plays a search hit: videos start just before the matching second, photos show full
// size. ←/→ step through the results, Esc closes.

import AppCore
import AppKit
import AVKit
import ImageIO
import SwiftUI

public struct MomentPlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var playback: MomentPlayback
    @State private var player = AVPlayer()
    @State private var photo: NSImage?
    @State private var isOffline = false

    public init(playback: MomentPlayback) {
        _playback = State(initialValue: playback)
    }

    private var moment: Moment { playback.current }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
            if moment.isVideo && moment.moments.count > 1 {
                Divider()
                momentsBar
            }
            Divider()
            footer
        }
        .frame(minWidth: 760, idealWidth: 900, minHeight: 560, idealHeight: 680)
        .task(id: moment.id) { await show(moment) }
        .onDisappear {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: moment.isVideo ? "film" : "photo")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(moment.fileName).font(.headline).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text("\(playback.index + 1) of \(playback.moments.count)")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let c = moment.captured { parts.append(c.isoString.prefix(16).replacingOccurrences(of: "T", with: " ")) }
        if let p = moment.placeName { parts.append(p) }
        if moment.people > 0 { parts.append(moment.people == 1 ? "1 person" : "\(moment.people) people") }
        if !moment.tags.isEmpty { parts.append(moment.tags.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var content: some View {
        if isOffline {
            ContentUnavailableView("Drive not connected", systemImage: "externaldrive.badge.xmark",
                                   description: Text("Connect the drive with \(moment.fileName) to view it."))
                .foregroundStyle(.white)
        } else if moment.isVideo {
            PlayerView(player: player)
        } else if let photo {
            Image(nsImage: photo).resizable().scaledToFit()
        } else {
            ProgressView().controlSize(.large)
        }
    }

    private var momentsBar: some View {
        HStack(spacing: 6) {
            Text("Matches at").font(.caption).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(moment.moments, id: \.self) { t in
                        Button(Moment.clock(t)) { Task { await seek(t) } }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(t == moment.timeSec ? .accentColor : nil)
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button { step(-1) } label: { Image(systemName: "chevron.left") }
                .disabled(playback.index == 0)
                .help("Previous result (←)")
            Button { step(1) } label: { Image(systemName: "chevron.right") }
                .disabled(playback.index == playback.moments.count - 1)
                .help("Next result (→)")
            Spacer()
            Button("Show on Map", systemImage: "map") { model.showOnMap(moment) }
                .disabled(moment.placeID == nil)
            Button("Reveal in Finder", systemImage: "folder") { model.revealInFinder(paths: [moment.path]) }
                .disabled(isOffline)
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    // MARK: Actions

    private func step(_ delta: Int) {
        let next = playback.index + delta
        guard playback.moments.indices.contains(next) else { return }
        playback.index = next
    }

    private func show(_ m: Moment) async {
        player.pause()
        photo = nil
        let path = m.path
        let available = await Task.detached(priority: .userInitiated) {
            FileManager.default.fileExists(atPath: path)
        }.value
        guard !Task.isCancelled else { return }
        isOffline = !available
        guard available else { return }
        let url = URL(fileURLWithPath: path)
        if m.isVideo {
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
            await seek(m.timeSec ?? 0)
        } else {
            let screenPx = Int((NSScreen.main?.frame.width ?? 1600) * (NSScreen.main?.backingScaleFactor ?? 2))
            let pixels = min(max(screenPx, 1200), 2400)
            let loaded = await Task.detached(priority: .userInitiated) { () -> NSImage? in
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                          kCGImageSourceCreateThumbnailFromImageAlways: true,
                          kCGImageSourceCreateThumbnailWithTransform: true,
                          kCGImageSourceThumbnailMaxPixelSize: pixels,
                      ] as CFDictionary) else { return nil }
                return NSImage(cgImage: cg, size: .zero)
            }.value
            guard !Task.isCancelled else { return }
            photo = loaded
        }
    }

    /// Starts a second before the match so the moment isn't cut off.
    private func seek(_ seconds: Double) async {
        let t = CMTime(seconds: max(0, seconds - 1), preferredTimescale: 600)
        let tol = CMTime(seconds: 0.15, preferredTimescale: 600)
        await player.seek(to: t, toleranceBefore: tol, toleranceAfter: tol)
        guard !Task.isCancelled else { return }
        player.play()
    }
}

/// AppKit's AVPlayerView. SwiftUI's `VideoPlayer` crashes on load in a SwiftPM-built app on
/// macOS 27 (fatal error initialising its metadata in _AVKit_SwiftUI), so it isn't used.
private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
