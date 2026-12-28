import AppKit
import XCTest
@testable import PerilApp

final class StageSignatureTests: XCTestCase {
    @MainActor
    func testStageSignatureFillsThePlateWithoutStretchingOrLosingInk() throws {
        let original = try signature(rect: CGRect(x: 13, y: 56, width: 40, height: 12))
        let stage = try XCTUnwrap(StageSignature.artwork(for: original))
        XCTAssertEqual(stage.image?.width, 44)
        XCTAssertEqual(stage.image?.height, 16)
        let url = try XCTUnwrap(stage.dataURL)
        let roundTrip = try XCTUnwrap(StageSignature.artwork(for: url)?.image)
        XCTAssertEqual(roundTrip.width, 44)
        XCTAssertEqual(roundTrip.height, 16)
    }

    @MainActor
    func testBlankSignatureHasNoArtwork() throws {
        let blank = try signature(rect: .zero)
        XCTAssertNil(StageSignature.artwork(for: blank)?.image)
        XCTAssertNil(StageSignature.artwork(for: blank)?.dataURL)
    }

    private func signature(rect: CGRect) throws -> String {
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 180, height: 90, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(rect)
        let image = try XCTUnwrap(bitmap.makeImage())
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        return "data:image/png;base64," + data.base64EncodedString()
    }
}
