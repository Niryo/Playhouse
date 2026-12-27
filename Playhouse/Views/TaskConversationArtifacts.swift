import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

extension TaskConversationView {
    var conversationAndArtifacts: some PHView {
        PHGeometryReader { geometry in
            let maxWidth = max(0, Double(geometry.size.width) - 326)
            let minWidth = min(240, maxWidth)
            let width = min(max(artifactPaneWidth, minWidth), maxWidth)

            let isCompact = maxWidth < 240
            let isShowing = artifactsPresented && !artifacts.isEmpty
            // No accessibility container around the conversation, like the transcript's own overlays:
            // one kept a kept-alive chat's transcript out of accessibility after it updated while hidden.
            AtomOverlay(props: OverlayProps(align: "trailing", group: false)) {
                AtomStack(props: StackProps(axis: "h", spacing: 0), common: AtomCommon(fillWidth: true, fillHeight: true)) {
                    AtomStack(common: AtomCommon(fillWidth: true, fillHeight: true)) { conversationPanelBody }
                        .accessibilityHidden(isShowing && isCompact)
                    if isShowing && !isCompact {
                        AtomStack(props: StackProps(axis: "h", spacing: 0)) {
                            artifactSplitHandle(width: width, minWidth: minWidth, maxWidth: maxWidth)
                            artifactPane(width: width)
                        }
                        .transition(.move(edge: .trailing))
                    }
                }
            } overlay: {
                if isShowing && isCompact {
                    artifactPane(width: min(420, Double(geometry.size.width)))
                        .transition(.move(edge: .trailing))
                }
            }
            #if os(macOS)
            .animation(reduceArtifactSidebarMotion ? nil : .easeInOut(duration: 0.24), value: isShowing)
            #endif
        }
    }

    private func artifactSplitHandle(width: Double, minWidth: Double, maxWidth: Double) -> some PHView {
        AtomResizeHandle(
            props: ResizeHandleProps(axis: "h"),
            common: AtomCommon(testID: "artifact-resize", label: "Resize artifacts", width: 6, fillHeight: true),
            onDrag: { translation in
                let start = artifactDragStart ?? width
                artifactDragStart = start
                artifactPaneWidth = min(max(start - translation, minWidth), maxWidth)
            },
            onDragEnd: { artifactDragStart = nil }
        )
    }

    private func artifactPane(width: Double) -> some PHView {
        let tabs = artifacts.filter { !closedArtifactIDs.contains($0.id) }
        let selected = tabs.first(where: { $0.id == selectedArtifactID }) ?? tabs.first
        return AtomStack(
            props: StackProps(spacing: 0, group: true, fill: "window", clip: true),
            common: AtomCommon(testID: "artifact-pane", width: width, fillHeight: true)
        ) {
            AtomStack(
                props: StackProps(axis: "h", spacing: 4),
                common: AtomCommon(fillWidth: true, paddingTrailing: 8)
            ) {
                artifactTabs(tabs, selectedID: selected?.id)
                if !closedArtifactIDs.isEmpty {
                    artifactControl("reopen-artifact", "Reopen closed artifact", .plus) {
                        selectedArtifactID = closedArtifactIDs.popLast()
                    }
                }
                if let selected {
                    if let location = selected.sourceURL ?? selected.previewPath {
                        let local = selected.sourceURL == nil
                        artifactControl("copy-artifact", local ? "Copy path" : "Copy URL", local ? .docOnDoc : .link, detail: location) {
                            Platform.services.copyToClipboard(location)
                        }
                    }
                    artifactControl("close-artifact", "Close artifact", .xmark, detail: selected.title) {
                        if tabs.count == 1 {
                            artifactsPresented = false
                            artifactPaneDismissed = true
                        } else if let index = tabs.firstIndex(where: { $0.id == selected.id }) {
                            closedArtifactIDs.append(selected.id)
                            selectedArtifactID = tabs[index + 1 < tabs.count ? index + 1 : index - 1].id
                        }
                    }
                }
                AtomButton(
                    props: ButtonProps(emphasis: 3),
                    common: AtomCommon(testID: "hide-artifacts", label: "Hide artifacts sidebar", help: "Hide artifacts sidebar", width: 26, height: 26),
                    action: {
                        artifactsPresented = false
                        artifactPaneDismissed = true
                    }
                ) {
                    AtomIcon(props: IconProps(name: PHIcon.chevronRight.name, size: 10, weight: "semibold"))
                }
            }
            panelRule(opacity: 0.1)
            if let selected, let path = selected.previewPath {
                PHNativeArtifactPreview(format: selected.format, path: path)
                    .id(path)
            } else {
                let active = selected?.turnGeneration.map {
                    $0 == conversationRuntime.snapshot.activeTurnGenerations?[task.id.uuidString]
                } ?? false
                AtomStack(
                    props: StackProps(spacing: 8),
                    common: AtomCommon(fillWidth: true, fillHeight: true, frameAlign: "center")
                ) {
                    if active { AtomSpinner() }
                    AtomText(
                        props: TextProps(text: active ? "Generating…" : "Preview unavailable", color: "secondary"),
                        common: AtomCommon(testID: "artifact-status-message")
                    )
                }
            }
        }
    }

    private func artifactControl(_ id: String, _ label: String, _ icon: PHIcon, detail: String? = nil,
                                 action: @escaping () -> Void) -> some PHView {
        AtomButton(
            props: ButtonProps(emphasis: 3),
            common: AtomCommon(testID: id, label: label, help: detail.map { label + "\n" + $0 } ?? label, width: 24, height: 26),
            action: action
        ) {
            AtomIcon(props: IconProps(name: icon.name, size: 12, weight: "medium"))
        }
    }

    private func artifactTabs(_ tabs: [ConversationArtifact], selectedID: UUID?) -> some PHView {
        AtomScroll(
            props: ScrollProps(axis: "h", directContent: true),
            common: AtomCommon(testID: "artifact-tab-strip", height: 34, fillWidth: true)
        ) {
            AtomStack(
                props: StackProps(axis: "h", spacing: 4),
                common: AtomCommon(fillWidth: true, frameAlign: "leading", paddingX: 10, paddingY: 4)
            ) {
                PHForEach(tabs) { artifact in
                    let isSelected = selectedID == artifact.id
                    AtomButton(
                        props: ButtonProps(selected: isSelected),
                        common: AtomCommon(testID: "artifact-tab-\(artifact.id.uuidString)", label: artifact.title),
                        action: { selectedArtifactID = artifact.id }
                    ) {
                        AtomStack(
                            props: StackProps(fill: isSelected ? "accent" : nil, fillOpacity: isSelected ? 0.17 : nil, cornerRadius: 6),
                            common: AtomCommon(paddingX: 8, paddingY: 4)
                        ) {
                            AtomText(props: TextProps(text: artifact.title, weight: isSelected ? "semibold" : nil, lineLimit: 1))
                        }
                    }
                }
            }
        }
    }

    func refreshArtifacts() {
        guard let items = try? ConversationArtifactManager(context: modelContext).list(taskID: task.id),
              items != artifacts else { return }
        if artifacts.isEmpty && !items.isEmpty && !artifactPaneDismissed {
            artifactsPresented = true
        }
        artifacts = items
    }
}
