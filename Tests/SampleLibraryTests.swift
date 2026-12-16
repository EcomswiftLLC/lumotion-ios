import XCTest
import UIKit
@testable import Lumotion

final class SampleLibraryTests: XCTestCase {
    /// Anything else showing up here, such as an app icon, is a bug.
    func testTheAppOffersExactlyTheShippedSamples() {
        XCTAssertEqual(SampleLibrary.availableNames(), [
            "waterfall", "ocean-waves", "sky-clouds", "forest-mist", "city-rain-night", "flowers-field",
            "snowy-trees", "sunset-lake", "dusk-fireflies", "mountain-valley", "candle-flame",
        ])
        XCTAssertEqual(SampleLibrary.availableVideoNames(), [
            "beach-waves", "candle-flame", "mossy-waterfall", "smoke-wisps", "steaming-cup",
        ])
        for name in SampleLibrary.availableNames() {
            XCTAssertNotNil(SampleLibrary.image(named: name, maxPixel: 100), "\(name) does not open")
        }
    }

    func testOtherPicturesInTheBundleAreNotSamples() throws {
        // A bundle shaped like the app's: listed samples beside an app icon and a stray picture.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("samples-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let list = #"{"photos":[{"file":"one.png"},{"file":"gone.png"}],"videos":[]}"#
        try Data(list.utf8).write(to: folder.appendingPathComponent("samples.json"))
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        for name in ["one.png", "AppIcon60x60@2x.png", "AppIcon76x76@2x~ipad.png", "stray.jpg", "clip.mp4"] {
            try picture.write(to: folder.appendingPathComponent(name))
        }
        let bundle = try XCTUnwrap(Bundle(path: folder.path))

        XCTAssertEqual(SampleLibrary.availableNames(bundle: bundle), ["one"])
        XCTAssertEqual(SampleLibrary.availableVideoNames(bundle: bundle), [])
        XCTAssertNotNil(SampleLibrary.image(named: "one", bundle: bundle))
        XCTAssertNil(SampleLibrary.image(named: "AppIcon60x60@2x", bundle: bundle))
        XCTAssertNil(SampleLibrary.image(named: "stray", bundle: bundle))
        XCTAssertNil(SampleLibrary.videoURL(named: "clip", bundle: bundle))
    }
}
