import AppKit
@testable import KeybowKit
import XCTest

/// A key that opens an app shows the app's own icon, drawn square as PNG so
/// the tree keeps it as an ordinary image file.
final class AppIconTests: XCTestCase {
    private func image(width: Int, height: Int) -> NSImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return NSImage(cgImage: context.makeImage()!, size: NSSize(width: width, height: height))
    }

    private func checked(_ data: Data) throws -> NSBitmapImageRep {
        XCTAssertEqual(Array(data.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], "a PNG")
        return try XCTUnwrap(NSBitmapImageRep(data: data))
    }

    func testAnImageIsDrawnSquareAsPNG() throws {
        let rep = try checked(AppIcon.png(for: image(width: 40, height: 20), size: 96))
        XCTAssertEqual(rep.pixelsWide, 96)
        XCTAssertEqual(rep.pixelsHigh, 96)
        XCTAssertTrue(rep.hasAlpha, "app icons have transparent corners")
        let centre = try XCTUnwrap(rep.colorAt(x: 48, y: 48)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(centre.blueComponent, 0.6, "the picture is drawn, not left blank")
        XCTAssertLessThan(centre.redComponent, 0.4)
    }

    func testAnAppGivesItsOwnIcon() throws {
        let path = "/System/Applications/Utilities/Terminal.app"
        guard FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("Terminal isn't installed here")
        }
        let rep = try checked(AppIcon.png(forAppAt: URL(fileURLWithPath: path), size: 64))
        XCTAssertEqual(rep.pixelsWide, 64)
        XCTAssertEqual(rep.pixelsHigh, 64)
        let centre = try XCTUnwrap(rep.colorAt(x: 32, y: 32)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(centre.alphaComponent, 0.5, "the app's icon is drawn")
    }

    func testTheAppsOwnIconFileIsAFallback() throws {
        let url = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("Calculator isn't installed here")
        }
        XCTAssertNotNil(AppIcon.bundledIcon(forAppAt: url), "AppIcon.icns")
    }

    func testAnEmptyPictureIsBlank() {
        XCTAssertTrue(AppIcon.isBlank(NSImage(size: NSSize(width: 32, height: 32))))
        XCTAssertFalse(AppIcon.isBlank(image(width: 32, height: 32)))
    }

    func testAMissingAppHasNoIcon() {
        let missing = URL(fileURLWithPath: "/Applications/No Such App \(UUID().uuidString).app")
        XCTAssertThrowsError(try AppIcon.png(forAppAt: missing))
    }
}
