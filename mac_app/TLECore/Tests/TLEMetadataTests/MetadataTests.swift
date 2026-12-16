import Foundation
import ImageIO
import Testing
import TLEModels
@testable import TLEMetadata

@Suite struct GPSValidatorTests {
    @Test func rules() {
        #expect(GPSValidator.isValid(latitude: 14.09, longitude: 74.48))
        #expect(!GPSValidator.isValid(latitude: 0, longitude: 0))
        #expect(!GPSValidator.isValid(latitude: 1e-7, longitude: -1e-7))
        #expect(GPSValidator.isValid(latitude: 0, longitude: 10))
        #expect(!GPSValidator.isValid(latitude: 90.1, longitude: 0))
        #expect(!GPSValidator.isValid(latitude: 0, longitude: -180.5))
        #expect(!GPSValidator.isValid(latitude: .nan, longitude: 5))
        #expect(!GPSValidator.isValid(latitude: 5, longitude: .infinity))
        #expect(GPSValidator.isValid(latitude: -90, longitude: 180))
    }
}

@Suite struct DateParsingTests {
    @Test func exif() {
        let p = DateParsing.parse("2025:05:03 19:23:49")
        #expect(p?.local == LocalDateTime(year: 2025, month: 5, day: 3, hour: 19, minute: 23, second: 49))
        #expect(p?.utcOffsetMinutes == nil)
    }

    @Test func subsecondsAndOffset() {
        let p = DateParsing.parse("2025:05:03 19:23:49.123+05:30")
        #expect(p?.local.isoString == "2025-05-03T19:23:49")
        #expect(p?.utcOffsetMinutes == 330)
        #expect(DateParsing.parse("2025-05-03T19:23:49-0800")?.utcOffsetMinutes == -480)
    }

    @Test func zAndUTCConvertToLocal() {
        let expected = DateParsing.fromUTC(Date(timeIntervalSince1970: 1_746_300_229)) // 2025-05-03T19:23:49Z
        #expect(DateParsing.parse("2025-05-03T19:23:49Z")?.local == expected.local)
        #expect(DateParsing.parse("2025-05-03T19:23:49", assumeUTC: true)?.local == expected.local)
        #expect(DateParsing.parse("2025-05-03T19:23:49+02:00", assumeUTC: true)?.local.hour == 19)
    }

    @Test func rejections() {
        #expect(DateParsing.parse("0000:00:00 00:00:00") == nil)
        #expect(DateParsing.parse("2025-02-30 10:00:00") == nil)
        #expect(DateParsing.parse("1989:12:31 10:00:00") == nil)
        #expect(DateParsing.parse("2999:01:01 10:00:00") == nil)
        #expect(DateParsing.parse("garbage") == nil)
        #expect(DateParsing.parse(nil) == nil)
    }

    @Test func offsets() {
        #expect(DateParsing.parseOffsetMinutes("+05:30") == 330)
        #expect(DateParsing.parseOffsetMinutes("-08:00") == -480)
        #expect(DateParsing.parseOffsetMinutes("Z") == 0)
        #expect(DateParsing.parseOffsetMinutes("bogus") == nil)
        #expect(DateParsing.parseOffsetMinutes(nil) == nil)
    }

    @Test func filenames() {
        let dji = DateParsing.fromFilename("DJI_20250503191149_0088_D.MP4")
        #expect(dji?.local.isoString == "2025-05-03T19:11:49")
        #expect(dji?.hasTimeComponent == true)
        #expect(DateParsing.fromFilename("IMG_20250503_191149.jpg")?.local.isoString == "2025-05-03T19:11:49")
        #expect(DateParsing.fromFilename("2025-05-03 19.11.49.mov")?.local.isoString == "2025-05-03T19:11:49")
        let dateOnly = DateParsing.fromFilename("20250503.jpg")
        #expect(dateOnly?.local.isoString == "2025-05-03T00:00:00")
        #expect(dateOnly?.hasTimeComponent == false)
        #expect(DateParsing.fromFilename("IMG_20250230_101010.jpg") == nil)
        #expect(DateParsing.fromFilename("IMG_0042.jpg") == nil)
        #expect(DateParsing.fromFilename("12320250503.jpg") == nil)  // adjacent digits
        #expect(DateParsing.fromFilename("19850503.jpg") == nil)     // year too old
    }
}

