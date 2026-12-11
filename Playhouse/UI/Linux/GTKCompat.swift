#if os(Linux) && canImport(SwiftCrossUI)
import Foundation
import SwiftCrossUI

// The rest of PlayhouseUI's SwiftUI-shaped names over SwiftCrossUI, so the
// shared atoms and composites compile on Linux. Where SwiftCrossUI has the
// same type it is aliased; the modifiers it lacks are shimmed below, either
// with GTK behavior or as no-ops where GTK has no equivalent.

public typealias PHText = SwiftCrossUI.Text
public typealias PHEmptyView = SwiftCrossUI.EmptyView
public typealias PHGroup<Content: SwiftCrossUI.View> = SwiftCrossUI.Group<Content>
public typealias PHHStack<Content: SwiftCrossUI.View> = SwiftCrossUI.HStack<Content>
public typealias PHZStack<Content: SwiftCrossUI.View> = SwiftCrossUI.ZStack<Content>
public typealias PHLazyVStack = SwiftCrossUI.LazyVStack
public typealias PHScrollView<Content: SwiftCrossUI.View> = SwiftCrossUI.ScrollView<Content>
public typealias PHHorizontalAlignment = SwiftCrossUI.HorizontalAlignment
public typealias PHVerticalAlignment = SwiftCrossUI.VerticalAlignment
public typealias PHEdge = SwiftCrossUI.Edge
public typealias PHUnitPoint = SwiftCrossUI.UnitPoint
public typealias PHAngle = SwiftCrossUI.Angle
public typealias PHFont = SwiftCrossUI.Font
public typealias PHColorScheme = SwiftCrossUI.ColorScheme
public typealias PHInsettableShape = SwiftCrossUI.InsettableShape
public typealias PHRectangle = SwiftCrossUI.Rectangle
public typealias PHRoundedRectangle = SwiftCrossUI.RoundedRectangle
public typealias PHCircle = SwiftCrossUI.Circle
public typealias PHCapsule = SwiftCrossUI.Capsule
public typealias PHStrokeStyle = SwiftCrossUI.StrokeStyle
public typealias PHLinearGradient = SwiftCrossUI.LinearGradient
public typealias PHGradient = SwiftCrossUI.Gradient
public typealias PHAnimation = SwiftCrossUI.Animation
public typealias PHEnvironmentValues = SwiftCrossUI.EnvironmentValues
public typealias PHEnvironmentKey = SwiftCrossUI.EnvironmentKey
public typealias PHOpenURLAction = SwiftCrossUI.OpenURLAction
public typealias PHToggle = SwiftCrossUI.Toggle
public typealias PHSlider = SwiftCrossUI.Slider

/// Runs `body`. GTK has no implicit animation transaction, so the changes apply at once.
@discardableResult
public func phWithAnimation<Result>(_ animation: PHAnimation? = .default, _ body: () throws -> Result) rethrows -> Result {
    try body()
}

extension PHRoundedRectangle {
    /// GTK draws circular corners; continuous corners fall back to them.
    public static func phContinuous(cornerRadius: Double) -> PHRoundedRectangle {
        PHRoundedRectangle(cornerRadius: cornerRadius)
    }
}

extension SwiftCrossUI.Color {
    /// The color an atom prop names, as the Linux atoms draw it.
    package static func atom(_ name: String?) -> SwiftCrossUI.Color {
        GTKAtomAppearance.color(name)
    }
}

extension SwiftCrossUI.View {
    /// Moves the view by the offsets without changing its layout, as SwiftUI's `offset` does.
    /// `escapes` lets it draw and take the pointer outside its parent's bounds, which
    /// SwiftCrossUI's containers otherwise clip to; escaping content takes no room, and
    /// `anchor` (fractions of its size) is the point of it placed at the view's position.
    public func phOffset(x: Double = 0, y: Double = 0, escapes: Bool = false, anchor: (x: Double, y: Double) = (0, 0)) -> some SwiftCrossUI.View {
        PHOffsetView(body: self, x: x, y: y, escapes: escapes, anchor: anchor)
    }

