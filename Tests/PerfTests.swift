import XCTest
@testable import Lumotion

/// Timings of the slow paths with a 12 megapixel photo, printed as "PERF name milliseconds".
/// Skipped unless LM_PERF=1. Run it with an optimised build (.github/workflows/perf.yml).
final class PerfTests: XCTestCase {
    private func report(_ name: String, _ seconds: Double) {
        print(String(format: "PERF %@ %.0f", name, seconds * 1000))
    }

    @discardableResult
    private func time<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        let start = Date()
        let value = try body()
        report(name, Date().timeIntervalSince(start))
        return value
    }

    func testTimings() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LM_PERF"] == "1")
        let original = Fixture.photo(width: 4032, height: 3024)
        let data = try XCTUnwrap(ProjectStore.encode(original, type: "public.jpeg", quality: 0.9))
        let store = ProjectStore(rootURL: Fixture.tempFolder(self))

        let photo = try XCTUnwrap(time("import-decode") { MediaLoader.decodePhoto(data, name: "Photo") })
        let made = try time("import-create") { try store.createPhotoProject(image: photo.image, originalData: photo.data, title: nil, writeInBackground: true) }
        let assets = made.assets
        time("photo-copy-finished") { store.waitForPendingWrites() }
        time("first-frame") { _ = RenderEngine(project: made.project, assets: assets).previewFrame(time: 0) }

        time("thumbnails-presets") {
            let small = assets.sizedForThumbnails(longEdge: 480)
            for preset in PresetLibrary.all {
                let engine = RenderEngine(project: PresetLibrary.apply(preset.id, to: made.project), assets: small)
                _ = engine.renderFrame(time: 0, quality: RenderQuality(longEdge: 180))
            }
        }

        for preset in PresetLibrary.all {
            let engine = RenderEngine(project: PresetLibrary.apply(preset.id, to: made.project), assets: assets)
            time("cold720-\(preset.id)") { _ = engine.renderFrame(time: 0, quality: .preview) }
            let start = Date()
            for i in 1...8 { _ = engine.renderFrame(time: Double(i) * 0.13, quality: .preview) }
            report("warm720-\(preset.id)", Date().timeIntervalSince(start) / 8)
        }

        let waterfall = PresetLibrary.apply("waterfall", to: made.project)
        defer { Exporter.lanesForTesting = nil }
        for _ in 0..<3 {
            for lanes in [1, 3] {
                Exporter.lanesForTesting = lanes
                let exporter = Exporter(project: waterfall, assets: assets)
                let start = Date()
                let url = try await exporter.exportMP4(codec: .h264, size: .p1080)
                report("export1080-waterfall-lanes\(lanes)", Date().timeIntervalSince(start))
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