@Suite struct SRTTests {
    @Test func newFormat() {
        let text = """
        1
        00:00:00,000 --> 00:00:00,033
        <font size="28">SrtCnt : 1, DiffTime : 33ms
        2025-05-03 19:11:49.123
        [iso : 100] [latitude: 14.093907] [longitude: 74.483353] [rel_alt: 10.0 abs_alt: 50.0]</font>
        """
        let r = DJISRTParser.parse(text: text)
        #expect(r.coordinate == Coordinate(latitude: 14.093907, longitude: 74.483353))
        #expect(r.captured?.isoString == "2025-05-03T19:11:49")
    }

    @Test func skipsInvalidFirstFrame() {
        let text = "2025-05-03 19:11:49\n[latitude: 0.000000] [longitude: 0.000000]\n[latitude: 14.5] [longitude: 74.5]"
        #expect(DJISRTParser.parse(text: text).coordinate == Coordinate(latitude: 14.5, longitude: 74.5))
    }

    @Test func oldFormatLonFirst() {
        let text = "2017-06-01 10:00:00\nHOME(74.1,14.2) GPS(74.483353, 14.093907, 12) BAROMETER:5"
        let r = DJISRTParser.parse(text: text)
        #expect(r.coordinate == Coordinate(latitude: 14.093907, longitude: 74.483353))
        #expect(r.captured?.isoString == "2017-06-01T10:00:00")
    }

    @Test func noGPS() {
        let r = DJISRTParser.parse(text: "2025-05-03 19:11:49\nnothing here")
        #expect(r.coordinate == nil)
        #expect(r.captured != nil)
    }

    @Test func readsOnlyFirst16KB() throws {
        let dir = Fixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.SRT")
        let filler = String(repeating: "x", count: 20_000)
        try (filler + "\n[latitude: 14.5] [longitude: 74.5]").write(to: url, atomically: true, encoding: .utf8)
        #expect(DJISRTParser.read(url: url).coordinate == nil)
        try "2025-05-03 19:11:49\n[latitude: 14.5] [longitude: 74.5]".write(to: url, atomically: true, encoding: .utf8)
        #expect(DJISRTParser.read(url: url).coordinate != nil)
        #expect(DJISRTParser.read(url: dir.appendingPathComponent("missing.SRT")).coordinate == nil)
    }

    @Test func sidecarLookup() throws {
        let dir = Fixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let video = dir.appendingPathComponent("DJI_0001.MP4")
        #expect(DJISRTParser.sidecarURL(forVideoAt: video) == nil)
        try "x".write(to: dir.appendingPathComponent("DJI_0001.srt"), atomically: true, encoding: .utf8)
        let found = DJISRTParser.sidecarURL(forVideoAt: video)
        #expect(found?.deletingPathExtension().lastPathComponent == "DJI_0001")
    }
}

@Suite struct PhotoReaderTests {
    let reader = PhotoReader()

    func photo(_ name: String = "photo.jpg", gps: [String: Any]? = nil, exif: [String: Any]? = nil,
               tiff: [String: Any]? = nil, in dir: URL) -> MediaFile {
        let url = Fixtures.writeJPEG(at: dir.appendingPathComponent(name), gps: gps, exif: exif, tiff: tiff)
        return Fixtures.mediaFile(url, kind: .photo)
    }

    @Test func gpsAndExifDate() async {
        let dir = Fixtures.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let f = photo(gps: Fixtures.gpsDict(lat: 14.0927, latRef: "N", lon: 74.4877, lonRef: "E"),
                      exif: [kCGImagePropertyExifDateTimeOriginal as String: "2025:05:03 19:23:49",
                             "OffsetTimeOriginal": "+05:30"], in: dir)
        let m = await reader.read(f)
        #expect(abs(m.coordinate!.latitude - 14.0927) < 1e-6)
        #expect(abs(m.coordinate!.longitude - 74.4877) < 1e-6)
        #expect(m.gpsSource == .metadata)
        #expect(m.captured?.isoString == "2025-05-03T19:23:49")
        #expect(m.dateSource == .exifOriginal)
        #expect(m.utcOffsetMinutes == 330)
    }

