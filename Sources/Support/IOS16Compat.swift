import SwiftUI

/// The iOS 17 shape of `onChange`, also available on iOS 16.
extension View {
    @ViewBuilder
    func onChangeCompat<V: Equatable>(of value: V, initial: Bool = false, _ action: @escaping () -> Void) -> some View {
        if #available(iOS 17.0, *) {
            onChange(of: value, initial: initial) { action() }
        } else {
            onChange(of: value) { _ in action() }
                .modifier(InitialChangeAction(enabled: initial, action: action))
        }
    }

    @ViewBuilder
    func onChangeCompat<V: Equatable>(of value: V, initial: Bool = false,
                                      _ action: @escaping (_ oldValue: V, _ newValue: V) -> Void) -> some View {
        if #available(iOS 17.0, *) {
            onChange(of: value, initial: initial) { oldValue, newValue in action(oldValue, newValue) }
        } else {
            // The captured `value` is the one from the previous render, which is the old value.
            onChange(of: value) { [value] newValue in action(value, newValue) }
                .modifier(InitialChangeAction(enabled: initial) { action(value, value) })
        }
    }
}

/// Runs the action once when the view first appears (the `initial: true` behaviour before iOS 17).
private struct InitialChangeAction: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    @State private var didRun = false

    func body(content: Content) -> some View {
        content.onAppear {
            guard enabled, !didRun else { return }
            didRun = true
            action()
        }
    }
}
