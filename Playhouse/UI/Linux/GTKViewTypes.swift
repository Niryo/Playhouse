#if os(Linux) && canImport(SwiftCrossUI)
import SwiftCrossUI

public typealias PHView = SwiftCrossUI.View
public typealias PHAnyView = SwiftCrossUI.AnyView
public typealias PHViewBuilder = SwiftCrossUI.ViewBuilder
public typealias PHSpacer = SwiftCrossUI.Spacer
public typealias PHState<Value> = SwiftCrossUI.State<Value>
public typealias PHBinding<Value> = SwiftCrossUI.Binding<Value>
public typealias PHFocusState<Value: Hashable> = SwiftCrossUI.FocusState<Value>
public typealias PHForEach<Data: Collection, ID: Hashable, Content: PHView> = SwiftCrossUI.ForEach<Data, ID, Content>
/// A composite a custom layout (`PHLayout`) sees through to its body's views, as SwiftUI's
/// layouts see through every composite. SwiftCrossUI sees through only its own tuples, groups,
/// conditionals, `ForEach` and `AnyView`, so a composite whose body is one of them and whose
/// views the layout must place one by one adopts it.
public typealias PHLayoutTransparent = SwiftCrossUI.FlatLayoutTransparent
public typealias PHTextField = SwiftCrossUI.TextField
public typealias PHSecureField = SwiftCrossUI.SecureField
public typealias PHDivider = SwiftCrossUI.Divider
public typealias PHVStack<Content: SwiftCrossUI.View> = SwiftCrossUI.VStack<Content>
public typealias PHColor = SwiftCrossUI.Color
public typealias PHAlignment = SwiftCrossUI.Alignment
public typealias PHEdgeInsets = SwiftCrossUI.EdgeInsets
#endif
