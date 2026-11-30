import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

package struct KanbanColumns<Column: PHView>: PHView {
    package let statuses: Set<TaskStatus>
    package let gutterWidth: Double
    private let column: (TaskStatus, CGFloat) -> Column

    package init(statuses: Set<TaskStatus>, gutterWidth: Double, @PHViewBuilder column: @escaping (TaskStatus, CGFloat) -> Column) {
        self.statuses = statuses
        self.gutterWidth = gutterWidth
        self.column = column
    }

    package var body: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 0, align: "top"), common: AtomCommon(paddingTop: 22, paddingBottom: 28)) {
            AtomSpacer(props: SpacerProps(minLength: 30))
            AtomStack(props: StackProps(axis: "h", spacing: 16, align: "top"), common: AtomCommon(fixedSize: true)) {
                PHForEach(TaskStatus.allCases.filter { $0 != .blocked && $0 != .waitingResponse && $0 != .done }) { status in
                    if status == .backlog {
                        let hasBlockedTasks = statuses.contains(.blocked)
                        AtomStack(props: StackProps(spacing: 12), common: AtomCommon(width: 264)) {
                            if hasBlockedTasks {
                                column(.blocked, 220)
                                    #if !os(Linux)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                    #endif
                            }
                            column(.backlog, hasBlockedTasks ? 220 : 480)
                        }
                        #if !os(Linux)
                        .animation(.easeInOut(duration: 0.2), value: hasBlockedTasks)
                        #endif
                    } else if status == .inProgress {
                        let hasWaitingResponseTasks = statuses.contains(.waitingResponse)
                        AtomStack(props: StackProps(spacing: 12), common: AtomCommon(width: 264)) {
                            if hasWaitingResponseTasks {
                                column(.waitingResponse, 220)
                                    #if !os(Linux)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                    #endif
                            }
                            column(.inProgress, hasWaitingResponseTasks ? 220 : 480)
                        }
                        #if !os(Linux)
                        .animation(.easeInOut(duration: 0.2), value: hasWaitingResponseTasks)
                        #endif
                    } else {
                        column(status, 480)
                    }
                }
            }
            // The trailing spacer also leaves room for the Done drawer, so the last
            // column scrolls clear of it. The spacers split spare width evenly, so the
            // columns center in the whole board once it is wide enough for both minimums.
            AtomSpacer(props: SpacerProps(minLength: 30 + gutterWidth))
        }
    }
}
