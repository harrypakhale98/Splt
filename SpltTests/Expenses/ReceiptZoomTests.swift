import CoreGraphics
import Testing
@testable import Splt

@Suite("Receipt zoom")
struct ReceiptZoomTests {
    /// Fits the area's height, so it is 200 wide there.
    private let photo = CGSize(width: 500, height: 2000)
    private let area = CGSize(width: 400, height: 800)

    private func held(_ width: CGFloat, _ height: CGFloat, scale: CGFloat) -> CGSize {
        ReceiptZoom.held(CGSize(width: width, height: height), scale: scale, photo: photo, in: area)
    }

    @Test func aPhotoThatFitsStaysCentered() {
        #expect(held(90, -40, scale: 1) == .zero)
    }

    @Test func aZoomedPhotoStopsAtItsEdges() {
        // 600 by 2400 on screen, so 100 past each side and 800 past the top and bottom
        #expect(held(60, -700, scale: 3) == CGSize(width: 60, height: -700))
        #expect(held(500, -5000, scale: 3) == CGSize(width: 100, height: -800))
        #expect(held(-500, 5000, scale: 3) == CGSize(width: -100, height: 800))
    }

    @Test func aSideStillNarrowerThanTheScreenStaysCentered() {
        // 300 by 1200 on screen
        #expect(held(80, 150, scale: 1.5) == CGSize(width: 0, height: 150))
    }

    @Test func withNoPhotoThereIsNothingToMove() {
        #expect(ReceiptZoom.held(CGSize(width: 5, height: 5), scale: 2, photo: .zero, in: area) == .zero)
    }
}
