import Foundation
import PlayhouseCore
import PlayhouseUI

extension PHView {
    /// A Card with `dragText` can be dragged, carrying that plain text; shared by the macOS
    /// and Linux Card views.
    @PHViewBuilder
    func cardDragText(_ text: String?) -> some PHView {
        if let text, !text.isEmpty {
            self.onDrag {
                PHControlDiagnostic(control: "card.drag").activate(source: "drag_drop") {
                    NSItemProvider(object: text as NSString)
                }
            }
        } else {
            self
        }
    }
}
