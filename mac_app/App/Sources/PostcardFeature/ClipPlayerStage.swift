import AppKit
import AVFoundation
import AVKit
import ImageIO
import SwiftUI
import TLEModels

/// Left main stage for `ClipDetailView`: displays either a zoom-to-fit / zoomable photo canvas
/// or an inline AppKit `AVPlayerView` with a custom scrubber showing matched-moment ticks and
/// user `In` / `Out` range markers, plus a graceful `Offline` state when the drive disconnects.
public struct ClipPlayerStage: View {
    public let detail: PostcardMediaDetail
    public let matchedMoments: [Double]
    public let isOffline: Bool
    public let onLoadedImage: ((NSImage?) -> Void)?

    @State private var player = AVPlayer()
    @State private var timeObserver: Any?
    @State private var endObserver: NSObjectProtocol?

    @State private var isPlaying = false
    @State private var isMuted = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isScrubbing = false
    @State private var inPoint: Double?
    @State private var outPoint: Double?
    @State private var activeMoment: Double?

    @State private var photo: NSImage?
    @State private var isLoadingPhoto = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero

    public init(
        detail: PostcardMediaDetail,
        matchedMoments: [Double] = [],
        isOffline: Bool,
        onLoadedImage: ((NSImage?) -> Void)? = nil
    ) {
        self.detail = detail
        self.matchedMoments = matchedMoments
        self.isOffline = isOffline
        self.onLoadedImage = onLoadedImage
    }

    private struct StageLoadKey: Equatable {
        let mediaID: Int64
        let path: String
        let isOffline: Bool
        let moments: [Double]
    }

    private var stageKey: StageLoadKey {
        StageLoadKey(mediaID: detail.id, path: detail.path, isOffline: isOffline, moments: matchedMoments)
    }

    private var effectiveDuration: Double {
        max(duration, detail.durationSec ?? 0, matchedMoments.max() ?? 0, 0.01)
    }

    public var body: some View {
        VStack(spacing: 0) {
            stageSurface
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1)
                )

