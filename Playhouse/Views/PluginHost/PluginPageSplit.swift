import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// The width of the native chat beside a plugin page, which the user sets by dragging the edge
/// between them. The main chat and every task's chat share it.
package enum PluginPageChatLayout {
    package static let widthKey = "pluginPageChatWidth"
    /// Narrower than this, the todo list and the messages beside it no longer both fit.
    package static let minimumWidth: CGFloat = 360
    package static let minimumPageWidth: CGFloat = 360
    package static let dividerWidth: CGFloat = 1

    /// The width to show in `available` points: the saved one, or half the page before the first
    /// drag. A window too narrow for it narrows what shows, not what is saved.
    package static func shownWidth(saved: CGFloat?, available: CGFloat) -> CGFloat {
        let room = available - dividerWidth
        let maximum = max(minimumWidth, room - minimumPageWidth)
        return min(max(saved ?? room / 2, minimumWidth), maximum)
    }
}

/// A page plugin's content and, when there is one, the chat beside it. The drag's state lives
/// here, so a drag re-renders the page and the pane and not the board behind them.
struct PluginPageSplit<Page: PHView>: PHView {
    let companion: PHAnyView?
    @PHViewBuilder let page: () -> Page
    /// 0 until the first drag.
    @PHAppStorage(PluginPageChatLayout.widthKey, store: WorkspaceSettings.preferencesStore)
    private var savedWidth = 0.0
    @PHState private var resizeStartWidth: CGFloat?
    /// The width while a drag is under way; it is saved only when the drag ends.
    @PHState private var dragWidth: CGFloat?
    /// The width the chat was last laid out at during a drag (see `chatSidebarReflowWidth`).
    @PHState private var reflowWidth: CGFloat?

    var body: some PHView {
        PHGeometryReader { viewport in
            let available = viewport.size.width
            let width = PluginPageChatLayout.shownWidth(saved: dragWidth ?? (savedWidth > 0 ? CGFloat(savedWidth) : nil), available: available)
            let taken = companion == nil ? 0 : width + PluginPageChatLayout.dividerWidth
            AtomOverlay(props: OverlayProps(align: "topTrailing", group: false)) {
                // The padding is always set, so showing the chat never rebuilds the plugin's view.
                AtomStack(
                    props: StackProps(clip: true),
                    common: AtomCommon(width: Double(available), height: Double(viewport.size.height), frameAlign: "topLeading")
                ) {
                    AtomStack(common: AtomCommon(fillWidth: true, fillHeight: true, frameAlign: "topLeading", paddingTrailing: Double(taken))) {
                        page()
                    }
                }
            } overlay: {
                if let companion { pane(companion, width: width, available: available) }
            }
        }
    }

    private func pane(_ companion: PHAnyView, width: CGFloat, available: CGFloat) -> some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 0), common: AtomCommon(fillHeight: true)) {
            AtomDivider()
            AtomOverlay(props: OverlayProps(align: "leading", group: false)) {
                // While the edge moves, the chat keeps the width it was last laid out at and the
                // pane clips or reveals the rest; it reflows when the edge rests or the drag ends.
                AtomStack(
                    props: StackProps(align: "leading", fill: "window", clip: true),
                    common: AtomCommon(width: Double(width), fillHeight: true, frameAlign: "leading")
                ) {
                    AtomStack(common: AtomCommon(width: Double(reflowWidth ?? width), fillHeight: true)) { companion }
                }
                .task(id: dragWidth) {
                    guard let dragWidth else { return }
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled else { return }
                    reflowWidth = dragWidth
                }
            } overlay: {
                // Over the chat's leading edge only: the page's scroller runs along the other side.
                AtomResizeHandle(
                    common: AtomCommon(testID: "plugin-page-chat-resize-handle", label: "Resize chat", value: "\(Int(width.rounded())) points", width: 9, fillHeight: true),
                    onDrag: { translation in
                        let start = resizeStartWidth ?? width
                        resizeStartWidth = start
                        if reflowWidth == nil { reflowWidth = start }
                        dragWidth = PluginPageChatLayout.shownWidth(saved: start - CGFloat(translation), available: available)
                    },
                    onDragEnd: endResize
                )
            }
        }
    }

    private func endResize() {
        if let dragWidth { savedWidth = Double(dragWidth) }
        resizeStartWidth = nil
        dragWidth = nil
        reflowWidth = nil
    }
}
