#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

// The SwiftUI view members the shared atoms and composites call that
// SwiftCrossUI doesn't have, with the same shapes. Accessibility members set
// the GTK accessible properties AT-SPI reports (the UI tests find controls by
// identifier); the purely visual ones GTK can't draw are accepted as no-ops.

/// SwiftUI's `ViewModifier`: `body(content:)` wraps the modified view.
@MainActor
public protocol PHViewModifier {
    associatedtype Body: SwiftCrossUI.View
    typealias Content = SwiftCrossUI.AnyView
    @MainActor @SwiftCrossUI.ViewBuilder func body(content: Content) -> Body
}

extension SwiftCrossUI.View {
    public func modifier<Modifier: PHViewModifier>(_ modifier: Modifier) -> some SwiftCrossUI.View {
        PHModifiedContent(content: self, modifier: modifier)
    }
}

/// A view and the modifier applied to it, as one view in SwiftCrossUI's graph, so the
/// modifier's own `@PHState` and `@PHEnvironment` properties are updated and observed.
public struct PHModifiedContent<Content: SwiftCrossUI.View, Modifier: PHViewModifier>: SwiftCrossUI.View {
    let content: Content
    let modifier: Modifier
    let properties: PHNestedProperties

    init(content: Content, modifier: Modifier) {
        self.content = content
        self.modifier = modifier
        properties = PHNestedProperties(value: modifier)
    }

    public var body: some SwiftCrossUI.View {
        modifier.body(content: SwiftCrossUI.AnyView(content))
    }
}

/// The dynamic properties inside a value that isn't itself a view (a modifier): updated with the
/// view holding it, and observed through it.
public struct PHNestedProperties: ObservableProperty {
    let value: Any
    private let box = Box()

    private final class Box {
        var publisher = Publisher()
        var links: [ObjectIdentifier: SwiftCrossUI.Cancellable] = [:]
    }

    init(value: Any) {
        self.value = value
    }

    public var didChange: Publisher { box.publisher }

    public func update(with environment: EnvironmentValues, previousValue: PHNestedProperties?) {
        if let previousValue {
            box.publisher = previousValue.box.publisher
            box.links = previousValue.box.links
        }
        let previous = previousValue.map { Array(Mirror(reflecting: $0.value).children) } ?? []
        for (index, child) in Mirror(reflecting: value).children.enumerated() {
            guard let property = child.value as? any DynamicProperty else { continue }
            property.phUpdate(environment, previous: index < previous.count ? previous[index].value : nil)
            if let observable = property as? any ObservableProperty {
                let identifier = ObjectIdentifier(observable.didChange)
                if box.links[identifier] == nil {
                    box.links[identifier] = box.publisher.link(toUpstream: observable.didChange)
                }
            }
        }
    }
}

extension DynamicProperty {
    fileprivate func phUpdate(_ environment: EnvironmentValues, previous: Any?) {
        update(with: environment, previousValue: previous as? Self)
    }
}

/// A fill or foreground: on Linux always a color.
public struct PHAnyShapeStyle: Sendable {
    public let color: SwiftCrossUI.Color
    public init(_ color: SwiftCrossUI.Color) { self.color = color }
    public init(_ style: PHAnyShapeStyle) { self = style }
}

extension SwiftCrossUI.Color {
    public static var primary: SwiftCrossUI.Color { GTKAtomAppearance.color("primary") }
    public static var secondary: SwiftCrossUI.Color { GTKAtomAppearance.color("secondary") }
    public static var tertiary: SwiftCrossUI.Color { GTKAtomAppearance.color("tertiary") }
    public static var accentColor: SwiftCrossUI.Color { GTKAtomAppearance.color("accent") }
}

/// How an accessibility element treats its children.
public enum PHAccessibilityChildBehavior: Sendable { case contain, combine, ignore }

/// SwiftUI's accessibility traits, accepted on Linux.
public struct PHAccessibilityTraits: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let isButton = PHAccessibilityTraits(rawValue: 1)
    public static let isSelected = PHAccessibilityTraits(rawValue: 2)
    public static let isHeader = PHAccessibilityTraits(rawValue: 4)
    public static let isImage = PHAccessibilityTraits(rawValue: 8)
    public static let isStaticText = PHAccessibilityTraits(rawValue: 16)
    public static let isLink = PHAccessibilityTraits(rawValue: 32)
    public static let isModal = PHAccessibilityTraits(rawValue: 64)
    public static let updatesFrequently = PHAccessibilityTraits(rawValue: 128)
}

public enum PHTextSelectability: Sendable { case enabled, disabled }

