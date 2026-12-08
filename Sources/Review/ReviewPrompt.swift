import SwiftUI
import StoreKit

/// Asks for Apple's review prompt after a save or share that succeeded, when `ReviewPolicy` allows it.
/// There is no button for it and no question of our own before it.
private struct ReviewPromptModifier: ViewModifier {
    /// Goes up by one after each successful save or share on this screen.
    let successes: Int
    let shareSheetOnScreen: Bool

    @Environment(\.requestReview) private var requestReview
    @State private var pending: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onChangeCompat(of: successes) { old, new in
                if new > old { consider() }
            }
            .onChangeCompat(of: shareSheetOnScreen) { _, showing in
                if showing { pending?.cancel() }
            }
            .onDisappear { pending?.cancel() }
    }

    /// If only a recent ad stands in the way, waits for the quiet time to pass while the same screen is still open.
    private func consider() {
        pending?.cancel()
        let ask = requestReview
        pending = Task { @MainActor in
            // Let the result be seen first.
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            for _ in 0..<3 {
                guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
                let snapshot = ReviewTracker.shared.snapshot(adOnScreen: RewardedGate.shared.isAdOnScreen,
                                                             shareSheetOnScreen: false)
                switch ReviewPolicy.evaluate(snapshot) {
                case .request:
                    ReviewTracker.shared.recordRequested(version: snapshot.currentVersion)
                    ask()
                    return
                case .blocked(.adShownRecently(let left)):
                    try? await Task.sleep(nanoseconds: UInt64((left + 0.5) * 1_000_000_000))
                case .blocked:
                    return
                }
            }
        }
    }
}

extension View {
    func reviewPrompt(after successes: Int, shareSheetOnScreen: Bool = false) -> some View {
        modifier(ReviewPromptModifier(successes: successes, shareSheetOnScreen: shareSheetOnScreen))
    }
}
