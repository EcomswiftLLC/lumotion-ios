import XCTest
@testable import Lumotion

/// Writes short loops of the water and sky presets on the bundled photos to build/engine-frames/clips, for review.
/// Skipped unless LM_PERF=1.
final class ClipTests: XCTestCase {
    func testWriteClips() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LM_PERF"] == "1")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("build/engine-frames/clips", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pairs = [("waterfall", "waterfall"), ("ocean-waves", "ocean-waves"), ("sky-clouds", "clouds-drift"), ("sunset-lake", "ocean-waves"), ("flowers-field", "wind-in-hair")]
        for (photoName, preset) in pairs {
            let photo = try XCTUnwrap(SampleLibrary.image(named: photoName, maxPixel: 1600), photoName)
            let base = Project.new(title: "Clip", kind: .still, fileName: "source.jpg", pixelWidth: photo.width, pixelHeight: photo.height)
            let project = PresetLibrary.apply(preset, to: base)
            let url = try await Exporter(project: project, assets: SourceAssets(still: photo)).exportMP4(codec: .h264, size: .p720)
            let destination = folder.appendingPathComponent("\(photoName)_\(preset).mp4")
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: url, to: destination)
        }
    }
}