extension SwiftCrossUI.View {
    public func foregroundStyle(_ color: SwiftCrossUI.Color) -> some SwiftCrossUI.View {
        foregroundColor(color)
    }

    public func foregroundStyle(_ style: PHAnyShapeStyle) -> some SwiftCrossUI.View {
        foregroundColor(style.color)
    }

    public func background<S: SwiftCrossUI.Shape>(_ color: SwiftCrossUI.Color, in shape: S) -> some SwiftCrossUI.View {
        background(shape.fill(color))
    }

    public func textSelection(_ selectability: PHTextSelectability) -> some SwiftCrossUI.View {
        textSelectionEnabled(selectability == .enabled)
    }

    /// The platform's hover tooltip.
    public func nativeHelp(_ text: String) -> some SwiftCrossUI.View {
        inspect(.afterUpdate) { widget in
            playhouse_set_tooltip_text(widget.widgetPointer, text)
            // As macOS's `help`, which is also the control's accessibility help.
            playhouse_gtk_set_accessible_help(widget.widgetPointer, text)
        }
    }

    public func accessibilityIdentifier(_ identifier: String) -> some SwiftCrossUI.View {
        inspect(.afterUpdate) { widget in playhouse_gtk_set_accessible_id(widget.widgetPointer, identifier) }
    }

    public func accessibilityLabel(_ label: String) -> some SwiftCrossUI.View {
        inspect(.afterUpdate) { widget in playhouse_gtk_set_accessible_label(widget.widgetPointer, label) }
    }

    public func accessibilityLabel(_ label: SwiftCrossUI.Text) -> some SwiftCrossUI.View {
        self
    }

    /// The value text, and the description too: AT-SPI shows a value only on a range widget
    /// (see `gtkAccessibleTexts`). As SwiftUI merges the modifiers of one view into one element,
    /// a value applied outside a view's own container (an atom's `if`/`else` wrapper) lands on the
    /// identified widget inside it (see `playhouse_gtk_accessible_target`).
    public func accessibilityValue(_ value: String) -> some SwiftCrossUI.View {
        inspect(.afterUpdate) { widget in
            let target = playhouse_gtk_accessible_target(widget.widgetPointer)
            playhouse_gtk_set_accessible_value(target, value)
            playhouse_gtk_set_accessible_description(target, value)
        }
    }

    /// The hint is help text: the description carries the value (see `accessibilityValue`), which
    /// a hint applied after it must not displace, as `gtkAccessibleTexts` does for atoms.
    public func accessibilityHint(_ hint: String) -> some SwiftCrossUI.View {
        inspect(.afterUpdate) { widget in playhouse_gtk_set_accessible_help(playhouse_gtk_accessible_target(widget.widgetPointer), hint) }
    }

    public func accessibilityElement(children: PHAccessibilityChildBehavior = .ignore) -> some SwiftCrossUI.View { self }
    /// The view and its subtree leave the accessibility tree while `hidden`, as on macOS (a plugin
    /// section with nothing to show, the chat sidebar kept alive behind an open task).
    public func accessibilityHidden(_ hidden: Bool) -> some SwiftCrossUI.View {
        inspect(.afterUpdate) { widget in playhouse_gtk_set_accessible_hidden(widget.widgetPointer, hidden ? 1 : 0) }
    }
    public func accessibilityAddTraits(_ traits: PHAccessibilityTraits) -> some SwiftCrossUI.View { self }
    public func accessibilityRemoveTraits(_ traits: PHAccessibilityTraits) -> some SwiftCrossUI.View { self }
    public func accessibilitySortPriority(_ priority: Double) -> some SwiftCrossUI.View { self }

    /// SwiftUI's `scaleEffect`; GTK lays the view out at its own size.
    public func scaleEffect(_ scale: Double) -> some SwiftCrossUI.View { self }

    public func buttonHoverPointer() -> some SwiftCrossUI.View {
        inspect(.afterUpdate) { widget in gtk_widget_set_cursor_from_name(widget.widgetPointer, "pointer") }
    }

    public func plainButtonHoverPointer() -> some SwiftCrossUI.View { buttonHoverPointer() }

    /// Escape on the focused view.
    public func onExitCommand(perform action: @escaping () -> Void) -> some SwiftCrossUI.View { self }
}