    @Test func cameraModelFormattingAndExtraction() async {
        let dir = Fixtures.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let f1 = photo("a.jpg", tiff: [kCGImagePropertyTIFFMake as String: "Apple",
                                       kCGImagePropertyTIFFModel as String: "iPhone 15 Pro"], in: dir)
        #expect(await reader.read(f1).cameraModel == "Apple iPhone 15 Pro")

        let f2 = photo("b.jpg", tiff: [kCGImagePropertyTIFFMake as String: "Canon",
                                       kCGImagePropertyTIFFModel as String: "Canon EOS R5"], in: dir)
        #expect(await reader.read(f2).cameraModel == "Canon EOS R5")
    }

    @Test func southWestNegate() async {
        let dir = Fixtures.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let f = photo(gps: Fixtures.gpsDict(lat: 33.8688, latRef: "S", lon: 151.2093, lonRef: "W"), in: dir)
        let m = await reader.read(f)
        #expect(abs(m.coordinate!.latitude + 33.8688) < 1e-6)
        #expect(abs(m.coordinate!.longitude + 151.2093) < 1e-6)
    }

    @Test func zeroZeroRejected() async {
        let dir = Fixtures.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let m = await reader.read(photo(gps: Fixtures.gpsDict(lat: 0, latRef: "N", lon: 0, lonRef: "E"), in: dir))
        #expect(m.coordinate == nil)
        #expect(m.gpsSource == nil)
    }

    @Test func digitizedWhenNoOriginal() async {
        let dir = Fixtures.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let m = await reader.read(photo(exif: [kCGImagePropertyExifDateTimeDigitized as String: "2024:01:02 03:04:05"], in: dir))
        #expect(m.dateSource == .exifDigitized)
        #expect(m.captured?.isoString == "2024-01-02T03:04:05")
    }

    @Test func invalidExifFallsToFilename() async {
        let dir = Fixtures.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let f = photo("IMG_20250503_191149.jpg",
                      exif: [kCGImagePropertyExifDateTimeOriginal as String: "0000:00:00 00:00:00"],
                      tiff: [kCGImagePropertyTIFFDateTime as String: "2020:01:01 00:00:00", kCGImagePropertyTIFFMake as String: "Acme"], in: dir)
        let m = await reader.read(f)
        #expect(m.dateSource == .filename)
        #expect(m.captured?.isoString == "2025-05-03T19:11:49")
    }

    @Test func tiffThenMtime() async {
        let dir = Fixtures.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = await reader.read(photo("a.jpg", tiff: [kCGImagePropertyTIFFDateTime as String: "2023:07:08 09:10:11", kCGImagePropertyTIFFMake as String: "Acme"], in: dir))
        #expect(t.dateSource == .tiffDateTime)
        #expect(t.captured?.isoString == "2023-07-08T09:10:11")

        let f = photo("b.jpg", in: dir)
        let m = await reader.read(f)
        #expect(m.dateSource == .mtime)
        #expect(m.captured == LocalDateTime(date: Date(timeIntervalSince1970: f.mtime)))
        #expect(m.coordinate == nil)
    }

    @Test func unreadableFile() async {
        let dir = Fixtures.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("junk.jpg")
        try? "not an image".write(to: url, atomically: true, encoding: .utf8)
        let m = await reader.read(Fixtures.mediaFile(url, kind: .photo))
        #expect(m.coordinate == nil)
        let missing = await reader.read(MediaFile(path: dir.appendingPathComponent("nope.jpg").path, size: 0, mtime: 0, kind: .photo))
        #expect(missing == .empty)
    }
}

@Suite struct VideoReaderTests {
    @Test func iso6709Parsing() {
        #expect(ISO6709.parse("+14.0927+074.4877+095.000/") == Coordinate(latitude: 14.0927, longitude: 74.4877))
        #expect(ISO6709.parse("+14.0927+074.4877/") == Coordinate(latitude: 14.0927, longitude: 74.4877))
        #expect(ISO6709.parse("+14.0927+074.4877") == Coordinate(latitude: 14.0927, longitude: 74.4877))
        #expect(ISO6709.parse("-33.8688-151.2093-10.5/") == Coordinate(latitude: -33.8688, longitude: -151.2093))
        #expect(ISO6709.parse("+00.0000+000.0000/") == nil)
        #expect(ISO6709.parse("+95.0+074.4877/") == nil)
        #expect(ISO6709.parse("junk") == nil)
    }

