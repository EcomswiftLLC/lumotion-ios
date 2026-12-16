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

    private func consider() {
        pending?.cancel()
        let ask = requestReview
        pending = Task { @MainActor in
            // Let the result be seen first.
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
            let snapshot = ReviewTracker.shared.snapshot(shareSheetOnScreen: false)
            guard ReviewPolicy.evaluate(snapshot) == .request else { return }
            ReviewTracker.shared.recordRequested(version: snapshot.currentVersion)
            ask()
        }
    }
}

extension View {
    func reviewPrompt(after successes: Int, shareSheetOnScreen: Bool = false) -> some View {
        modifier(ReviewPromptModifier(successes: successes, shareSheetOnScreen: shareSheetOnScreen))
    }
}
