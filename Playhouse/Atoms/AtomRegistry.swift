import Foundation
import PlayhouseCore
import PlayhouseUI

/// Every atom a plugin may create, registered by its props type. Each entry
/// builds the same view native code uses from the props the node stores,
/// decoded once from a plugin's op or typed by native Swift code, so both take
/// the one entry and rendering never decodes; children render through
/// `PluginChildren`, and events go to the tree's `AtomEventHandler`: a
/// plugin's runtime, or the handlers native code registers.
@MainActor
package enum AtomRegistry {
    package typealias Builder = (PluginNode, ResolvedAtomProps, any AtomEventHandler) throws -> PHAnyView

    private static func dispatch(_ events: any AtomEventHandler, node: PluginNode, common: AtomCommon,
                                 event: String, value: PluginValue?) {
        // Continuous changes (including editor text), hover and scrolling are intentionally quiet.
        switch event {
        case "onHover", "onEndReached", "onDrag":
            events.dispatch(nodeID: node.id, event: event, value: value)
        case "onChange" where node.type == AtomType.editor.rawValue || node.type == AtomType.textField.rawValue:
            events.dispatch(nodeID: node.id, event: event, value: value)
        default:
            PHControlDiagnostic(control: events is PluginRuntime ? "\(node.type)#\(node.id)" : common.diagnosticControl ?? node.type, state: [
                "kind": "atom_event", "atom": node.type, "nodeID": String(node.id), "handler": event
            ]).activate {
                events.dispatch(nodeID: node.id, event: event, value: value)
            }
        }
    }

    package static let builders: [String: Builder] = {
        var builders: [String: Builder] = [:]
        func register<Props: AtomProps, Content: PHView>(_: Props.Type, _ build: @escaping (PluginNode, Props, AtomCommon, any AtomEventHandler) -> Content) {
            builders[Props.atomType.rawValue] = { node, resolved, events in
                guard let props = resolved.atom as? Props else {
                    throw PluginTreeError(message: "<\(node.type)> holds \(type(of: resolved.atom)), not \(Props.self).")
                }
                var common = resolved.common
                if events is PluginRuntime { common.diagnosticID = "\(node.type)#\(node.id)" }
                return PHAnyView(build(node, props, common, events))
            }
        }
        register(StackProps.self) { node, props, common, events in
            AtomStack(props: props, common: common, onHover: node.events.contains("onHover") ? { hovering in
                dispatch(events, node: node, common: common, event: "onHover", value: .bool(hovering))
            } : nil) {
                PluginChildren(node: node, events: events)
            }
        }
        register(TextProps.self) { node, props, common, _ in
            AtomText(props: props, common: common, children: node.joinedText)
        }
        register(MarkdownProps.self) { node, props, common, _ in
            AtomMarkdown(props: props, common: common, children: node.joinedText)
        }
        register(IconProps.self) { node, props, common, _ in
            AtomIcon(props: props, common: common)
        }
        register(ImageProps.self) { node, props, common, _ in
            AtomImage(props: props, common: common)
        }
        register(LabelProps.self) { node, props, common, _ in
            AtomLabel(props: props, common: common)
        }
        register(ButtonProps.self) { node, props, common, events in
            AtomButton(props: props, common: common, action: {
                dispatch(events, node: node, common: common, event: "onPress", value: nil)
            }) {
                PluginChildren(node: node, events: events)
            }
        }
        register(LinkProps.self) { node, props, common, events in
            AtomLink(props: props, common: common) {
                PluginChildren(node: node, events: events)
            }
        }
        register(SpinnerProps.self) { node, props, common, _ in
            AtomSpinner(props: props, common: common)
        }
        register(SpacerProps.self) { node, props, common, _ in
            AtomSpacer(props: props)
        }
        register(PillPickerProps.self) { node, props, common, events in
            AtomPillPicker(props: props, common: common) { value in
                dispatch(events, node: node, common: common, event: "onChange", value: .string(value))
            }
        }
        register(CardProps.self) { node, props, common, events in
            AtomCard(props: props, common: common, onPress: {
                dispatch(events, node: node, common: common, event: "onPress", value: nil)
            }, onMenu: { id in
                dispatch(events, node: node, common: common, event: "onMenu", value: .string(id))
            }, onHover: node.events.contains("onHover") ? { hovering in
                dispatch(events, node: node, common: common, event: "onHover", value: .bool(hovering))
            } : nil) {
                PluginChildren(node: node, events: events)
            }
        }
        register(DisclosureProps.self) { node, props, common, events in
            AtomDisclosure(props: props, common: common, onToggle: {
                dispatch(events, node: node, common: common, event: "onToggle", value: nil)
            }) {
                PluginChildren(node: node, events: events)
            }
        }
        register(PanelProps.self) { node, props, common, events in
            AtomPanel(props: props, common: common) {
                PluginChildren(node: node, events: events)
            }
        }
        register(MeterProps.self) { node, props, common, _ in
            AtomMeter(props: props, common: common)
        }
        register(ScrollProps.self) { node, props, common, events in
            AtomScroll(props: props, common: common, onEndReached: node.events.contains("onEndReached") ? {
                dispatch(events, node: node, common: common, event: "onEndReached", value: nil)
            } : nil) {
                PluginChildren(node: node, events: events)
            }
        }
        register(DividerProps.self) { node, props, common, _ in
            AtomDivider(common: common)
        }
        register(ChoiceBarProps.self) { node, props, common, events in
            AtomChoiceBar(props: props, common: common) { value in
                dispatch(events, node: node, common: common, event: "onChange", value: .string(value))
            }
        }
        register(ToggleProps.self) { node, props, common, events in
            AtomToggle(props: props, common: common) {
                dispatch(events, node: node, common: common, event: "onToggle", value: nil)
            }
        }
        register(TextFieldProps.self) { node, props, common, events in
            // Return and the arrows stay the field's own unless the plugin handles them.
            AtomTextField(props: props, common: common, onChange: { text in
                dispatch(events, node: node, common: common, event: "onChange", value: .string(text))
            }, onSubmit: node.events.contains("onSubmit") ? {
                dispatch(events, node: node, common: common, event: "onSubmit", value: nil)
            } : nil, onArrow: node.events.contains("onArrow") ? { direction in
                dispatch(events, node: node, common: common, event: "onArrow", value: .string(direction))
            } : nil, onEscape: node.events.contains("onEscape") ? {
                dispatch(events, node: node, common: common, event: "onEscape", value: nil)
            } : nil)
        }
        register(SegmentedProps.self) { node, props, common, events in
            AtomSegmented(props: props, common: common) { value in
                dispatch(events, node: node, common: common, event: "onChange", value: .string(value))
            }
        }
        register(MenuProps.self) { node, props, common, events in
            AtomMenu(props: props, common: common) { id in
                dispatch(events, node: node, common: common, event: "onMenu", value: .string(id))
            }
        }
        register(PressAreaProps.self) { node, props, common, events in
            AtomPressArea(props: props, common: common, onPress: {
                dispatch(events, node: node, common: common, event: "onPress", value: nil)
            }, onLongPress: {
                dispatch(events, node: node, common: common, event: "onLongPress", value: nil)
            }) {
                PluginChildren(node: node, events: events)
            }
        }
        register(EditorProps.self) { node, props, common, events in
            AtomEditor(props: props, common: common, onChange: { text in
                dispatch(events, node: node, common: common, event: "onChange", value: .string(text))
            }, onSubmit: {
                dispatch(events, node: node, common: common, event: "onSubmit", value: nil)
            }, onSteerSubmit: {
                dispatch(events, node: node, common: common, event: "onSteerSubmit", value: nil)
            }, onFocusChange: { focused in
                dispatch(events, node: node, common: common, event: "onFocusChange", value: .bool(focused))
            })
        }
        register(PopoverProps.self) { node, props, common, events in
            let children = node.children.filter { $0.type != PluginNode.textType }
            return AtomPopover(props: props, common: common, onDismiss: {
                dispatch(events, node: node, common: common, event: "onDismiss", value: nil)
            }, anchor: {
                if let anchor = children.first { PluginNodeView(node: anchor, events: events) }
            }, content: {
                PresentedChildren(children: Array(children.dropFirst()), spacing: CGFloat(props.spacing ?? PopoverProps.defaultSpacing), events: events)
            })
        }
        register(ModalProps.self) { node, props, common, events in
            let children = node.children.filter { $0.type != PluginNode.textType }
            return AtomModal(props: props, common: common, onDismiss: {
                dispatch(events, node: node, common: common, event: "onDismiss", value: nil)
            }, base: {
                if let base = children.first { PluginNodeView(node: base, events: events) }
            }, content: {
                PresentedChildren(children: Array(children.dropFirst()), spacing: CGFloat(props.spacing ?? ModalProps.defaultSpacing), events: events)
            })
        }
        register(PageProps.self) { node, props, common, events in
            let children = node.children.filter { $0.type != PluginNode.textType }
            return AtomPage(props: props, common: common, base: {
                if let base = children.first { PluginNodeView(node: base, events: events) }
            }, content: {
                PresentedChildren(children: Array(children.dropFirst()), spacing: 0, events: events)
            })
        }
        register(SidePanelProps.self) { node, props, common, events in
            let children = node.children.filter { $0.type != PluginNode.textType }
            return AtomSidePanel(props: props, common: common, base: {
                if let base = children.first { PluginNodeView(node: base, events: events) }
            }, content: {
                PresentedChildren(children: Array(children.dropFirst()), spacing: 0, events: events)
            })
        }
        register(StepSliderProps.self) { node, props, common, events in
            AtomStepSlider(props: props, common: common) { value in
                dispatch(events, node: node, common: common, event: "onChange", value: .string(value))
            }
        }
        register(OverlayProps.self) { node, props, common, events in
            let children = node.children.filter { $0.type != PluginNode.textType }
            return AtomOverlay(props: props, common: common) {
                if let base = children.first { PluginNodeView(node: base, events: events) }
            } overlay: {
                PHForEach(children.dropFirst()) { child in
                    PluginNodeView(node: child, events: events)
                }
            }
        }
        register(ResizeHandleProps.self) { node, props, common, events in
            AtomResizeHandle(props: props, common: common, onDrag: { translation in
                dispatch(events, node: node, common: common, event: "onDrag", value: .number(translation))
            }, onDragEnd: {
                dispatch(events, node: node, common: common, event: "onDragEnd", value: nil)
            })
        }
        register(DatePickerProps.self) { node, props, common, events in
            AtomDatePicker(props: props, common: common) { value in
                dispatch(events, node: node, common: common, event: "onChange", value: .number(value))
            }
        }
        assert(Set(builders.keys) == Set(AtomType.allCases.map(\.rawValue)), "Every atom needs exactly one registry entry.")
        return builders
    }()

    package static func unsupportedTypes(in nodes: [PluginNode]) -> Set<String> {
        let missing = nodes.filter { $0.type != PluginNode.textType && builders[$0.type] == nil }.map(\.type)
        return Set(missing).union(nodes.flatMap { unsupportedTypes(in: $0.children) })
    }

    package static func view(for node: PluginNode, events: any AtomEventHandler) -> PHAnyView {
        do {
            guard let builder = builders[node.type] else {
                throw PluginTreeError(message: "Unknown atom <\(node.type)>.")
            }
            return try builder(node, try node.resolved.get(), events)
        } catch {
            #if os(Linux)
            return PHAnyView(AtomText(props: TextProps(text: error.localizedDescription, size: 10, color: "red"),
                                      common: AtomCommon(testID: "plugin-node-error")))
            #else
            return PHAnyView(PHText(error.localizedDescription)
                .font(.system(size: 10))
                .foregroundStyle(.red)
                .accessibilityIdentifier("plugin-node-error"))
            #endif
        }
    }
}

