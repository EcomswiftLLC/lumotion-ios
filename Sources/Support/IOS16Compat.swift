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

extension View {
    /// `navigationDestination(item:)` (iOS 17), built on `isPresented` before that.
    @ViewBuilder
    func navigationDestinationCompat<Item: Hashable, Destination: View>(
        item: Binding<Item?>, @ViewBuilder destination: @escaping (Item) -> Destination) -> some View {
        if #available(iOS 17.0, *) {
            navigationDestination(item: item, destination: destination)
        } else {
            navigationDestination(isPresented: Binding(get: { item.wrappedValue != nil },
                                                       set: { if !$0 { item.wrappedValue = nil } })) {
                if let value = item.wrappedValue { destination(value) }
            }
        }
    }

    /// Bounce only when the content is larger than the scroll view (iOS 16.4 and later; older systems always bounce).
    @ViewBuilder
    func scrollBounceBasedOnSizeCompat() -> some View {
        if #available(iOS 16.4, *) {
            scrollBounceBehavior(.basedOnSize)
        } else {
            self
        }
    }
}

extension View {
    /// Lets horizontal strips draw outside the scroll view (iOS 17); earlier systems clip at its edge.
    @ViewBuilder
    func scrollClipDisabledCompat() -> some View {
        if #available(iOS 17.0, *) {
            scrollClipDisabled()
        } else {
            self
        }
    }

    @ViewBuilder
    func presentationCornerRadiusCompat(_ radius: CGFloat) -> some View {
        if #available(iOS 16.4, *) {
            presentationCornerRadius(radius)
        } else {
            self
        }
    }

    /// Keeps the content behind a sheet usable while the sheet is at medium height or lower (iOS 16.4 and later).
    @ViewBuilder
    func backgroundInteractionThroughMediumCompat() -> some View {
        if #available(iOS 16.4, *) {
            presentationBackgroundInteraction(.enabled(upThrough: .medium))
        } else {
            self
        }
    }
}

/// Picks the icon that exists on this system: some symbol names first shipped with iOS 17.
func symbolCompat(_ name: String, else older: String) -> String {
    if #available(iOS 17.0, *) { return name }
    return older
}
