import AppCore
import AppKit
import SwiftUI

/// Year recap poster sheet: live preview on the left, options and export on the right.
public struct RecapPosterView: View {
    @Environment(AppModel.self) private var model
    @State private var controller = RecapController()
    @State private var anchor = ViewBox()

    public init() {}

    public var body: some View {
        @Bindable var c = controller
        HStack(spacing: 0) {
            preview
            Divider()
            options($c)
        }
        .frame(minWidth: 880, idealWidth: 1000, minHeight: 660, idealHeight: 760)
        .onAppear { controller.chooseInitialYear(model: model) }
        .task(id: controller.year) { await controller.loadYear(model: model) }
        .task(id: controller.mapKey) {
            // Debounce subsequent option tweaks, but render immediately on initial load.
            if controller.mapImage != nil {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
            }
            await controller.renderMap()
        }
    }

    // MARK: Preview

    private var preview: some View {
        GeometryReader { geo in
            let canvas = controller.aspect.canvas
            let scale = max(0.05, min((geo.size.width - 48) / canvas.width, (geo.size.height - 48) / canvas.height))
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                PosterView(content: controller.content)
                    .frame(width: canvas.width, height: canvas.height)
                    .scaleEffect(scale)
                    .frame(width: canvas.width * scale, height: canvas.height * scale)
                    .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
                    .overlay {
                        if controller.isLoadingData || controller.isRenderingMap {
                            ProgressView().controlSize(.small).padding(10)
                                .background(.regularMaterial, in: Capsule())
                        }
                    }
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Options

    private func options(_ c: Bindable<RecapController>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Year recap poster").font(.title3.weight(.semibold))

                    labeled("Year") {
                        Picker("Year", selection: c.year) {
                            if model.availableYears.isEmpty { Text(String(controller.year)).tag(controller.year) }
                            ForEach(model.availableYears.reversed(), id: \.self) { Text(String($0)).tag($0) }
                        }
                        .labelsHidden()
                    }
                    labeled("Title") {
                        TextField("My \(controller.year) in travel", text: c.customTitle).textFieldStyle(.roundedBorder)
                    }
                    labeled("Subtitle") {
                        TextField("Optional, e.g. your name", text: c.subtitle).textFieldStyle(.roundedBorder)
                    }
                    labeled("Theme") {
                        HStack(spacing: 8) {
                            ForEach(PosterTheme.all) { theme in themeButton(theme) }
                        }
                    }
                    labeled("Shape") {
                        Picker("Shape", selection: c.aspect) {
                            ForEach(PosterAspect.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                    Toggle("Photo mosaic", isOn: c.showMosaic)
                    Toggle("Route lines", isOn: c.showRoutes)

                    if controller.data?.isEmpty == true {
                        Text("No located photos in \(String(controller.year)).")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .padding(20)
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button("Export PNG…") { controller.exportPNG() }
                    Button("Export PDF…") { controller.exportPDF() }
                }
                Button { controller.share(from: anchor.view) } label: {
                    Label("Share…", systemImage: "square.and.arrow.up")
                }
                .background(ShareAnchor(box: anchor))
                status
                HStack {
                    Spacer()
                    Button("Done") { model.showRecapPoster = false }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .disabled(controller.data == nil || controller.data?.isEmpty == true || controller.isLoadingData)
            .padding(20)
        }
        .frame(width: 300)
    }

    @ViewBuilder private var status: some View {
        switch controller.export {
        case .idle:
            EmptyView()
        case .working(let message):
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(message).font(.callout) }
        case .done(let url):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Saved \(url.lastPathComponent)").font(.callout).lineLimit(1).truncationMode(.middle)
                Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.link)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red)
        }
    }

    private func labeled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func themeButton(_ theme: PosterTheme) -> some View {
        let selected = controller.theme == theme
        return Button { controller.theme = theme } label: {
            VStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LinearGradient(colors: theme.background, startPoint: .top, endPoint: .bottom))
                    .frame(height: 44)
                    .overlay(Circle().fill(theme.accent).frame(width: 12, height: 12))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: selected ? 2.5 : 1))
                Text(theme.name).font(.caption2).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }
}

/// Holds the NSView behind the Share button, to anchor the system share picker.
@MainActor
final class ViewBox {
    weak var view: NSView?
}

private struct ShareAnchor: NSViewRepresentable {
    let box: ViewBox
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) { box.view = nsView }
}