/// SwiftUI's `Grid`: rows of cells. GTK lays it out as a column of rows.
public struct PHGrid<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    private let spacing: Int?
    private let content: Content

    public init(alignment: PHAlignment = .center, horizontalSpacing: Double? = nil, verticalSpacing: Double? = nil, @SwiftCrossUI.ViewBuilder content: () -> Content) {
        spacing = verticalSpacing.map { Int($0.rounded()) }
        self.content = content()
    }

    public var body: some SwiftCrossUI.View {
        SwiftCrossUI.VStack(alignment: .leading, spacing: spacing) { content }
    }
}

public struct PHGridRow<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    private let content: Content

    public init(alignment: PHVerticalAlignment? = nil, @SwiftCrossUI.ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some SwiftCrossUI.View {
        SwiftCrossUI.HStack(alignment: .top, spacing: 12) { content }
    }
}

extension PHAlignment {
    /// SwiftUI's first-text-baseline alignment; GTK aligns rows at their tops.
    public static var leadingFirstTextBaseline: PHAlignment { .topLeading }
}
#endif

#if os(Linux)
extension SwiftCrossUI.State {
    /// SwiftUI's older spelling of `init(wrappedValue:)`.
    public init(initialValue: Value) {
        self.init(wrappedValue: initialValue)
    }
}
#endif

#if os(Linux)
private func phSpacing(_ value: CGFloat?) -> Int? { value.map { Int(Double($0).rounded()) } }

extension SwiftCrossUI.VStack {
    /// SwiftUI's fractional spacing, rounded to GTK's whole pixels.
    public init(alignment: HorizontalAlignment = .center, spacing: CGFloat?, @SwiftCrossUI.ViewBuilder content: () -> Content) {
        self.init(alignment: alignment, spacing: phSpacing(spacing), content: content)
    }
}

extension SwiftCrossUI.HStack {
    public init(alignment: VerticalAlignment = .center, spacing: CGFloat?, @SwiftCrossUI.ViewBuilder content: () -> Content) {
        self.init(alignment: alignment, spacing: phSpacing(spacing), content)
    }
}

extension SwiftCrossUI.Text {
    /// SwiftUI's unlocalized text.
    public init(verbatim string: String) {
        self.init(string)
    }
}
#endif

#if os(Linux)
@MainActor
package func phInputSource() -> String { "gtk_activation" }

/// GTK activations don't expose their event here, so callers fall back to when they handle it.
@MainActor
package func phInputEventTime() -> TimeInterval? { nil }

@MainActor
package func phDoubleClickInterval() -> TimeInterval { 0.4 }

@MainActor
package func phDiagnosticWindow() -> String? { nil }
public typealias PHTextAlignment = SwiftCrossUI.HorizontalAlignment

/// SwiftUI's `Image` for a Playhouse icon: its bundled glyph, sized and colored by the environment.
public struct PHImage: SwiftCrossUI.View {
    private let icon: PHIcon
    private let size: Double?

    public init(icon: PHIcon, size: Double? = nil) {
        self.icon = icon
        self.size = size
    }

    public var body: some SwiftCrossUI.View {
        PHGtkSymbol(name: icon, size: size, color: nil, inheritsStyle: true)
    }
}

extension SwiftCrossUI.Shape {
    public func strokeBorder(_ color: SwiftCrossUI.Color, lineWidth: Double = 1) -> some SwiftCrossUI.StyledShape {
        stroke(color, style: StrokeStyle(width: lineWidth))
    }

    public func fill(_ style: PHAnyShapeStyle) -> some SwiftCrossUI.StyledShape {
        fill(style.color)
    }
}

extension SwiftCrossUI.Text {
    /// SwiftUI's styled text; GTK labels show its characters.
    public init(_ attributed: AttributedString) {
        self.init(String(attributed.characters))
    }
}

extension SwiftCrossUI.View {
    public func padding(_ amount: CGFloat) -> some SwiftCrossUI.View {
        padding(Int(Double(amount).rounded()))
    }

    public func padding(_ edges: SwiftCrossUI.Edge.Set, _ amount: CGFloat) -> some SwiftCrossUI.View {
        padding(edges, Int(Double(amount).rounded()))
    }
}

extension PHPlatformFont.Weight {
    public static var black: Self { .bold }
    public static var heavy: Self { .bold }
    public static var light: Self { .regular }
}

extension NSString {
    /// The width and height GTK's default font gives the string at the attributes' font size, as
    /// an estimate for layout that AppKit measures exactly.
    public func size(withAttributes attributes: [NSAttributedString.Key: Any]?) -> CGSize {
        let font = attributes?[.font] as? PHPlatformFont
        let size = Double(font?.pointSize ?? 13)
        return CGSize(width: Double(length) * size * (font?.isMonospaced == true ? 0.6 : 0.55), height: size * 1.2)
    }
}
#endif