    /// Tells `action` when the pointer enters (true) and leaves (false) the view.
    public func phOnHover(perform action: @escaping (Bool) -> Void) -> some SwiftCrossUI.View {
        onHover(perform: action)
    }

    /// GTK draws no drop shadows here; the view is unchanged.
    public func phShadow(color: SwiftCrossUI.Color = .black, radius: Double, x: Double = 0, y: Double = 0) -> some SwiftCrossUI.View {
        self
    }

    /// A translucent material behind the view, drawn as its opaque window color.
    public func phMaterialBackground(_ material: PHMaterial) -> some SwiftCrossUI.View {
        background(GTKAtomAppearance.color("window"))
    }

    /// Runs `action` with the old and new value whenever `value` changes, as SwiftUI's two-value `onChange` does.
    public func onChange<Value: Equatable>(
        of value: Value, initial: Bool = false, _ action: @escaping (_ oldValue: Value, _ newValue: Value) -> Void
    ) -> some SwiftCrossUI.View {
        PHOnChangeOldNew(content: self, value: value, initial: initial, action: action)
    }

    /// Rebuilds the view whenever `id` changes, as SwiftUI's `id` gives a view a new identity.
    public func id<ID: Hashable>(_ id: ID) -> some SwiftCrossUI.View {
        // A one-element ForEach keyed by `id` rebuilds the view when `id` changes; the ZStack
        // gives it a container, as a bare ForEach outside a stack has none.
        PHIdentityView(identity: AnyHashable(id), body: TupleView1(self))
    }

    /// GTK has no z-ordering inside a stack; later children already draw on top.
    public func zIndex(_ value: Double) -> some SwiftCrossUI.View { self }

    /// GTK has no view transitions; inserted views appear at once.
    public func transition(_ transition: PHTransition) -> some SwiftCrossUI.View { self }

    /// GTK skips a non-targetable widget and its children when picking a pointer target.
    public func allowsHitTesting(_ enabled: Bool) -> some SwiftCrossUI.View {
        PHHitTestingView(body: TupleView1(self), enabled: enabled)
    }

    /// GTK draws without implicit animations.
    public func animation(_ animation: PHAnimation?) -> some SwiftCrossUI.View { self }

    /// Clipping is GTK's default for these widgets.
    public func clipped() -> some SwiftCrossUI.View { self }

    /// SwiftUI's content shape only widens hit testing; GTK widgets already take their bounds.
    public func contentShape<S: SwiftCrossUI.Shape>(_ shape: S) -> some SwiftCrossUI.View { self }
}

/// SwiftUI's transitions, accepted and ignored on Linux.
public struct PHTransition: Sendable {
    public static let opacity = PHTransition()
    public static let identity = PHTransition()
    public static let scale = PHTransition()
    public static func move(edge: PHEdge) -> PHTransition { PHTransition() }
    public static func asymmetric(insertion: PHTransition, removal: PHTransition) -> PHTransition { PHTransition() }
    public static func push(from edge: PHEdge) -> PHTransition { PHTransition() }
    public static func scale(scale: Double, anchor: PHUnitPoint = .center) -> PHTransition { PHTransition() }
    public func combined(with other: PHTransition) -> PHTransition { self }
    public func animation(_ animation: PHAnimation?) -> PHTransition { self }
}

private struct PHOnChangeOldNew<Content: SwiftCrossUI.View, Value: Equatable>: SwiftCrossUI.View {
    let content: Content
    let value: Value
    let initial: Bool
    let action: (Value, Value) -> Void
    @State private var previous = PHPreviousValue<Value>()

    var body: some SwiftCrossUI.View {
        content.onChange(of: value, initial: initial) {
            let old = previous.value ?? value
            previous.value = value
            action(old, value)
        }
        .onAppear {
            if previous.value == nil { previous.value = value }
        }
    }
}

/// A reference cell, so remembering the last value doesn't itself trigger an update.
private final class PHPreviousValue<Value> {
    var value: Value?
}
#endif
