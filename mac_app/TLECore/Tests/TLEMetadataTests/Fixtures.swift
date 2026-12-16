import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import TLEModels
import UniformTypeIdentifiers

enum Fixtures {
    static func tempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tle-tests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func mediaFile(_ url: URL, kind: MediaKind) -> MediaFile {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return MediaFile(path: url.path, size: size, mtime: mtime, kind: kind)
    }

    /// Writes a tiny JPEG with the given metadata dictionaries.
    @discardableResult
    static func writeJPEG(at url: URL, gps: [String: Any]? = nil, exif: [String: Any]? = nil,
                          tiff: [String: Any]? = nil) -> URL {
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let image = ctx.makeImage()!
        var props: [String: Any] = [:]
        if let gps { props[kCGImagePropertyGPSDictionary as String] = gps }
        if let exif { props[kCGImagePropertyExifDictionary as String] = exif }
        if let tiff { props[kCGImagePropertyTIFFDictionary as String] = tiff }
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        precondition(CGImageDestinationFinalize(dest))
        return url
    }

    static func gpsDict(lat: Double, latRef: String, lon: Double, lonRef: String) -> [String: Any] {
        [kCGImagePropertyGPSLatitude as String: lat, kCGImagePropertyGPSLatitudeRef as String: latRef,
         kCGImagePropertyGPSLongitude as String: lon, kCGImagePropertyGPSLongitudeRef as String: lonRef]
    }

    static func metadataItem(_ id: AVMetadataIdentifier, _ value: String) -> AVMutableMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = id
        item.dataType = "com.apple.metadata.datatype.UTF-8"
        item.value = value as NSString
        return item
    }

    /// Writes a short solid-colour MOV with optional QuickTime metadata.
    static func writeMOV(at url: URL, location: String? = nil, creationDate: String? = nil,
                         make: String? = nil, model: String? = nil) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var items: [AVMetadataItem] = []
        if let location { items.append(metadataItem(.quickTimeMetadataLocationISO6709, location)) }
        if let creationDate { items.append(metadataItem(.quickTimeMetadataCreationDate, creationDate)) }
        if let make { items.append(metadataItem(.quickTimeMetadataMake, make)) }
        if let model { items.append(metadataItem(.quickTimeMetadataModel, model)) }
        writer.metadata = items
        let settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                          kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64])
        writer.add(input)
        precondition(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<5 {
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &pb)
            let buffer = pb!
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), 0x80, CVPixelBufferGetBytesPerRow(buffer) * 64)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}