/// One node of a plugin's tree. Its body reads only this node's props, so an
/// op that changes another node never re-evaluates it.
package struct PluginNodeView: PHView {
    package let node: PluginNode
    package let events: any AtomEventHandler

    package var body: some PHView {
        #if PLAYHOUSE_ATOM_BENCHMARK
        AtomCounters.bodies += 1
        #endif
        return AtomRegistry.view(for: node, events: events)
    }

    package init(node: PluginNode, events: any AtomEventHandler) {
        self.node = node
        self.events = events
    }
}

/// A node's atom children, in order. Raw text nodes are part of their Text atom.
package struct PluginChildren: PHView {
    package let node: PluginNode
    package let events: any AtomEventHandler

    package var body: some PHView {
        PHForEach(node.children.filter { $0.type != PluginNode.textType }) { child in
            PluginNodeView(node: child, events: events)
        }
    }

    package init(node: PluginNode, events: any AtomEventHandler) {
        self.node = node
        self.events = events
    }
}

/// What a Popover, Modal, Page or SidePanel presents: every child after the
/// first, in a leading column.
package struct PresentedChildren: PHView {
    package let children: [PluginNode]
    package let spacing: CGFloat
    package let events: any AtomEventHandler

    package var body: some PHView {
        AtomStack(props: StackProps(spacing: Double(spacing), align: "leading")) {
            PHForEach(children) { child in
                PluginNodeView(node: child, events: events)
            }
        }
    }

    package init(children: [PluginNode], spacing: CGFloat, events: any AtomEventHandler) {
        self.children = children
        self.spacing = spacing
        self.events = events
    }
}
