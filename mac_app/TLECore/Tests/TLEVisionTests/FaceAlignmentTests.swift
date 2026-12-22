import CoreGraphics
import Testing
@testable import TLEVision

@Suite struct FaceAlignmentTests {
    @Test func similarityMapsRotatedScaledFaceOntoTemplate() throws {
        let place = CGAffineTransform(translationX: 300, y: 120).rotated(by: 0.4).scaledBy(x: 2.5, y: 2.5)
        let align = try #require(FaceModel.similarity(from: FaceModel.template.map { $0.applying(place) }, to: FaceModel.template))
        for p in FaceModel.template {
            let q = p.applying(place).applying(align)
            #expect(abs(q.x - p.x) < 0.001 && abs(q.y - p.y) < 0.001)
        }
        #expect(FaceModel.similarity(from: Array(repeating: .zero, count: 5), to: FaceModel.template) == nil)
    }

    @Test func scoreNeedsThresholdAndLosesToCloserRejection() {
        let yes: [[Float]] = [[1, 0]], region: [Float] = [0.8, 0.6]
        #expect(SubjectMatcher.score(region, yes: yes, no: [], threshold: 0.4) == 0.8)
        #expect(SubjectMatcher.score(region, yes: yes, no: [], threshold: 0.9) == nil)
        #expect(SubjectMatcher.score(region, yes: yes, no: [[0.7, 0.714]], threshold: 0.4) == nil)
    }
}
