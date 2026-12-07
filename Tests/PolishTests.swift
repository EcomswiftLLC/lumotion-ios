import XCTest
@testable import Lumotion

/// Keeping people still, the working copy of large photos and the new project flag.
final class PolishTests: XCTestCase {
    private func flowing(width: Int = 160, height: Int = 120) -> Project {
        var p = Fixture.project(width: width, height: height)
        p.flowRegions = [FlowRegion(name: "All", strokes: [BrushStroke(points: [NPoint(0, 0.5), NPoint(1, 0.5)], radius: 0.6, feather: 0.2)],
                                    arrows: [FlowArrow(from: NPoint(0.2, 0.5), to: NPoint(0.8, 0.5))], speed: 1, strength: 0.8, softness: 0.4)]
        return p
    }

    /// A mask that is white in the left third of the photo.
    private func leftThird() -> MaskBuffer {
        let w = 160, h = 120
        var data = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<(w / 3) { data[y * w + x] = 255 } }
        return MaskBuffer(width: w, height: h, data: data)
    }

    func testPeopleStayStillWhileTheRestFlows() {
        var p = flowing()
        p.holdSubject = true
        var assets = SourceAssets(still: Fixture.photo())
        assets.peopleMask = leftThird()
        let engine = RenderEngine(project: p, assets: assets)
        let a = Fixture.rgba(Fixture.render(engine, time: 0.2, longEdge: 160))
        let b = Fixture.rgba(Fixture.render(engine, time: 0.9, longEdge: 160))
        XCTAssertLessThanOrEqual(Fixture.maxDiff(a, b, width: 160) { x, _ in x < 40 }, 1, "the held area moved")
        XCTAssertGreaterThan(Fixture.meanDiff(a, b, where: { x, _ in x > 80 }, width: 160), 1, "nothing flowed")
    }

    func testHoldingIsOffWithoutTheFlag() {
        var assets = SourceAssets(still: Fixture.photo())
        assets.peopleMask = leftThird()
        let engine = RenderEngine(project: flowing(), assets: assets)
        let a = Fixture.rgba(Fixture.render(engine, time: 0.2, longEdge: 160))
        let b = Fixture.rgba(Fixture.render(engine, time: 0.9, longEdge: 160))
        XCTAssertGreaterThan(Fixture.meanDiff(a, b, where: { x, _ in x < 40 }, width: 160), 1)
    }

    func testAProjectSavedEarlierDoesNotHoldPeople() throws {
        var p = Fixture.project()
        p.holdSubject = true
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any])
        object["holdSubject"] = nil
        let old = try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertFalse(old.holdSubject)
    }

    func testTheWorkingCopyLooksLikeTheFullPhoto() throws {
        let photo = Fixture.photo(width: 2400, height: 1800)
        let full = SourceAssets(still: photo)
        let withProxy = full.addingProxy()
        XCTAssertEqual(max(try XCTUnwrap(withProxy.proxy).width, try XCTUnwrap(withProxy.proxy).height), SourceAssets.proxyLongEdge)
        let project = Fixture.project(width: 2400, height: 1800)
        let a = Fixture.rgba(Fixture.render(RenderEngine(project: project, assets: full), time: 0, longEdge: 360))
        let b = Fixture.rgba(Fixture.render(RenderEngine(project: project, assets: withProxy), time: 0, longEdge: 360))
        XCTAssertLessThan(Fixture.meanDiff(a, b), 6)
        XCTAssertNil(SourceAssets(still: Fixture.photo()).addingProxy().proxy, "small photos need no copy")
    }

    func testRemovingAPresetLeavesAStillPhoto() {
        let applied = PresetLibrary.apply("waterfall", to: Fixture.project())
        let removed = PresetLibrary.remove(from: applied)
        XCTAssertTrue(removed.isMotionless)
        XCTAssertNil(removed.presetID)
        XCTAssertFalse(removed.holdSubject)
    }

    func testAProjectCreatedWithABackgroundWriteOpensAgain() throws {
        let store = ProjectStore(rootURL: Fixture.tempFolder(self))
        let made = try store.createPhotoProject(image: Fixture.photo(width: 800, height: 600), originalData: nil, title: nil, writeInBackground: true)
        let assets = try store.loadAssets(for: made.project)
        XCTAssertEqual(assets.still?.width, 800)
        XCTAssertFalse(store.photoWriteFailed(made.project.id))
    }

    func testExportDrawsFewerFramesAtOnceWhenTheyAreLarge() {
        let sixGB: UInt64 = 6 * 1024 * 1024 * 1024
        XCTAssertEqual(Exporter.renderLanes(width: 1920, height: 1440, memory: sixGB), 3)
        XCTAssertEqual(Exporter.renderLanes(width: 3840, height: 2880, memory: sixGB), 1)
        XCTAssertGreaterThanOrEqual(Exporter.renderLanes(width: 3840, height: 2880, memory: 1 << 30), 1)
    }

    func testAPlainPhotoIsMotionless() {
        XCTAssertTrue(Fixture.project().isMotionless)
        XCTAssertFalse(flowing().isMotionless)
        XCTAssertFalse(PresetLibrary.apply("snow-globe", to: Fixture.project()).isMotionless)
    }

    /// The whole-number sampler the effects use must give the colours of the plain one.
    func testFastSamplingMatchesPlainSampling() {
        let w = 17, h = 11
        let buffer = PixelBuffer(width: w, height: h)
        for i in 0..<buffer.byteCount { buffer.data[i] = UInt8(truncatingIfNeeded: hash3(i, 3, 5)) }
        var rng = SplitMix(seed: 9)
        for _ in 0..<2000 {
            let x = Float(rng.range(-2, Double(w) + 1)), y = Float(rng.range(-2, Double(h) + 1))
            let plain = bilinear(buffer.data, w, h, x, y)
            let fast = bilinear4(buffer.data, w, h, x, y)
            let packed = bilinearPixel(buffer.data, w, h, x, y)
            for (c, expected) in [plain.b, plain.g, plain.r, plain.a].enumerated() {
                XCTAssertEqual(fast[c], expected, accuracy: 2)
                XCTAssertEqual(Float((packed >> (8 * UInt32(c))) & 0xFF), fast[c])
            }
        }
        let exact = bilinearPixel(buffer.data, w, h, 5, 4)
        for c in 0..<4 { XCTAssertEqual(UInt8(truncatingIfNeeded: exact >> (8 * UInt32(c))), buffer.data[(4 * w + 5) * 4 + c]) }
    }
}
