import XCTest
@testable import Lumotion

final class AdReportTests: XCTestCase {
    func testReportAdOpensAnEmailToSupport() {
        XCTAssertEqual(AdReport.title, "Report an ad")
        XCTAssertEqual(AdReport.address, "support@ecomswiftllc.com")
        let url = AdReport.mailURL
        XCTAssertEqual(url.scheme, "mailto")
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        XCTAssertEqual(parts?.path, AdReport.address)
        XCTAssertEqual(parts?.queryItems?.first { $0.name == "subject" }?.value, AdReport.subject)
        XCTAssertEqual(parts?.queryItems?.first { $0.name == "body" }?.value, AdReport.body)
    }
}