    @Test func movWithQuickTimeMetadata() async throws {
        let dir = Fixtures.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("clip.mov")
        try await Fixtures.writeMOV(at: url, location: "+14.0927+074.4877+095.000/",
                                    creationDate: "2025-05-03T19:23:49+0530",
                                    make: "DJI", model: "Osmo Action 4")
        let m = await VideoReader().read(Fixtures.mediaFile(url, kind: .video))
        #expect(m.coordinate == Coordinate(latitude: 14.0927, longitude: 74.4877))
        #expect(m.gpsSource == .metadata)
        #expect(m.captured?.isoString == "2025-05-03T19:23:49")
        #expect(m.utcOffsetMinutes == 330)
        #expect(m.dateSource == .quicktimeCreation)
        #expect(m.cameraModel == "DJI Osmo Action 4")
        #expect((m.durationSec ?? 0) > 0.3)
    }

    @Test func djiSidecarFallbacks() async throws {
        let dir = Fixtures.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("DJI_20250503191149_0088_D.mov")
        try await Fixtures.writeMOV(at: url)
        try "1\n2025-05-03 19:11:50.000\n[latitude: 14.093907] [longitude: 74.483353]\n"
            .write(to: dir.appendingPathComponent("DJI_20250503191149_0088_D.SRT"), atomically: true, encoding: .utf8)
        let m = await VideoReader().read(Fixtures.mediaFile(url, kind: .video))
        #expect(m.coordinate == Coordinate(latitude: 14.093907, longitude: 74.483353))
        #expect(m.gpsSource == .srt)
        #expect(m.dateSource == .srt)
        #expect(m.captured?.isoString == "2025-05-03T19:11:50")
    }

    @Test func filenameWithTimeBeatsAssetCreationDate() async throws {
        let dir = Fixtures.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("VID_20250503_101112.mov")
        try await Fixtures.writeMOV(at: url)
        let m = await VideoReader().read(Fixtures.mediaFile(url, kind: .video))
        #expect(m.dateSource == .filename)
        #expect(m.captured?.isoString == "2025-05-03T10:11:12")
        #expect(m.coordinate == nil)
    }

    @Test func unreadableVideoFallsBackToMtime() async throws {
        let dir = Fixtures.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("broken.mp4")
        try "nope".write(to: url, atomically: true, encoding: .utf8)
        let f = Fixtures.mediaFile(url, kind: .video)
        let m = await VideoReader().read(f)
        #expect(m.coordinate == nil)
        #expect(m.dateSource == .mtime)
    }
}

@Suite struct CompositeReaderTests {
    @Test func extensionSets() {
        #expect(CompositeReader.photoExtensions.isSuperset(of: ["jpg", "heic", "dng", "insp"]))
        #expect(CompositeReader.videoExtensions.isSuperset(of: ["mov", "mp4", "mts"]))
        #expect(CompositeReader.photoExtensions.isDisjoint(with: CompositeReader.videoExtensions))
    }

    @Test func dispatch() async throws {
        let dir = Fixtures.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let jpg = Fixtures.writeJPEG(at: dir.appendingPathComponent("a.JPG"),
                                     gps: Fixtures.gpsDict(lat: 10, latRef: "N", lon: 20, lonRef: "E"))
        let mov = dir.appendingPathComponent("b.mov")
        try await Fixtures.writeMOV(at: mov, location: "+11.5+021.5/")
        let reader = CompositeReader()
        let p = await reader.read(Fixtures.mediaFile(jpg, kind: .photo))
        let v = await reader.read(Fixtures.mediaFile(mov, kind: .video))
        #expect(p.coordinate == Coordinate(latitude: 10, longitude: 20))
        #expect(v.coordinate == Coordinate(latitude: 11.5, longitude: 21.5))
    }
}
