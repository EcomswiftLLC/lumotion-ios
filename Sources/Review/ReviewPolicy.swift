import Foundation

/// Everything the review-prompt rule needs to know. A plain value, so the rule can be unit tested.
struct ReviewSnapshot: Equatable {
    var installDate: Date
    var sessionCount: Int
    var successfulExports: Int
    var lastAdDismissed: Date?
    var lastRequestDate: Date?
    var lastRequestVersion: String?
    var currentVersion: String
    var adOnScreen: Bool = false
    var shareSheetOnScreen: Bool = false
}

enum ReviewBlock: Equatable {
    case tooFewExports
    case tooSoonAfterInstall
    case adOnScreen
    case shareSheetOnScreen
    case adShownRecently(secondsLeft: TimeInterval)
    case alreadyAskedThisVersion
    case askedRecently
}

enum ReviewDecision: Equatable {
    case request
    case blocked(ReviewBlock)
}

/// The rule for Apple's review prompt. It is checked right after a save or share that succeeded. Apple decides whether
/// the prompt is actually shown, and applies its own limit on top.
enum ReviewPolicy {
    static let requiredExports = 3
    static let minDaysSinceInstall: Double = 2
    static let minSessionsSinceInstall = 3
    static let quietSecondsAfterAd: TimeInterval = 60
    static let minDaysBetweenRequests: Double = 120

    static func evaluate(_ s: ReviewSnapshot, now: Date = Date()) -> ReviewDecision {
        guard s.successfulExports >= requiredExports else { return .blocked(.tooFewExports) }
        let days = now.timeIntervalSince(s.installDate) / 86_400
        guard days >= minDaysSinceInstall || s.sessionCount >= minSessionsSinceInstall else { return .blocked(.tooSoonAfterInstall) }
        if s.adOnScreen { return .blocked(.adOnScreen) }
        if s.shareSheetOnScreen { return .blocked(.shareSheetOnScreen) }
        if s.lastRequestVersion == s.currentVersion { return .blocked(.alreadyAskedThisVersion) }
        if let last = s.lastRequestDate, now.timeIntervalSince(last) / 86_400 < minDaysBetweenRequests { return .blocked(.askedRecently) }
        if let ad = s.lastAdDismissed {
            let elapsed = now.timeIntervalSince(ad)
            if elapsed >= 0 && elapsed < quietSecondsAfterAd { return .blocked(.adShownRecently(secondsLeft: quietSecondsAfterAd - elapsed)) }
        }
        return .request
    }
}

/// Stores the counters in UserDefaults, on the device only.
final class ReviewTracker {
    static let shared = ReviewTracker()

    private let defaults: UserDefaults
    private enum Key {
        static let install = "lm.review.installDate"
        static let sessions = "lm.review.sessions"
        static let exports = "lm.review.exports"
        static let lastAd = "lm.review.lastAdDismissed"
        static let lastRequest = "lm.review.lastRequestDate"
        static let lastVersion = "lm.review.lastRequestVersion"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Key.install) == nil { defaults.set(Date(), forKey: Key.install) }
    }

    /// Call once per app launch.
    func recordSessionStart() { defaults.set(defaults.integer(forKey: Key.sessions) + 1, forKey: Key.sessions) }
    /// Call after a save or share finished successfully.
    func recordExportSuccess() { defaults.set(defaults.integer(forKey: Key.exports) + 1, forKey: Key.exports) }
    /// Call when a full-screen ad is closed (or fails while showing).
    func recordAdDismissed(at date: Date = Date()) { defaults.set(date, forKey: Key.lastAd) }
    func recordRequested(version: String, at date: Date = Date()) {
        defaults.set(date, forKey: Key.lastRequest)
        defaults.set(version, forKey: Key.lastVersion)
    }

    func snapshot(adOnScreen: Bool, shareSheetOnScreen: Bool, version: String = ReviewTracker.appVersion) -> ReviewSnapshot {
        ReviewSnapshot(
            installDate: (defaults.object(forKey: Key.install) as? Date) ?? Date(),
            sessionCount: defaults.integer(forKey: Key.sessions),
            successfulExports: defaults.integer(forKey: Key.exports),
            lastAdDismissed: defaults.object(forKey: Key.lastAd) as? Date,
            lastRequestDate: defaults.object(forKey: Key.lastRequest) as? Date,
            lastRequestVersion: defaults.string(forKey: Key.lastVersion),
            currentVersion: version,
            adOnScreen: adOnScreen,
            shareSheetOnScreen: shareSheetOnScreen
        )
    }

    static var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
    }
}