#if os(Linux)
extension SwiftCrossUI.View {
    /// SwiftUI's single-view overlay.
    public func overlay<Overlay: SwiftCrossUI.View>(_ overlay: Overlay, alignment: PHAlignment = .center) -> some SwiftCrossUI.View {
        self.overlay(alignment: alignment) { overlay }
    }

    /// Clips to a rounded rectangle's corners; other shapes leave the view unclipped.
    public func clipShape<S: SwiftCrossUI.Shape>(_ shape: S) -> some SwiftCrossUI.View {
        inspect(.afterUpdate) { widget in playhouse_mark_clips(widget.widgetPointer) }
    }
}
#endif

#if os(Linux)
public enum PHScrollIndicatorVisibility: Sendable { case automatic, visible, hidden, never }

extension SwiftCrossUI.View {
    /// As on macOS, the enclosing scroll view's overlay scrollbars stay shown while the pointer
    /// is over it, rather than fading out once the pointer rests, and hide when it leaves.
    public func hoverRevealScrollers() -> some SwiftCrossUI.View {
        inspectedNode(self) { widget in playhouse_gtk_hover_reveal_scrollers(widget.widgetPointer) }
    }
    public func scrollIndicators(_ visibility: PHScrollIndicatorVisibility) -> some SwiftCrossUI.View {
        environment(\.phGtkScrollIndicators, visibility)
    }
    public func defaultScrollAnchor(_ anchor: PHUnitPoint?) -> some SwiftCrossUI.View {
        environment(\.phGtkInitialScrollAnchor, anchor.map { Double($0.y) })
    }
}
#endif

#if os(Linux)
/// A shape a composite defines by its path, used to clip (`clipShape`); GTK clips to the bounds.
public protocol PHShape {
    func path(in rect: CGRect) -> PHPath
}

public struct PHPath {
    public let rect: CGRect
    public init(_ rect: CGRect) { self.rect = rect }
}

public enum PHScrollAnchorRole: Sendable { case alignment, initialOffset, sizeChanges }
public enum PHScrollContentBackgroundVisibility: Sendable { case automatic, visible, hidden }

extension SwiftCrossUI.View {
    /// GTK clips only to a widget's bounds, so a shape inside them clips to the bounds, and a
    /// shape reaching past them (the chat sidebar's clip widened for its Skills page) doesn't clip
    /// at all, rather than cutting off what it was meant to reveal.
    public func clipShape<S: PHShape>(_ shape: S) -> some SwiftCrossUI.View {
        inspect(.afterUpdate) { widget in
            var width: Int32 = -1, height: Int32 = -1
            playhouse_widget_size_request(widget.widgetPointer, &width, &height)
            let bounds = CGRect(x: 0, y: 0, width: Double(max(0, width)), height: Double(max(0, height)))
            let clip = shape.path(in: bounds).rect
            let reachesPast = width >= 0 && height >= 0
                && (clip.minX < bounds.minX - 0.5 || clip.minY < bounds.minY - 0.5
                    || clip.maxX > bounds.maxX + 0.5 || clip.maxY > bounds.maxY + 0.5)
            if reachesPast { playhouse_unmark_shape_clips(widget.widgetPointer) } else { playhouse_mark_shape_clips(widget.widgetPointer) }
        }
    }

    public func offset(x: CGFloat = 0, y: CGFloat = 0) -> some SwiftCrossUI.View {
        phOffset(x: Double(x), y: Double(y))
    }

    public func defaultScrollAnchor(_ anchor: PHUnitPoint?, for role: PHScrollAnchorRole) -> some SwiftCrossUI.View { self }
    public func scrollContentBackground(_ visibility: PHScrollContentBackgroundVisibility) -> some SwiftCrossUI.View { self }
}
#endif

#if os(Linux)
extension SwiftCrossUI.Binding {
    /// A binding that always reads `value` and ignores writes.
    public static func constant(_ value: Value) -> Binding<Value> {
        Binding(get: { value }, set: { _ in })
    }
}
#endif

#if os(Linux)
extension SwiftCrossUI.View {
    /// Keeps the view's space but draws nothing.
    public func hidden() -> some SwiftCrossUI.View { opacity(0) }

    /// Centers the view on the point, in its parent's space, as SwiftUI's `position` does; the point
    /// may lie outside the parent (the transcript's selection actions sit above the selected line).
    public func position(x: CGFloat, y: CGFloat) -> some SwiftCrossUI.View {
        PHOffsetView(body: self, x: Double(x), y: Double(y), centered: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
#endif
