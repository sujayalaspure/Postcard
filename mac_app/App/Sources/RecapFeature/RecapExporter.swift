// Renders the poster with ImageRenderer from the already-loaded map snapshot and thumbnails.

import AppKit
import SwiftUI

@MainActor
enum RecapExporter {
    /// Pixels on the long side of the PNG.
    static let longSidePixels: CGFloat = 2400

    private static func renderer(_ content: PosterContent) -> ImageRenderer<PosterView> {
        let size = content.aspect.canvas
        let renderer = ImageRenderer(content: PosterView(content: content))
        renderer.proposedSize = ProposedViewSize(size)
        renderer.isOpaque = true
        return renderer
    }

    static func renderImage(_ content: PosterContent) -> CGImage? {
        let size = content.aspect.canvas
        let r = renderer(content)
        r.scale = longSidePixels / max(size.width, size.height)
        return r.cgImage
    }

    /// Returns an error message, or nil on success.
    nonisolated static func writePNG(_ image: CGImage, to url: URL) -> String? {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            return "Could not encode the PNG."
        }
        do {
            try data.write(to: url, options: .atomic)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// One-page PDF at the poster's point size. Text and shapes stay vector; the map and photos
    /// are embedded images.
    static func writePDF(_ content: PosterContent, to url: URL) -> Bool {
        var written = false
        renderer(content).render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let pdf = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
            pdf.beginPDFPage(nil)
            draw(pdf)
            pdf.endPDFPage()
            pdf.closePDF()
            written = true
        }
        return written
    }
}
