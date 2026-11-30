import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

package struct TaskConversationTitle: PHView {
    package var title: String

    package var body: some PHView {
        AtomText(
            props: TextProps(text: title, size: 14, weight: "semibold", lineLimit: 1, selectable: true),
            common: AtomCommon(testID: "task-view-title")
        )
    }

    package init(title: String) {
        self.title = title
    }
}