            if !isOffline && detail.kind == .video {
                videoTransportBar
                    .padding(.top, 10)
            } else if !isOffline && detail.kind == .photo && photo != nil {
                photoZoomBar
                    .padding(.top, 8)
            }
        }
        .task(id: stageKey) {
            await loadStage()
        }
        .onDisappear {
            teardownPlayer()
        }
    }

    // MARK: - Stage Canvas

    @ViewBuilder
    private var stageSurface: some View {
        if isOffline {
            offlinePlaceholder
        } else if detail.kind == .video {
            ZStack(alignment: .topTrailing) {
                PostcardAVPlayerView(player: player)
                    .contentShape(Rectangle())
                    .onTapGesture { togglePlayPause() }

                if detail.isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.callout)
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(PostcardTheme.favoriteAccent.opacity(0.9), in: Circle())
                        .padding(12)
                }
            }
        } else if let photo {
            GeometryReader { geo in
                Image(nsImage: photo)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(zoomScale)
                    .offset(panOffset)
                    .clipped()
                    .contentShape(Rectangle())
                    .gesture(photoDragGesture)
                    .onTapGesture(count: 2) {
                        withAnimation(.easeOut(duration: 0.18)) {
                            if zoomScale > 1.05 {
                                zoomScale = 1.0
                                panOffset = .zero
                                dragStartOffset = .zero
                            } else {
                                zoomScale = 2.0
                            }
                        }
                    }
            }
        } else if isLoadingPhoto {
            ProgressView()
                .controlSize(.large)
                .tint(.white)
        } else {
            ContentUnavailableView(
                "Unable to load preview",
                systemImage: "photo.badge.exclamationmark",
                description: Text((detail.path as NSString).lastPathComponent)
            )
            .foregroundStyle(.white)
        }
    }

    private var offlinePlaceholder: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(PostcardPalette.plum.opacity(0.45))
                    .frame(width: 64, height: 64)
                Image(systemName: "externaldrive.badge.xmark")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(PostcardTheme.inferredAccent)
            }
            Text("Offline")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
            Text("Connect the drive containing \((detail.path as NSString).lastPathComponent) to view or play it.")
                .font(.callout)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var photoDragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                guard zoomScale > 1.01 else { return }
                panOffset = CGSize(
                    width: dragStartOffset.width + value.translation.width,
                    height: dragStartOffset.height + value.translation.height
                )
            }
            .onEnded { _ in
                dragStartOffset = panOffset
            }
    }

    private var photoZoomBar: some View {
        HStack(spacing: 8) {
            Text((detail.path as NSString).lastPathComponent)
                .font(.caption)
                .foregroundStyle(PostcardTheme.secondaryInk)
                .lineLimit(1)
            Spacer()
            Button {
                withAnimation(.easeOut(duration: 0.15)) {
                    zoomScale = max(1.0, zoomScale - 0.5)
                    if zoomScale <= 1.01 {
                        panOffset = .zero
                        dragStartOffset = .zero
                    }
                }
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(zoomScale <= 1.01)

            Button(zoomScale <= 1.01 ? "Fit" : "\(Int((zoomScale * 100).rounded()))%") {
                withAnimation(.easeOut(duration: 0.15)) {
                    zoomScale = 1.0
                    panOffset = .zero
                    dragStartOffset = .zero
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .monospacedDigit()

            Button {
                withAnimation(.easeOut(duration: 0.15)) {
                    zoomScale = min(5.0, zoomScale + 0.5)
                }
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(zoomScale >= 5.0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(PostcardTheme.cardSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1)
        )
    }

    // MARK: - Video Scrubber & Transport

    private var videoTransportBar: some View {
        VStack(spacing: 8) {
            customScrubber

            HStack(spacing: 10) {
                Button {
                    togglePlayPause()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 22, height: 18)
                }
                .buttonStyle(.borderedProminent)
                .tint(PostcardTheme.routeAccent)
                .controlSize(.small)
                .help(isPlaying ? "Pause" : "Play")

                Text("\(Self.clock(currentTime)) / \(Self.clock(effectiveDuration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(PostcardTheme.primaryInk)

                Button {
                    isMuted.toggle()
                    player.isMuted = isMuted
                } label: {
                    Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(isMuted ? "Unmute" : "Mute")

                Divider().frame(height: 16)

                Button("In") {
                    setInPoint(currentTime)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(inPoint != nil ? PostcardTheme.activePillFill : nil)
                .help("Mark In point at current time")

                Button("Out") {
                    setOutPoint(currentTime)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(outPoint != nil ? PostcardTheme.routeAccent : nil)
                .help("Mark Out point at current time")

                if inPoint != nil || outPoint != nil {
                    Button {
                        inPoint = nil
                        outPoint = nil
                    } label: {
                        HStack(spacing: 4) {
                            if let i = inPoint, let o = outPoint {
                                Text("\(Self.clock(i))–\(Self.clock(o))")
                                    .monospacedDigit()
                            } else if let i = inPoint {
                                Text("In \(Self.clock(i))")
                                    .monospacedDigit()
                            } else if let o = outPoint {
                                Text("Out \(Self.clock(o))")
                                    .monospacedDigit()
                            }
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Clear In / Out range")
                }

                Spacer(minLength: 8)

                if !matchedMoments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            Text("Moments")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(PostcardTheme.secondaryInk)
                            ForEach(matchedMoments, id: \.self) { t in
                                let isActive = activeMoment == t
                                Button(Self.clock(t)) {
                                    activeMoment = t
                                    Task { await seek(to: max(0, t - 0.5), autoplay: true) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .tint(isActive ? PostcardTheme.activePillFill : nil)
                            }
                        }
                    }
                    .frame(maxWidth: 260)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(PostcardTheme.cardSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1)
        )
    }

    private var customScrubber: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let dur = effectiveDuration
            let progressFraction = min(max(currentTime / dur, 0), 1)
            let rangeStart = min(max((inPoint ?? 0) / dur, 0), 1)
            let rangeEnd = min(max((outPoint ?? dur) / dur, 0), 1)

            ZStack(alignment: .leading) {
                // Base track
                Capsule()
                    .fill(PostcardTheme.secondarySurface)
                    .frame(height: 6)

                // In/Out highlighted range
                if inPoint != nil || outPoint != nil {
                    let lo = min(rangeStart, rangeEnd)
                    let hi = max(rangeStart, rangeEnd)
                    Capsule()
                        .fill(PostcardTheme.activePillFill.opacity(0.35))
                        .frame(width: max(4, (hi - lo) * width), height: 8)
                        .offset(x: lo * width)
                }

                // Played progress fill
                Capsule()
                    .fill(PostcardTheme.routeAccent)
                    .frame(width: progressFraction * width, height: 6)

                // Matched-moment tick markers
                ForEach(matchedMoments, id: \.self) { momentSec in
                    let frac = min(max(momentSec / dur, 0), 1)
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(PostcardTheme.activePillFill)
                        .frame(width: 4, height: 14)
                        .overlay(
                            RoundedRectangle(cornerRadius: 1.5)
                                .stroke(PostcardPalette.night, lineWidth: 0.75)
                        )
                        .offset(x: frac * width - 2)
                        .help("Matched moment at \(Self.clock(momentSec))")
                        .onTapGesture {
                            activeMoment = momentSec
                            Task { await seek(to: max(0, momentSec - 0.5), autoplay: true) }
                        }
                }

                // In marker
                if let inSec = inPoint {
                    let frac = min(max(inSec / dur, 0), 1)
                    markerFlag(label: "IN", color: PostcardTheme.activePillFill)
                        .offset(x: frac * width - 2, y: -11)
                }

                // Out marker
                if let outSec = outPoint {
                    let frac = min(max(outSec / dur, 0), 1)
                    markerFlag(label: "OUT", color: PostcardTheme.routeAccent)
                        .offset(x: frac * width - 2, y: -11)
                }

                // Playhead thumb
                Circle()
                    .fill(PostcardTheme.primaryInk)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                    .offset(x: progressFraction * width - 6)
            }
            .frame(height: 28)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isScrubbing = true
                        let frac = min(max(value.location.x / width, 0), 1)
                        currentTime = frac * dur
                    }
                    .onEnded { value in
                        let frac = min(max(value.location.x / width, 0), 1)
                        let target = frac * dur
                        isScrubbing = false
                        Task { await seek(to: target, autoplay: isPlaying) }
                    }
            )
        }
        .frame(height: 28)
    }

    private func markerFlag(label: String, color: Color) -> some View {
        VStack(spacing: 0) {
            Text(label)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(PostcardPalette.night)
                .padding(.horizontal, 3)
                .padding(.vertical, 1)
                .background(color, in: RoundedRectangle(cornerRadius: 2))
            Rectangle()
                .fill(color)
                .frame(width: 2, height: 10)
        }
    }

    // MARK: - Actions & Loading

    private func setInPoint(_ seconds: Double) {
        let clamped = min(max(seconds, 0), effectiveDuration)
        inPoint = clamped
        if let outPoint, clamped > outPoint {
            self.outPoint = clamped
        }
    }

    private func setOutPoint(_ seconds: Double) {
        let clamped = min(max(seconds, 0), effectiveDuration)
        outPoint = clamped
        if let inPoint, clamped < inPoint {
            self.inPoint = clamped
        }
    }

    private func togglePlayPause() {
        guard detail.kind == .video, !isOffline else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if let outPoint, currentTime >= outPoint - 0.05 {
                let start = inPoint ?? 0
                Task { await seek(to: start, autoplay: true) }
            } else if currentTime >= effectiveDuration - 0.05 {
                Task { await seek(to: inPoint ?? 0, autoplay: true) }
            } else {
                player.play()
                isPlaying = true
            }
        }
    }

    private func loadStage() async {
        teardownPlayer()
        photo = nil
        onLoadedImage?(nil)
        zoomScale = 1.0
        panOffset = .zero
        dragStartOffset = .zero
        currentTime = 0
        duration = detail.durationSec ?? 0
        inPoint = nil
        outPoint = nil
        activeMoment = matchedMoments.first

        guard !isOffline else { return }
        let url = URL(fileURLWithPath: detail.path)

        if detail.kind == .video {
            let item = AVPlayerItem(url: url)
            player.replaceCurrentItem(with: item)
            player.isMuted = isMuted
            attachPlayerObservers(for: item)

            let asset = item.asset
            if let loadedDuration = try? await asset.load(.duration) {
                let seconds = loadedDuration.seconds
                if seconds.isFinite && seconds > 0 {
                    duration = seconds
                }
            }
            guard !Task.isCancelled else { return }

            if let bestMoment = matchedMoments.first {
                activeMoment = bestMoment
                await seek(to: max(0, bestMoment - 0.5), autoplay: true)
            }
        } else {
            isLoadingPhoto = true
            let screenPx = Int((NSScreen.main?.frame.width ?? 1600) * (NSScreen.main?.backingScaleFactor ?? 2))
            let pixels = min(max(screenPx, 1400), 2800)
            let loaded = await Task.detached(priority: .userInitiated) { () -> NSImage? in
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                          kCGImageSourceCreateThumbnailFromImageAlways: true,
                          kCGImageSourceCreateThumbnailWithTransform: true,
                          kCGImageSourceThumbnailMaxPixelSize: pixels,
                      ] as CFDictionary) else {
                    return nil
                }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }.value
            guard !Task.isCancelled else { return }
            isLoadingPhoto = false
            photo = loaded
            onLoadedImage?(loaded)
        }
    }

    private func attachPlayerObservers(for item: AVPlayerItem) {
        let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            MainActor.assumeIsolated {
                guard !isScrubbing else { return }
                let sec = time.seconds
                guard sec.isFinite else { return }
                currentTime = sec
                if let outPoint, isPlaying, sec >= outPoint {
                    player.pause()
                    isPlaying = false
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                isPlaying = false
            }
        }
    }

    private func teardownPlayer() {
        player.pause()
        isPlaying = false
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player.replaceCurrentItem(with: nil)
    }

    private func seek(to seconds: Double, autoplay: Bool) async {
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        let tolerance = CMTime(seconds: 0.1, preferredTimescale: 600)
        currentTime = max(0, seconds)
        await player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance)
        guard !Task.isCancelled else { return }
        if autoplay {
            player.play()
            isPlaying = true
        }
    }

    public static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// AppKit `AVPlayerView` wrapper (avoids SwiftUI `VideoPlayer` crash on macOS 27 SwiftPM builds).
private struct PostcardAVPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        view.showsFullScreenToggleButton = false
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player {
            view.player = player
        }
    }
}
