import SwiftUI
import UIKit

/// Settings, Report an ad: anyone can report an ad that is inappropriate or not right for their age. The row opens an
/// email to support. When this device cannot open an email, an alert shows the address with a Copy address button, so
/// tapping the row always does something.
enum AdReport {
    static let title = "Report an ad"
    static let address = "support@ecomswiftllc.com"
    static let subject = "Report an ad (Lumotion)"
    static let body = "What did the ad show? Please also tell us roughly when you saw it. A screenshot helps if you have one.\n\n"

    /// mailto:support@ecomswiftllc.com with the subject and body filled in.
    static var mailURL: URL {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = address
        parts.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: body)]
        return parts.url ?? URL(string: "mailto:\(address)")!
    }
}

/// The Report an ad row's button. The caller supplies the row label so it matches the other Settings rows.
struct ReportAdButton<Label: View>: View {
    @Environment(\.openURL) private var openURL
    @State private var showAddress = false
    private let label: Label

    init(@ViewBuilder label: () -> Label) {
        self.label = label()
    }

    var body: some View {
        Button {
            openURL(AdReport.mailURL) { accepted in
                if !accepted { showAddress = true }
            }
        } label: {
            label
        }
        .accessibilityIdentifier("settings.reportAd")
        .accessibilityHint(Text("Opens an email to report an ad"))
        .alert(AdReport.title, isPresented: $showAddress) {
            Button("Copy address") { UIPasteboard.general.string = AdReport.address }
            Button("OK", role: .cancel) {}
        } message: {
            Text("This device could not open an email. Write to \(AdReport.address) and tell us what the ad showed.")
        }
    }
}
