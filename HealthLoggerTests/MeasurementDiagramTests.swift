import Testing
import UIKit
@testable import HealthLogger

@MainActor
struct MeasurementDiagramTests {
    @Test func tapePositionsMatchBundledArtwork() throws {
        let image = try #require(UIImage(named: "MeasurementFigure")?.cgImage)
        #expect(CGFloat(image.width) == TapePosition.artwork.width)
        #expect(CGFloat(image.height) == TapePosition.artwork.height)
        for part in BodyPart.allCases {
            let band = part.tapePosition
            #expect(TapePosition.artwork.contains(band.closeUp))
            #expect(band.closeUp.contains(band.start))
            #expect(band.closeUp.contains(band.end))
            #expect(band.start.x < band.end.x)
            let center = CGPoint(x: (band.start.x + band.end.x) / 2, y: (band.start.y + band.end.y) / 2)
            #expect(BodyPart.nearest(to: center, within: 96) == part)
        }
        #expect(BodyPart.nearest(to: .zero, within: 96) == nil)
    }

    @Test func frontViewKeepsTheWearersLeftAndRightSeparate() {
        let pairs: [(BodyPart, BodyPart)] = [(.leftUpperArm, .rightUpperArm), (.leftThigh, .rightThigh),
                                            (.leftCalf, .rightCalf)]
        for (left, right) in pairs {
            #expect(left.tapePosition.start.x > TapePosition.artwork.midX)
            #expect(right.tapePosition.end.x < TapePosition.artwork.midX)
            #expect(left.tapePosition.start.y == right.tapePosition.end.y)
            #expect(left.tapePosition.end.y == right.tapePosition.start.y)
        }
    }

    @Test func nearbyBandsTargetDistinctLandmarks() {
        let torso: [BodyPart] = [.neck, .shoulders, .chest, .waist, .abdomen, .hips]
        for (above, below) in zip(torso, torso.dropFirst()) {
            #expect(above.tapePosition.start.y < below.tapePosition.start.y)
        }
        #expect(BodyPart.waist.tapePosition.closeUp == BodyPart.abdomen.tapePosition.closeUp)
        #expect(BodyPart.nearest(to: CGPoint(x: 440, y: 605), within: 96) == .waist)
        #expect(BodyPart.nearest(to: CGPoint(x: 440, y: 650), within: 96) == .abdomen)
        #expect(BodyPart.nearest(to: CGPoint(x: 440, y: 455), within: 96) == .chest)
        #expect(BodyPart.nearest(to: CGPoint(x: 250, y: 455), within: 96) == .rightUpperArm)
    }
}
