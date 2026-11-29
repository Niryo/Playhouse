#if os(Linux) && canImport(SwiftCrossUI)
import SwiftCrossUI

public typealias PHView = SwiftCrossUI.View
public typealias PHAnyView = SwiftCrossUI.AnyView
public typealias PHViewBuilder = SwiftCrossUI.ViewBuilder
public typealias PHSpacer = SwiftCrossUI.Spacer
public typealias PHState<Value> = SwiftCrossUI.State<Value>
public typealias PHBinding<Value> = SwiftCrossUI.Binding<Value>
public typealias PHFocusState<Value: Hashable> = SwiftCrossUI.FocusState<Value>
public typealias PHEnvironment<Value> = SwiftCrossUI.Environment<Value>
public typealias PHForEach<Data: Collection, ID: Hashable, Content: PHView> = SwiftCrossUI.ForEach<Data, ID, Content>
public typealias PHTextField = SwiftCrossUI.TextField
public typealias PHSecureField = SwiftCrossUI.SecureField
public typealias PHDivider = SwiftCrossUI.Divider
public typealias PHVStack<Content: SwiftCrossUI.View> = SwiftCrossUI.VStack<Content>
public typealias PHColor = SwiftCrossUI.Color
public typealias PHAlignment = SwiftCrossUI.Alignment
public typealias PHEdgeInsets = SwiftCrossUI.EdgeInsets
#endif
