import XCTest
@testable import Lumotion

final class ReviewPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(
        exports: Int = 3, sessions: Int = 3, installedDaysAgo: Double = 1,
        lastRequestDaysAgo: Double? = nil, lastVersion: String? = nil,
        sheetOnScreen: Bool = false
    ) -> ReviewSnapshot {
        ReviewSnapshot(
            installDate: now.addingTimeInterval(-installedDaysAgo * 86_400),
            sessionCount: sessions,
            successfulExports: exports,
            lastRequestDate: lastRequestDaysAgo.map { now.addingTimeInterval(-$0 * 86_400) },
            lastRequestVersion: lastVersion,
            currentVersion: "1.0",
            shareSheetOnScreen: sheetOnScreen
        )
    }

    func testRequestsAfterThirdSuccessfulExportOnThirdSession() {
        XCTAssertEqual(ReviewPolicy.evaluate(snapshot(), now: now), .request)
    }

    func testNeedsThreeExports() {
        XCTAssertEqual(ReviewPolicy.evaluate(snapshot(exports: 2), now: now), .blocked(.tooFewExports))
        XCTAssertEqual(ReviewPolicy.evaluate(snapshot(exports: 9), now: now), .request)
    }

    func testNeedsTwoDaysOrThreeSessions() {
        XCTAssertEqual(ReviewPolicy.evaluate(snapshot(sessions: 2, installedDaysAgo: 1.9), now: now), .blocked(.tooSoonAfterInstall))
        XCTAssertEqual(ReviewPolicy.evaluate(snapshot(sessions: 2, installedDaysAgo: 2.1), now: now), .request)
        XCTAssertEqual(ReviewPolicy.evaluate(snapshot(sessions: 3, installedDaysAgo: 0.1), now: now), .request)
    }

    func testNeverWhileTheShareSheetIsOnScreen() {
        XCTAssertEqual(ReviewPolicy.evaluate(snapshot(sheetOnScreen: true), now: now), .blocked(.shareSheetOnScreen))
    }

    func testOncePerVersionAndEvery120Days() {
        XCTAssertEqual(ReviewPolicy.evaluate(snapshot(lastRequestDaysAgo: 300, lastVersion: "1.0"), now: now), .blocked(.alreadyAskedThisVersion))
        XCTAssertEqual(ReviewPolicy.evaluate(snapshot(lastRequestDaysAgo: 119, lastVersion: "0.9"), now: now), .blocked(.askedRecently))
        XCTAssertEqual(ReviewPolicy.evaluate(snapshot(lastRequestDaysAgo: 121, lastVersion: "0.9"), now: now), .request)
    }

    func testTrackerCountsAndStoresTheCounters() {
        let suite = "lm.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let tracker = ReviewTracker(defaults: defaults)
        tracker.recordSessionStart()
        tracker.recordSessionStart()
        tracker.recordExportSuccess()
        tracker.recordRequested(version: "1.0", at: now)
        let s = tracker.snapshot(shareSheetOnScreen: false, version: "1.0")
        XCTAssertEqual(s.sessionCount, 2)
        XCTAssertEqual(s.successfulExports, 1)
        XCTAssertEqual(s.lastRequestVersion, "1.0")
    }

    @MainActor
    func testOnlyACompletedSaveOrShareCounts() {
        let coordinator = ExportCoordinator()
        coordinator.shareURL = URL(fileURLWithPath: "/tmp/loop.mp4")
        coordinator.sheetFinished(completed: false)
        XCTAssertEqual(coordinator.successes, 0)
        XCTAssertNil(coordinator.shareURL)
        coordinator.filesURL = URL(fileURLWithPath: "/tmp/loop.mp4")
        coordinator.sheetFinished(completed: true)
        XCTAssertEqual(coordinator.successes, 1)
        XCTAssertNil(coordinator.filesURL)
    }
}
