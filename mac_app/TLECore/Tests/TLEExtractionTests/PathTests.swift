import Foundation
import Testing
@testable import TLEExtraction
import TLEModels

@Suite struct PathNormalizerTests {
    @Test func resolvesDotsAndTrailingSlashLexically() {
        #expect(PathNormalizer.normalize("/Volumes/Elements/trips/./2025/../2025/") == "/Volumes/Elements/trips/2025")
        #expect(PathNormalizer.normalize("rel/dir", relativeTo: "/base") == "/base/rel/dir")
        #expect(PathNormalizer.normalize("~/x").hasPrefix(NSHomeDirectory()))
    }

    @Test func keepsPrivatePrefixOfExistingPaths() throws {
        // /private/tmp exists and URL.standardizedFileURL would rewrite it to /tmp.
        let dir = "/private/tmp/tle-path-test-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        FileManager.default.createFile(atPath: dir + "/IMG_1.jpg", contents: Data([0xFF, 0xD8]))
        #expect(PathNormalizer.normalize(dir + "/") == dir)
        let result = try FolderScanner.scan(roots: [dir])
        #expect(result.files.map(\.path) == [dir + "/IMG_1.jpg"])
    }
}
