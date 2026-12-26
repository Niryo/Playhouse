import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases32.swift.
extension LinuxUIFixture {
    // case-contract: test_debug_highlight_native_atoms_outlines_atoms | Debug ▸ Highlight Native Atoms outlines every atom view without moving it, so UI built from plugin atoms reads apart from plain SwiftUI. `plugin render` reports the container atoms (Stack, Panel, Card, Scroll, Disclosure, Overlay, Popover, Modal, Page, SidePanel), every one of them a known atom, and every other atom is a leaf. With the item off no atom carries an outline; turned on, the board's task card is outlined live, its Card as a container and its Text as a leaf, at the same frame as with it off, and the Plugin Catalog outlines each atom type it renders, including Spacer, Card and PillPicker, as a container or a leaf to match, the Card and the PillPicker keep the same frames as with it off, and hovering a Text atom shows a label naming its type that goes away when the pointer leaves. The setting persists: after a relaunch the reopened catalog is still outlined, and turning the item off removes every outline.
    func test_debug_highlight_native_atoms_outlines_atoms() throws {
        try launchApp(defaultParent: fixture.parent.path)
        let rendered = try unwrap(try runCLI(["plugin", "render", "--page", "Card"])["result"] as? [String: Any])
        let atoms = try unwrap(rendered["atoms"] as? [String])
        let containers = Set(try unwrap(rendered["containerAtoms"] as? [String]))
        try assert(containers == ["Stack", "Panel", "Card", "Scroll", "Disclosure", "Overlay", "Popover", "Modal", "Page", "SidePanel"],
                   "Only the structural atoms are containers: \(containers.sorted())")
        try assert(containers.isSubset(of: Set(atoms)), "Every container is a known atom.")
        /// The visible outlines (inside `container`, or anywhere), optionally only those naming `atom`.
        func outlines(in container: String? = nil, _ atom: String? = nil) throws -> [AccessibleElement] {
            // One read for both roles: with every atom outlined the tree is large.
            let found = try container.map { try queryInside($0, id: "atom-highlight-*") } ?? queryAll("atom-highlight-*")
            // GTK names no generic container, so an outline carries its atom's type as its value.
            return found.filter { atom == nil || $0.name == atom || $0.value == atom }
        }

        // The board's task card is the native task item, built from atoms.
        let created = try cli(["task", "create", "--title", "Highlighted card", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path])
        let taskID = try unwrap(created["id"] as? String).uppercased()
        let boardCardFrame = try waitFor("task-card-\(taskID)", timeout: .seconds(15)).bounds
        try assert(try outlines().isEmpty, "With the item off no atom carries an outline.")
        try attach("Highlight Native Atoms off: board")
        try clickDebugHighlightNativeAtoms()
        try waitUntil(timeout: .seconds(5), "Turning the item on outlines the board's task card live.") { try !outlines(in: nil, "Card").isEmpty }
        try assert(try outlines(in: nil, "Card").first?.id == "atom-highlight-container", "The task card's Card is outlined as a container.")
        let textOutlines = try outlines(in: nil, "Text")
        try assert(!textOutlines.isEmpty, "The task card's Text atoms are outlined.")
        try assert(textOutlines.first?.id == "atom-highlight-leaf", "A Text atom is outlined as a leaf.")
        try assert(try waitFor("task-card-\(taskID)").bounds == boardCardFrame, "The outline doesn't move or resize the task card.")
        try attach("Highlight Native Atoms on: board task card")
        try clickDebugHighlightNativeAtoms()
        try waitUntil(timeout: .seconds(5), "Turning the item off removes the board's outlines.") { try outlines().isEmpty }

        // macOS opens the catalog in its own window; the GTK app shows it as a page over the board.
        let catalog = "linux-app-page"
        try openCatalogAtomPage("Card")
        let cardFrame = try waitFor("card-demo").bounds
        try assert(try outlines(in: catalog).isEmpty, "With the item off the catalog's atoms carry no outline.")
        try openCatalogAtomPage("PillPicker")
        let pickerFrame = try waitFor("pill-picker").bounds
        try assert(try outlines(in: catalog).isEmpty, "The PillPicker page has no outline while the item is off.")
        try attach("Highlight Native Atoms off: PillPicker page")

        try clickDebugHighlightNativeAtoms()
        try waitUntil(timeout: .seconds(5), "Turning the item on outlines the catalog's atoms live.") { try !outlines(in: catalog).isEmpty }
        try assert(try waitFor("pill-picker").bounds == pickerFrame, "The outline doesn't move or resize the PillPicker.")
        try attach("Highlight Native Atoms on: PillPicker page")

        // One read finds the sidebar row and one per poll the page's title: with every atom
        // outlined a read takes seconds, and the loop visits every atom's page.
        let window = try windowBounds()
        func showAtomPage(_ atom: String) throws {
            let rowID = "plugin-catalog-atom-\(atom)"
            var clicked = false
            for _ in 0..<20 {
                let row = try queryEach([rowID])[rowID]
                if let row, row.top >= window[1] + 60, row.bottom <= window[1] + window[3] - 4 {
                    try click(row)
                    clicked = true
                    break
                }
                // The wheel over a row still on screen: the sidebar's first rows scroll away.
                let anchor = try unwrap(try queryAll("plugin-catalog-atom-*").first { $0.width > 0 && $0.top >= window[1] + 60 }, "a catalog sidebar row on screen")
                try scroll(over: anchor, clicks: row.map { $0.top < window[1] + 60 } == true ? -5 : 5)
                Thread.sleep(forTimeInterval: 0.2)
            }
            try assert(clicked, "The catalog's sidebar shows \(atom).")
            try waitUntil(timeout: .seconds(10), "The catalog shows the \(atom) page.") { try self.queryEach(["plugin-catalog-title"])["plugin-catalog-title"]?.text == atom }
        }
        for atom in atoms {
            try showAtomPage(atom)
            let role = containers.contains(atom) ? "container" : "leaf"
            let opposite = containers.contains(atom) ? "leaf" : "container"
            var pageOutlines: [AccessibleElement] = []
            try waitUntil(timeout: .seconds(5), "The \(atom) page outlines \(atom) as a \(role).") {
                pageOutlines = try outlines(in: catalog, atom)
                return pageOutlines.contains { $0.id == "atom-highlight-\(role)" }
            }
            try assert(!pageOutlines.contains { $0.id == "atom-highlight-\(opposite)" },
                       "The \(atom) page never outlines \(atom) as a \(opposite).")
            if atom == "Card" {
                try assert(try waitFor("card-demo").bounds == cardFrame, "The outline doesn't move or resize the Card.")
                try attach("Highlight Native Atoms on: Card page")
            }
            if atom == "Spacer" { try attach("Highlight Native Atoms on: Spacer page") }
        }

        try openCatalogAtomPage("Card")
        let pressed = try waitFor("card-pressed")
        // The pointer outside the window rests on no atom (macOS hovers its menu bar).
        try movePointerOutsideWindow()
        try waitUntil(timeout: .seconds(5), "No type label shows while the pointer is off the atoms.") { try queryAll("atom-hover-label").isEmpty }
        try hover(pressed)
        try waitUntil(timeout: .seconds(5), "Hovering a Text atom shows a label naming its type.") {
            try queryAll("atom-hover-label").contains { pluginText($0) == "Text" }
        }
        try attach("Highlight Native Atoms on: hovering a Text atom")
        try movePointerOutsideWindow()
        try waitUntil(timeout: .seconds(5), "The type label goes away when the pointer leaves the atom.") { try queryAll("atom-hover-label").isEmpty }

        try relaunchApp()
        try openCatalogAtomPage("Card")
        _ = try waitFor("card-demo")
        try waitUntil(timeout: .seconds(5), "After a relaunch the catalog is still outlined.") { try !outlines(in: catalog).isEmpty }
        try attach("Highlight Native Atoms still on after relaunch")
        try clickDebugHighlightNativeAtoms()
        try waitUntil(timeout: .seconds(5), "Turning the item off removes every outline.") { try outlines().isEmpty }
    }

    // case-contract: test_plugin_repository_chips_renders_from_atoms_like_native | The Plugin Catalog's Repository Chips page shows the task header's repository chips and the Add repository picker their GitHub button opens, composed in JavaScript from atoms beside the native SwiftUI chips and picker the task header uses, built from the same atoms and sample models. Both show a capsule chip per repository however many worktrees it has (the branch icon and its name, never a branch, then right of the name a link per pull request of all its worktrees: its number colored by state, #425 open on backend) carrying a 20-point circular remove badge on its top trailing corner, the first two chips (the sample's maxVisible) then a +2 capsule button labelled 2 more repositories whose popover lists the other chips (mre and packer), the 28-point circular GitHub button labelled Add repository with a 12-point plus badge at its bottom trailing corner, and the picker: Suggestions from the suggestion folder with its Change… button, the search with the saved repositories' placeholder, the Recent header and one row per recent repository (its name and path) with the first highlighted, in a 280-point list that stops growing at 180 points and scrolls, each at the same size in both, and the JavaScript tree uses only atoms (Overlay, Panel, Stack, Text, Icon, Button, Link, Spacer, Popover, TextField, Scroll) with the task header's identifiers. Typing in the JavaScript search runs onChange (Last: search pla); Down and Up run onArrow (Last: down, then Last: up) and move the highlight while the native picker's highlight stays put; Return runs onSubmit with the highlighted row (Last: submit mobile-app) and closes the picker; the GitHub button shows it again (Last: open picker) and hides it (Last: close picker); clicking a row runs its onPress (Last: select Website); Change… runs its handler (Last: choose folder); clicking a chip runs its onPress (Last: edit backend) without re-rendering the other chip; and its remove badge removes it (Last: remove backend) while the native chips keep theirs. The chip of a repository with two worktrees (Playhouse) shows only its name, at the same size in both, and its actions name the repository: clicking it runs Last: edit Playhouse, and its remove badge, whose help says it removes Playhouse and its 2 worktrees, removes the chip (Last: remove Playhouse). The +2 button opens its list (Last: open more), and pressing it again or Escape closes it (Last: close more); a listed chip acts like the others, clicking it runs Last: edit mre and closes the list, and removing a chip in the row brings the next one out of the list. A chip raises no onChange, so sending it one is refused as invalid_argument.
    func test_plugin_repository_chips_renders_from_atoms_like_native() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try openCatalogComposite("plugin-catalog-repository-chips")
        let jsSide = "plugin-catalog-js-repository-chips", nativeSide = "plugin-catalog-native-repository-chips"
        _ = try waitFor(jsSide)
        _ = try waitFor(nativeSide)
        try assert(try query("plugin-error") == nil, "The JavaScript page renders without errors.")
        try assert(try query("plugin-node-error") == nil, "Every node on the JavaScript page has a registered atom.")

        func js(_ id: String) -> AccessibleElement? { inside(jsSide, id) }
        func native(_ id: String) -> AccessibleElement? { inside(nativeSide, id) }
        let lastAction = "js-last-action", nativeLastAction = "native-last-action"
        for identifier in ["conversation-repository-badge-backend", "remove-conversation-repository-backend", "conversation-repository-badge-Playhouse",
                           "remove-conversation-repository-Playhouse", "conversation-repository-chip-Playhouse",
                           "conversation-repository-overflow-button", "add-conversation-repository-button",
                           "conversation-repository-suggestion-parent", "choose-repository-suggestion-parent-button", "conversation-repository-search",
                           "conversation-repository-recent-header", "conversation-repository-list", "conversation-repository-recent-mre",
                           "conversation-repository-recent-mobile-app", "conversation-repository-recent-Website",
                           "conversation-repository-chip-backend", "task-header-pr-link-425"] {
            try assertSameSize(jsSide, identifier, nativeSide, "native-\(identifier)")
        }
        // The chip links its worktree's pull request right of the repository name, inside the capsule.
        for (side, prefix) in [(jsSide, ""), (nativeSide, "native-")] {
            let capsule = try waitInside(side, "\(prefix)conversation-repository-chip-backend")
            let badge = try waitInside(side, "\(prefix)conversation-repository-badge-backend")
            let link = try waitInside(side, "\(prefix)task-header-pr-link-425")
            try assert(link.label == "Pull request #425" && link.value == "open", "The link names its pull request and state: \(link.label)")
            try assert(link.left >= badge.left + badge.width - 1, "The pull request sits right of the repository name.")
            try assert(link.left >= capsule.left - 1 && link.left + link.width <= capsule.left + capsule.width + 1
                       && link.top >= capsule.top - 1 && link.top + link.height <= capsule.top + capsule.height + 1,
                       "The pull request sits inside the chip: \(capsule.bounds) \(link.bounds)")
            try assertPullRequestNumberColor(link, state: "open", name: "\(prefix)pr-link-425-ink")
        }
        let jsInk = try unwrap(try captureInkColor(of: waitInside(jsSide, "task-header-pr-link-425"), name: "pr-link-425-js-ink"), "JS number color")
        let nativeInk = try unwrap(try captureInkColor(of: waitInside(nativeSide, "native-task-header-pr-link-425"), name: "pr-link-425-native-ink"), "native number color")
        try assert(max(abs(jsInk.red - nativeInk.red), abs(jsInk.green - nativeInk.green), abs(jsInk.blue - nativeInk.blue)) < 0.08,
                   "Both chips color the number alike: \(jsInk) vs \(nativeInk)")
        try attach("Repository chips: the JavaScript chip with its pull request link", elementID: "conversation-repository-chip-backend")
        let jsPicker = try waitInside(jsSide, "js-repository-picker-panel"), nativePicker = try waitInside(nativeSide, "native-repository-picker-panel")
        try assert(jsPicker.width == nativePicker.width && jsPicker.height == nativePicker.height, "The picker is the same size in both: \(jsPicker.bounds) vs \(nativePicker.bounds)")
        try assert(abs(jsPicker.width - 304) <= 1, "The picker is 304 points wide: a 280-point column inside 12 points of padding: \(jsPicker.width)")
        // The chip and its remove badge, as the header's own chips are checked.
        // GTK keeps a button's padding outside the button (AtomButton), so the chip's capsule,
        // not its settings button, is what stands at least 28 points tall.
        let chip = try waitInside(jsSide, "conversation-repository-chip-backend")
        let remove = try waitInside(jsSide, "remove-conversation-repository-backend")
        try assert(chip.height >= 28, "A chip is prominent: \(chip.height)")
        try assert(abs(remove.width - 20) <= 1 && abs(remove.height - 20) <= 1, "The remove badge is a 20-point circle: \(remove.bounds)")
        try assert(remove.midX > chip.midX, "The remove badge sits on the chip's trailing corner.")
        try assert(remove.midY < chip.midY, "The remove badge sits on the chip's top corner.")
        try assert(remove.name == "Remove backend", "The remove badge is labelled Remove backend: \(remove.name)")
        let addJS = try waitInside(jsSide, "add-conversation-repository-button"), addNative = try waitInside(nativeSide, "native-add-conversation-repository-button")
        try assert(abs(addJS.width - 28) <= 1 && abs(addJS.height - 28) <= 1, "The GitHub button is a 28-point circle: \(addJS.bounds)")
        try assert(addJS.name == "Add repository" && addNative.name == "Add repository", "The GitHub buttons are labelled Add repository.")
        for id in ["add-conversation-repository-button", "native-add-conversation-repository-button"] {
            try attach(id, elementID: id)
            let width = try inkWidth(ofCapture: id, threshold: 0.9)
            try assert(width > 17, "The GitHub mark and trailing plus together span more than the 16-point icon: \(width) px.")
        }
        let jsColumn = try waitFor(jsSide)
        try assert(addJS.right <= jsColumn.right + 1, "The chips, +2 and + fit the column untruncated: \(addJS.bounds) in \(jsColumn.bounds)")
        try assert(pluginText(js("conversation-repository-suggestion-parent")) == "Suggestions from /Users/demo/git", "The suggestion folder line.")
        try assert(js("conversation-repository-search")?.placeholder == "backend, Playhouse ↵", "The search shows the saved repositories.")
        let jsList = try waitInside(jsSide, "conversation-repository-list")
        try assert(abs(jsList.height - 180) <= 1, "Five rows would be 210 points; the list stops at 180: \(jsList.height)")
        try assert(abs(jsList.width - 280) <= 1, "The list is 280 points wide: \(jsList.width)")
        // A row is one button whose label joins its name and the path under it (GTK names a
        // button from its texts joined by a space, where macOS joins them with a comma).
        for row in [js("conversation-repository-recent-mobile-app"), native("native-conversation-repository-recent-mobile-app")] {
            try assert(row?.name == "mobile-app /Users/demo/git/mobile-app", "A row shows its path under its name: \(row?.name ?? "nil")")
        }
        try attach("Repository chips: JavaScript beside native, the picker on Recent")
        // Five rows don't fit in 180 points: the last is below the fold until the list scrolls.
        for (side, prefix) in [(jsSide, ""), (nativeSide, "native-")] {
            let list = try waitInside(side, "\(prefix)conversation-repository-list")
            let last = try waitInside(side, "\(prefix)conversation-repository-recent-dotfiles", timeout: .seconds(5))
            try assert(last.bottom > list.bottom + 1, "The last row starts below the list's bottom edge: \(last.bounds) in \(list.bounds)")
            try scroll(over: list, clicks: 4)
            try waitUntil(timeout: .seconds(5), "Scrolling the list reaches its last row.") {
                guard let last = inside(side, "\(prefix)conversation-repository-recent-dotfiles") else { return false }
                return last.bottom <= list.bottom + 1
            }
            try assert(abs((inside(side, "\(prefix)conversation-repository-list")?.height ?? 0) - 180) <= 1, "Scrolling leaves the list 180 points tall.")
            try scroll(over: list, clicks: -4)
        }
        try attach("Repository chips: the picker lists scrolled back to the top")

        // The search: typing runs onChange, the arrows run onArrow, Return runs onSubmit.
        try press(jsSide, "conversation-repository-search")
        try type("pla")
        try waitUntil(timeout: .seconds(5), "Typing in the search ran onChange with the text.") { pluginText(js(lastAction)) == "Last: search pla" }
        try keys("ctrl+a")
        try keys("BackSpace")
        try waitUntil(timeout: .seconds(5), "The search is empty again, so the recent rows show.") { (js("conversation-repository-search")?.text ?? "x").isEmpty }
        try keys("Down")
        try waitUntil(timeout: .seconds(5), "Down ran onArrow.") { pluginText(js(lastAction)) == "Last: down" }
        try keys("Down")
        try keys("Up")
        try waitUntil(timeout: .seconds(5), "Up ran onArrow.") { pluginText(js(lastAction)) == "Last: up" }
        try waitUntil(timeout: .seconds(5), "Moving the highlight updated the rows' panels: \(pluginText(js("plugin-last-commit")))") {
            pluginText(js("plugin-last-commit")).contains("update")
        }
        try attach("Repository chips: the JavaScript highlight moved to mobile-app")
        try keys("Return")
        try waitUntil(timeout: .seconds(5), "Return added the highlighted row.") { pluginText(js(lastAction)) == "Last: submit mobile-app" }
        try waitUntil(timeout: .seconds(5), "Adding closed the JavaScript picker.") { js("js-repository-picker-panel") == nil }
        try assert(native("native-repository-picker-panel") != nil, "The native picker stays open.")
        // The native highlight never moved: its Return adds the first row.
        try press(nativeSide, "native-conversation-repository-search")
        try keys("Return")
        try waitUntil(timeout: .seconds(5), "The native picker keeps its own highlight.") { pluginText(native(nativeLastAction)) == "Last: submit mre" }
        try waitUntil(timeout: .seconds(5), "Adding closed the native picker.") { native("native-repository-picker-panel") == nil }

        // The GitHub button shows and hides the picker.
        try press(jsSide, "add-conversation-repository-button")
        _ = try waitInside(jsSide, "js-repository-picker-panel", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "The GitHub button showed the picker again.") { pluginText(js(lastAction)) == "Last: open picker" }
        try press(jsSide, "add-conversation-repository-button")
        try waitUntil(timeout: .seconds(5), "The GitHub button hid the picker.") {
            js("js-repository-picker-panel") == nil && pluginText(js(lastAction)) == "Last: close picker"
        }
        try press(jsSide, "add-conversation-repository-button")
        try press(jsSide, "conversation-repository-recent-Website")
        try waitUntil(timeout: .seconds(5), "Clicking a row ran its onPress.") { pluginText(js(lastAction)) == "Last: select Website" }
        try press(jsSide, "add-conversation-repository-button")
        try press(jsSide, "choose-repository-suggestion-parent-button")
        try waitUntil(timeout: .seconds(5), "Change… ran its handler.") { pluginText(js(lastAction)) == "Last: choose folder" }

        // The +2 button lists the other chips in a popover; a listed chip acts like the others.
        try assert(js("conversation-repository-overflow-button")?.name == "2 more repositories", "The JavaScript +2 is labelled.")
        let overflowCapsule = try waitInside(jsSide, "conversation-repository-overflow-button")
        try assert(abs(overflowCapsule.height - 28) <= 1 && overflowCapsule.width < 60, "The +2 capsule is as tall as a chip and hugs its count: \(overflowCapsule.bounds)")
        try press(jsSide, "conversation-repository-overflow-button")
        let listedMre = try waitFor("conversation-repository-badge-mre", timeout: .seconds(5))
        _ = try waitFor("conversation-repository-badge-packer")
        try waitUntil(timeout: .seconds(5), "The JavaScript +2 ran its onPress.") { pluginText(js(lastAction)) == "Last: open more" }
        try attach("Repository chips: the JavaScript +2 button's list")
        try click(listedMre)
        try waitUntil(timeout: .seconds(5), "A listed chip runs its onPress and closes the list.") {
            pluginText(js(lastAction)) == "Last: edit mre" && (try? self.query("conversation-repository-badge-packer")) == nil
        }
        try press(jsSide, "conversation-repository-overflow-button")
        _ = try waitFor("conversation-repository-badge-packer", timeout: .seconds(5))
        try press(jsSide, "conversation-repository-overflow-button")
        try waitUntil(timeout: .seconds(5), "Pressing +2 again closes the list.") {
            (try? self.query("conversation-repository-badge-packer")) == nil && pluginText(js(lastAction)) == "Last: close more"
        }
        try press(jsSide, "conversation-repository-overflow-button")
        _ = try waitFor("conversation-repository-badge-packer", timeout: .seconds(5))
        try keys("Escape")
        try waitUntil(timeout: .seconds(5), "Escape runs onDismiss and closes the list.") {
            (try? self.query("conversation-repository-badge-packer")) == nil && pluginText(js(lastAction)) == "Last: close more"
        }

        // A chip opens its settings; its remove badge removes it.
        try press(jsSide, "conversation-repository-badge-backend")
        try waitUntil(timeout: .seconds(5), "Clicking a chip ran its onPress.") { pluginText(js(lastAction)) == "Last: edit backend" }
        try waitUntil(timeout: .seconds(5), "Clicking a chip re-rendered no chip: \(pluginText(js("plugin-last-commit")))") {
            pluginText(js("plugin-last-commit")).contains(": text → node ")
        }
        try press(jsSide, "remove-conversation-repository-backend")
        try waitUntil(timeout: .seconds(5), "The remove badge removed its chip.") { js("conversation-repository-badge-backend") == nil }
        try waitUntil(timeout: .seconds(5), "The remove badge ran its handler.") { pluginText(js(lastAction)) == "Last: remove backend" }
        try assert(js("conversation-repository-badge-Playhouse") != nil, "The Playhouse chip stays.")
        _ = try waitInside(jsSide, "conversation-repository-badge-mre", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "One chip is left behind the JavaScript +1.") { js("conversation-repository-overflow-button")?.name == "1 more repository" }
        try assert(native("native-conversation-repository-badge-backend") != nil, "The native chips keep theirs.")
        try assert(native("native-conversation-repository-badge-mre") == nil, "The native mre chip stays behind +2.")
        try attach("Repository chips: the JavaScript backend chip removed, native kept")

        // A repository with two worktrees: one chip with only its name, its actions naming the repository.
        let worktreeJS = try waitInside(jsSide, "conversation-repository-badge-Playhouse")
        let worktreeNative = try waitInside(nativeSide, "native-conversation-repository-badge-Playhouse")
        for side in [worktreeJS, worktreeNative] {
            try assert(side.name == "Playhouse", "The chip names no branch: \(side.name)")
        }
        try assert(abs(worktreeJS.height - worktreeNative.height) <= 1, "The chips are as tall in both.")
        try assert(abs(worktreeJS.width - worktreeNative.width) <= 1, "The chips are as wide in both: \(worktreeJS.width) vs \(worktreeNative.width)")
        try attach("Repository chips: one native chip for Playhouse's two worktrees", elementID: "native-conversation-repository-chip-Playhouse")
        try click(worktreeJS)
        try waitUntil(timeout: .seconds(5), "The repository's chip ran its onPress.") { pluginText(js(lastAction)) == "Last: edit Playhouse" }

        // The +N button lists the other chips in a popover; a listed chip acts like the others.
        try assert(native("native-conversation-repository-overflow-button")?.name == "2 more repositories", "The native +2 is labelled.")
        try press(nativeSide, "native-conversation-repository-overflow-button")
        _ = try waitFor("native-conversation-repository-badge-packer", timeout: .seconds(5))
        _ = try waitFor("native-conversation-repository-badge-mre")
        try waitUntil(timeout: .seconds(5), "The native +2 ran its onPress.") { pluginText(native(nativeLastAction)) == "Last: open more" }
        try attach("Repository chips: the native +2 button's list of the other chips")
        try keys("Escape")
        try waitUntil(timeout: .seconds(5), "Escape closes the list.") {
            (try? self.query("native-conversation-repository-badge-packer")) == nil && pluginText(native(nativeLastAction)) == "Last: close more"
        }
        try press(jsSide, "remove-conversation-repository-Playhouse")
        try waitUntil(timeout: .seconds(5), "The remove badge removed the repository's chip.") {
            js("conversation-repository-badge-Playhouse") == nil && pluginText(js(lastAction)) == "Last: remove Playhouse"
        }
        _ = try waitInside(jsSide, "conversation-repository-badge-packer", timeout: .seconds(5))
        try assert(js("conversation-repository-overflow-button") == nil, "With two chips left the list empties into the row.")
        try assert(native("native-conversation-repository-badge-Playhouse") != nil, "The native chips keep theirs.")
    }

    // case-contract: test_plugin_composer_renders_from_atoms_like_native | The Plugin Catalog's Composer page shows the conversation composer's box composed in JavaScript from atoms above the native SwiftUI box the conversation uses, built from the same atoms and sample data, each as wide as the page's 764-point column and with the composer's identifiers (the native side prefixed native-), and the JavaScript tree uses only atoms (Panel, Stack, Editor, Button, Icon, Menu, Spacer, Popover, Text, Divider, StepSlider). Both show the editor with its message placeholder, the attach button (a Button labelled Attach files with the paperclip icon), the Skills button (the plain Button atom with the sparkles icon, labelled Skills), the Plan button (labelled Plan mode, the lightbulb.max icon), the Optimized context button right after it (labelled Optimized context, the gauge with a curved arrow icon) and the Goal button (labelled Goal, the GoalIcon asset), all Off with no highlight, the Claude provider menu, the Sonnet 5.5 model button with its Medium effort, the schedule button and a send button that is disabled while the draft is empty, each at the same size in both. Typing in the JavaScript editor runs onChange (Last: edit) and enables Send, Send runs its handler (Last: send followed by the draft) and clears the editor, and the native editor keeps its own text. The attach button runs onPress (Last: attach). The Optimized context button runs onPress (Last: optimized context on), reads On with an orange highlight and icon while Plan and Goal stay off, and pressing it again turns it off (Last: optimized context off). The Plan button runs onPress (Last: plan on), reads On with an orange highlight and icon and shows the Start Implementing button, and pressing it again turns Plan off (Last: plan off) and hides Start Implementing; the Goal button (Last: goal on) reads On with an orange highlight and shows the goal placeholder, and turning Plan on turns Goal off and turning Goal on turns Plan off, so the two are never on together; choosing Codex in the provider menu runs onMenu (Last: provider codex) and shows its title. The model button runs onPress and opens its popover (Last: model picker open) listing the models with the current one checked and the effort slider; choosing a model runs onPress (Last: model claude-opus-5-5), checks it instead and changes the button's model name, moving the effort slider to its last step runs onChange with that effort's value (Last: effort xhigh) and changes the button's effort to Extra High, and Escape runs onDismiss (Last: model picker closed). The schedule button opens its popover (Last: schedule open), whose content stays native. The conversation's own composer is this box: with Debug ▸ Highlight Native Atoms on, a task's composer shows its editor as an Editor atom, its model button in a Popover atom and its provider menu as a Menu atom, with its attach, Skills, Plan, provider, model and send identifiers, and turning the highlight on or off keeps the task open. A Popover shows the children after its first (its anchor) in the popover, so one with only an anchor is valid.
    func test_plugin_composer_renders_from_atoms_like_native() throws {
        try launchApp(defaultParent: fixture.parent.path)
        // A task's conversation composes its composer box from atoms: with Highlight
        // Native Atoms on, its editor is an Editor atom and its model button sits in a Popover atom.
        try cli(["task", "create", "--title", "Atom composer", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path])
        try openTask(named: "Atom composer")
        _ = try waitFor("message-composer", timeout: .seconds(15))
        try clickDebugHighlightNativeAtoms()
        func outlines(_ atom: String) throws -> [AccessibleElement] {
            // GTK names no generic container, so an outline carries its atom's type as its value.
            try (queryInside("chat-composer", id: "atom-highlight-container") + queryInside("chat-composer", id: "atom-highlight-leaf"))
                .filter { $0.name == atom || $0.value == atom }
        }
        try waitUntil(timeout: .seconds(5), "The highlight outlines the window's atoms.") { try !queryAll("atom-highlight-*").isEmpty }
        try assert(try query("task-view-title") != nil && query("message-composer") != nil, "Turning the highlight on keeps the task open.")
        try waitUntil(timeout: .seconds(5), "The conversation's editor is the Editor atom.") { try outlines("Editor").count == 1 }
        try assert(try outlines("Editor").first?.id == "atom-highlight-leaf", "The Editor is outlined as a leaf.")
        try assert(try outlines("Popover").count >= 1, "The model button sits in a Popover atom.")
        try assert(try outlines("Popover").first?.id == "atom-highlight-container", "The Popover is outlined as a container.")
        try assert(try outlines("Menu").count >= 1, "The provider menu is a Menu atom.")
        for identifier in ["message-composer-scroll-view", "composer-attach-button", "open-skills-button", "conversation-plan-button", "conversation-provider-menu", "model-picker-menu", "send-message-button"] {
            try assert(try query(identifier) != nil, "The conversation's composer keeps \(identifier).")
        }
        try attach("Composer: the conversation's composer outlined as atoms")
        try clickDebugHighlightNativeAtoms()
        try waitUntil(timeout: .seconds(5), "Turning the highlight off removes the outlines.") { try outlines("Editor").isEmpty }
        try assert(try query("task-view-title") != nil && query("message-composer") != nil, "Turning the highlight off keeps the task open.")

        // A Popover shows the children after its anchor; one with only an anchor is valid.
        let loneAnchor = dataDirectory.appendingPathComponent("plugin-lone-popover.js")
        try #"Playhouse.render(h(Popover, { isPresented: false }, h(Text, null, "Anchor")));"#.write(to: loneAnchor, atomically: true, encoding: .utf8)
        let lone = try unwrap(try runCLI(["plugin", "render", "--file", loneAnchor.path])["result"] as? [String: Any])
        try assert((lone["errors"] as? [String])?.count == 0, "A Popover with only an anchor renders without errors: \(lone)")

        try openCatalogComposite("plugin-catalog-composer")
        let jsSide = "plugin-catalog-js-composer", nativeSide = "plugin-catalog-native-composer"
        _ = try waitFor(jsSide)
        _ = try waitFor(nativeSide)
        try assert(try query("plugin-error") == nil, "The JavaScript composer renders without errors.")
        try assert(try query("plugin-node-error") == nil, "Every node of the JavaScript composer has a registered atom.")
        func js(_ id: String) -> AccessibleElement? { inside(jsSide, id) }
        func native(_ id: String) -> AccessibleElement? { inside(nativeSide, id) }
        func same(_ identifier: String) throws {
            _ = try waitInside(jsSide, identifier)
            _ = try waitInside(nativeSide, "native-\(identifier)")
            // A control that just appeared may still be settling into its layout.
            _ = try? waitUntil(timeout: .seconds(5)) {
                guard let a = js(identifier), let b = native("native-\(identifier)") else { return false }
                return abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
            }
            try assertSameSize(jsSide, identifier, nativeSide, "native-\(identifier)")
        }
        let lastJS = "js-last-action", lastNative = "native-last-action"

        for identifier in ["message-composer-scroll-view", "composer-attach-button", "open-skills-button", "conversation-plan-button",
                           "conversation-optimized-context-button", "conversation-goal-button",
                           "conversation-provider-menu", "model-picker-menu",
                           "schedule-task-button", "send-message-button"] {
            try same(identifier)
        }
        try assert(js("open-skills-button")?.name == "Skills" && native("native-open-skills-button")?.name == "Skills", "The Skills buttons are labelled Skills.")
        try assert(js("model-picker-menu")?.name == "Model: Sonnet 5.5, effort: Medium", "The model button's label: \(js("model-picker-menu")?.name ?? "nil")")
        try assert(native("native-model-picker-menu")?.name == "Model: Sonnet 5.5, effort: Medium", "The native model button's label.")
        try assert(js("conversation-provider-menu")?.name == "Provider: Claude", "The provider menu's label: \(js("conversation-provider-menu")?.name ?? "nil")")
        try assert(js("send-message-button")?.enabled == false, "Send is disabled while the draft is empty.")
        try assert(native("native-send-message-button")?.enabled == false, "The native Send is disabled while its draft is empty.")
        try assert(try waitFor(jsSide).bottom <= waitFor(nativeSide).top + 1, "The JavaScript composer sits above the native one.")
        try assert(showsText(jsSide, "Message…") && showsText(nativeSide, "Message…"), "Both editors show their placeholder.")
        // The box fills the 764-point column: its editor is the column less the box's 13-point padding.
        try assert(abs((js("message-composer-scroll-view")?.width ?? 0) - 738) <= 1, "The JavaScript composer is 764 points wide: \(js("message-composer-scroll-view")?.width ?? 0)")
        try assert(abs((native("native-message-composer-scroll-view")?.width ?? 0) - 738) <= 1, "The native composer is 764 points wide.")
        try attach("Composer: JavaScript above native, both empty")

        // Typing runs onChange and enables Send; Send runs its handler and clears the editor. Each side keeps its own text.
        try press(jsSide, "message-composer")
        try type("hello")
        try waitUntil(timeout: .seconds(5), "Typing ran onChange.") { pluginText(js(lastJS)) == "Last: edit" }
        try waitUntil(timeout: .seconds(5), "A draft enables Send.") { js("send-message-button")?.enabled == true }
        try assert(native("native-send-message-button")?.enabled == false, "The native composer keeps its own draft.")
        try assert(!showsText(jsSide, "Message…"), "A draft hides the placeholder.")
        try attach("Composer: text typed into the JavaScript editor")
        try press(jsSide, "send-message-button")
        try waitUntil(timeout: .seconds(5), "Send ran its handler with the draft.") { pluginText(js(lastJS)) == "Last: send hello" }
        try waitUntil(timeout: .seconds(5), "Send cleared the editor.") { showsText(jsSide, "Message…") && js("send-message-button")?.enabled == false }

        try press(nativeSide, "native-message-composer")
        try type("hi")
        try waitUntil(timeout: .seconds(5), "The native editor ran its action too.") {
            pluginText(native(lastNative)) == "Last: edit" && native("native-send-message-button")?.enabled == true
        }
        try press(nativeSide, "native-send-message-button")
        try waitUntil(timeout: .seconds(5), "The native Send ran its handler.") { pluginText(native(lastNative)) == "Last: send hi" }

        try assert(js("composer-attach-button")?.name == "Attach files", "The attach button is labelled Attach files.")
        try press(jsSide, "composer-attach-button")
        try waitUntil(timeout: .seconds(5), "The attach button ran onPress.") { pluginText(js(lastJS)) == "Last: attach" }

        // The Plan and Goal buttons toggle, and turning one on turns the other off.
        for (side, prefix, last) in [(jsSide, "", lastJS), (nativeSide, "native-", lastNative)] {
            func control(_ identifier: String) throws -> AccessibleElement { try waitInside(side, prefix + identifier) }
            try assert(try control("composer-attach-button").right <= control("open-skills-button").left, "\(prefix)The attach button leads the toolbar.")
            try assert(try control("open-skills-button").right <= control("conversation-plan-button").left, "\(prefix)Plan follows the Skills button.")
            try assert(try control("conversation-plan-button").right <= control("conversation-goal-button").left, "\(prefix)Goal follows Plan.")
            let optimized = try control("conversation-optimized-context-button")
            try assert(try control("conversation-plan-button").right <= optimized.left + 1, "\(prefix)Optimized context follows Plan.")
            try assert(try optimized.right <= control("conversation-goal-button").left + 1, "\(prefix)Goal follows Optimized context.")
            try assert(optimized.name == "Optimized context", "\(prefix)The Optimized context button's label: \(optimized.name)")
            try assert(optimized.value == "Off", "\(prefix)Optimized context starts off.")
            try assert(try orangePixelCount(optimized) < 5, "\(prefix)Optimized context has no orange highlight while off.")
            try click(optimized)
            try waitUntil(timeout: .seconds(5), "\(prefix)The Optimized context button turns on.") {
                pluginText(inside(side, last)) == "Last: optimized context on" && inside(side, prefix + "conversation-optimized-context-button")?.value == "On"
            }
            try waitUntil(timeout: .seconds(3), "\(prefix)Optimized context is highlighted orange while on.") {
                try orangePixelCount(control("conversation-optimized-context-button")) > 20
            }
            try assert(try control("conversation-plan-button").value == "Off", "\(prefix)Optimized context leaves Plan off.")
            try assert(try control("conversation-goal-button").value == "Off", "\(prefix)Optimized context leaves Goal off.")
            try click(control("conversation-optimized-context-button"))
            try waitUntil(timeout: .seconds(5), "\(prefix)Pressing Optimized context again turns it off.") {
                pluginText(inside(side, last)) == "Last: optimized context off" && inside(side, prefix + "conversation-optimized-context-button")?.value == "Off"
            }
            try assert(try control("conversation-plan-button").name == "Plan mode", "\(prefix)The Plan button is labelled Plan mode.")
            try assert(try control("conversation-plan-button").value == "Off", "Plan starts off.")
            try assert(try orangePixelCount(control("conversation-plan-button")) < 5, "\(prefix)Plan has no orange highlight while off.")
            try click(control("conversation-plan-button"))
            try waitUntil(timeout: .seconds(5), "The Plan button turns Plan mode on.") {
                pluginText(inside(side, last)) == "Last: plan on" && inside(side, prefix + "conversation-plan-button")?.value == "On"
            }
            try waitUntil(timeout: .seconds(3), "\(prefix)Plan is highlighted orange while on.") { try orangePixelCount(control("conversation-plan-button")) > 20 }
            try assert(try modeBackgroundTintFraction(control("conversation-plan-button")) > 0.25, "\(prefix)Plan's background is tinted orange while on.")
            try assert(try modeBackgroundTintFraction(control("conversation-goal-button")) < 0.05, "\(prefix)Goal's background has no orange tint while off.")
            _ = try waitInside(side, prefix + "start-implementing-button", timeout: .seconds(5))
            try click(control("conversation-plan-button"))
            try waitUntil(timeout: .seconds(5), "Pressing Plan again turns it off.") {
                pluginText(inside(side, last)) == "Last: plan off" && inside(side, prefix + "conversation-plan-button")?.value == "Off"
            }
            try waitUntil(timeout: .seconds(5), "Leaving Plan mode hides Start Implementing.") { inside(side, prefix + "start-implementing-button") == nil }
            try click(control("conversation-plan-button"))
            try waitUntil(timeout: .seconds(5), "\(prefix)Plan turns on again.") { inside(side, prefix + "conversation-plan-button")?.value == "On" }
        }
        try same("start-implementing-button")
        try same("conversation-plan-button")
        try attach("Composer: Plan on in both, highlighted orange, with Start Implementing")
        try attachRegionScreenshot([waitInside(jsSide, "composer-attach-button"), waitInside(jsSide, "conversation-goal-button")],
                                   named: "Composer: attach, Skills, Plan (on) and Goal, close up")
        try press(jsSide, "conversation-goal-button")
        try waitUntil(timeout: .seconds(5), "The Goal button turns goal entry on.") {
            pluginText(js(lastJS)) == "Last: goal on" && js("conversation-goal-button")?.value == "On"
        }
        try assert(js("conversation-plan-button")?.value == "Off", "Turning Goal on turns Plan off.")
        try waitUntil(timeout: .seconds(3), "Goal is highlighted orange while on.") { try orangePixelCount(waitInside(jsSide, "conversation-goal-button")) > 20 }
        try assert(try orangePixelCount(waitInside(jsSide, "conversation-plan-button")) < 5, "Plan loses its highlight when Goal turns on.")
        try assert(js("start-implementing-button") == nil, "Leaving Plan mode hides Start Implementing.")
        try assert(showsText(jsSide, "Set a goal to keep pursuing"), "Goal shows its placeholder.")
        try attach("Composer: Goal on, highlighted orange, Plan off")
        try attachRegionScreenshot([waitInside(jsSide, "composer-attach-button"), waitInside(jsSide, "conversation-goal-button")],
                                   named: "Composer: Goal on and Plan off, close up")
        try press(jsSide, "conversation-plan-button")
        try waitUntil(timeout: .seconds(5), "Turning Plan on turns Goal off.") {
            js("conversation-plan-button")?.value == "On" && js("conversation-goal-button")?.value == "Off"
        }
        try press(jsSide, "conversation-goal-button")
        try waitUntil(timeout: .seconds(5), "Goal turns on again.") { js("conversation-goal-button")?.value == "On" }
        try press(jsSide, "conversation-goal-button")
        try waitUntil(timeout: .seconds(5), "Pressing Goal again turns it off.") {
            pluginText(js(lastJS)) == "Last: goal off" && js("conversation-goal-button")?.value == "Off"
        }
        try assert(js("conversation-plan-button")?.value == "Off", "Plan stays off.")
        try assert(showsText(jsSide, "Message…"), "Leaving goal entry restores the message placeholder.")
        try press(jsSide, "conversation-provider-menu")
        try click(pluginsMenuRow("Codex"))
        try waitUntil(timeout: .seconds(5), "Choosing Codex ran onMenu and changed the provider's title.") {
            pluginText(js(lastJS)) == "Last: provider codex" && js("conversation-provider-menu")?.name == "Provider: Codex"
        }

        // The model popover.
        try press(jsSide, "model-picker-menu")
        try waitUntil(timeout: .seconds(5), "The model button ran onPress.") { pluginText(js(lastJS)) == "Last: model picker open" }
        let option = try waitFor("model-option-claude-opus-5-5", timeout: .seconds(5))
        try assert(try query("model-effort-slider") != nil, "The popover shows the effort slider.")
        // A checked model's button reads Selected; its checkmark is part of the button.
        try assert(try query("model-option-claude-sonnet-5-5")?.value == "Selected", "The current model is checked.")
        try assert(option.value == "Not selected", "Another model is not checked: \(option.value ?? "nil")")
        try attach("Composer: the JavaScript model popover")
        try click(option)
        try waitUntil(timeout: .seconds(5), "Choosing a model ran onPress and changed the model button.") {
            pluginText(js(lastJS)) == "Last: model claude-opus-5-5" && (js("model-picker-menu")?.name ?? "").hasPrefix("Model: Opus 5.5")
        }
        try waitUntil(timeout: .seconds(5), "The chosen model is checked instead.") {
            try query("model-option-claude-opus-5-5")?.value == "Selected" && query("model-option-claude-sonnet-5-5")?.value == "Not selected"
        }
        try click(waitFor("model-effort-slider"), atX: 0.95, y: 0.5)
        try waitUntil(timeout: .seconds(5), "Moving the slider ran onChange with the effort's value.") {
            pluginText(js(lastJS)) == "Last: effort xhigh" && js("model-picker-menu")?.name == "Model: Opus 5.5, effort: Extra High"
        }
        try keys("Escape")
        try waitUntil(timeout: .seconds(5), "Escape ran onDismiss.") { pluginText(js(lastJS)) == "Last: model picker closed" }
        try waitForAbsence("model-option-claude-opus-5-5", timeout: .seconds(5))
        try assert((native("native-model-picker-menu")?.name ?? "").hasPrefix("Model: Sonnet 5.5"), "The native composer keeps its own model.")

        try press(jsSide, "schedule-task-button")
        try waitUntil(timeout: .seconds(5), "The schedule button ran onPress.") { pluginText(js(lastJS)) == "Last: schedule open" }
        _ = try waitFor("schedule-hint", timeout: .seconds(5))
        try attach("Composer: the schedule popover")
    }

    // case-contract: test_plugin_skills_page_renders_from_atoms_like_native | The Plugin Catalog's Skills Page shows the Skills modal's header and skill list composed in JavaScript from atoms above the native SwiftUI header and list the Skills modal uses, built from the same atoms and sample data, each 403 points wide like the modal and opened by the Skills button (the same plain Button atom with the sparkles icon, labelled Skills). Both show the close button (an xmark capsule labelled Close), a header of the page's sparkles icon (labelled Skills, Rules & MCP) followed by the Skills | Rules | MCP segmented tabs, then the search field and a small New Skill button, a Jump to bar of Repo, Global and Built-in anchors with their counts below them, then one scrolling list with the Repo, Global and Built-in sections in order, each headed by a button that collapses or expands it with Built-in collapsed at first and an info icon whose hover hint (a Popover with hover on, not a tooltip) explains the section, and the hint below them; a repository section's skills share one card with hairlines between them, each a single line with only its name led by one provider icon (the Claude logo for a Claude-only skill, the Codex logo for a Codex-only skill, a green check for one both can use, none for a skill no provider can use), a Conflict or Invalid icon right of a broken skill's name, a small Fix button on a broken skill and the actions menu, with no switch or Use button: the menu starts with Use (disabled for a skill that is off or that no provider can use) and Disable, or Enable for a skill that is off, which shows grayed out, while its description, issue and location sit in a hover hint (a Popover with hover on, left of the row) and the description is also the row's accessibility hint; and an empty repository's empty state, each at the same size in both, and the JavaScript tree uses only atoms (Panel, Stack, Text, Icon, Label, Button, Spacer, Divider, Scroll, Segmented, TextField, Menu, PressArea, Popover, Overlay) with the Skills modal's identifiers. Clicking the JavaScript Built-in header runs its handler (Last: expand builtin) and shows its skills. Its large render commit shows operation and node counts in the catalog, and the bridge retains the full commit. Pressing the JavaScript Global anchor runs its handler (Last: jump global) and asks the list to scroll to Global (scrollTo global, a new scrollRequest on each press) while every section stays in the list, and an anchor expands a collapsed section. The menu's Use runs its handler (Last: use release-notes) without re-rendering any row, and its Disable runs onMenu (Last: toggle release-notes off), which grays the row out, disables Use and offers Enable, while the grayed-out row still responds to clicks; Enable turns it back on (Last: toggle release-notes on). Clicking a skill's text runs onPress (Last: open release-notes); pressing and holding it runs onLongPress, which starts selecting (Last: select release-notes): its row shows a checked checkbox and the accent highlight, the rows' own controls hide, built-in skills show no checkbox, and the search's row shows 1 selected with Fix, Delete and Done; a click on another row adds it (2 selected), and Done ends selecting (Last: done selecting). The actions menu runs onMenu with the chosen item's id (Last: menu release-notes edit), typing in the search runs onChange with the text, choosing Rules hides the anchors and the search, and the close button closes the JavaScript modal (Last: back) while the native one stays open, until the Skills button opens it again (Last: open). The search field raises no onPress, so pressing it is refused as invalid_argument.
    func test_plugin_skills_page_renders_from_atoms_like_native() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try openCatalogComposite("plugin-catalog-skills-page")
        let jsSide = "plugin-catalog-js-skills-page", nativeSide = "plugin-catalog-native-skills-page"
        let jsPath = try waitFor(jsSide).accessibilityPath
        let nativePath = try waitFor(nativeSide).accessibilityPath
        try assert(try query("plugin-error") == nil, "The JavaScript page renders without errors.")
        try assert(try query("plugin-node-error") == nil, "Every node on the JavaScript page has a registered atom.")

        // Each comparison panel stays mounted when its Skills card closes or reopens.
        func js(_ id: String) -> AccessibleElement? { (try? query(id, subtree: jsPath)) ?? nil }
        func native(_ id: String) -> AccessibleElement? { (try? query("native-\(id)", subtree: nativePath)) ?? nil }
        func jsElement(_ id: String, timeout: Duration = .seconds(10)) throws -> AccessibleElement { try waitFor(id, timeout: timeout) }
        func nativeElement(_ id: String, timeout: Duration = .seconds(10)) throws -> AccessibleElement { try waitFor("native-\(id)", timeout: timeout) }
        // One accessibility read of this page takes seconds, so checks that need no new state read
        // the elements they compare at once.
        func snapshot(_ ids: [String]) throws -> [String: AccessibleElement] {
            try queryEach(ids).filter { $0.value.width > 0 }
        }
        func same(_ ids: [String]) throws {
            let both = ids + ids.map { "native-\($0)" }
            var shown = try snapshot(both)
            if both.contains(where: { shown[$0] == nil }) {
                for id in ids { _ = try jsElement(id); _ = try nativeElement(id) }
                shown = try snapshot(both)
            }
            for id in ids {
                let a = try unwrap(shown[id], id), b = try unwrap(shown["native-\(id)"], "native-\(id)")
                try assert(abs(a.width - b.width) <= 1, "\(id) has the same width in both: \(a.width) vs \(b.width)")
                try assert(abs(a.height - b.height) <= 1, "\(id) has the same height in both: \(a.height) vs \(b.height)")
            }
        }
        func same(_ id: String) throws { try same([id]) }
        // The pages are as wide as the modal (403 points) and 520 tall, the native one below the
        // JavaScript one, and the catalog page scrolls down (and across, when the window is narrow).
        @discardableResult func reveal(_ id: String) throws -> AccessibleElement {
            for _ in 0..<24 {
                let parts = [id, "plugin-catalog-scroll", "plugin-catalog-skills-page-scroll"]
                var shown = try snapshot(parts)
                if shown[id] == nil { _ = try waitFor(id); shown = try snapshot(parts) }
                let page = try unwrap(shown["plugin-catalog-scroll"], "catalog scroll"), across = try unwrap(shown["plugin-catalog-skills-page-scroll"], "page scroll")
                guard let element = shown[id] else { continue }
                let fits = element.midY > page.top + 10 && element.midY < page.bottom - 10 && element.midX > across.left + 10 && element.midX < across.right - 10
                if fits { return element }
                // The wheel near the page's right edge, beside the 403-point pages: over a page's
                // own skills list the list would take the scroll and leave the catalog page.
                let x = String(min(page.right, across.right) - 12)
                if element.midY <= page.top + 10 || element.midY >= page.bottom - 10 {
                    _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", x, String(page.midY),
                                                         "click", "--repeat", "2", "--delay", "30", element.midY > page.midY ? "5" : "4"])
                } else {
                    _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", x, String(max(page.top, across.top) + 20),
                                                         "click", "--repeat", "2", "--delay", "30", element.midX > across.midX ? "7" : "6"])
                }
                Thread.sleep(forTimeInterval: 0.15)
            }
            throw LinuxUITestFailure(message: "\(id) should be on screen after scrolling the catalog page.")
        }
        // A row's details show only in its hover hint, a popover beside the row.
        @discardableResult func hint(_ id: String, row: String) throws -> AccessibleElement {
            for _ in 0..<3 {
                if let detail = try query(id) { return detail }
                let shown = try reveal(row)
                _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(shown.left + shown.width * 3 / 10), String(shown.midY)])
                if let detail = try? waitFor(id, timeout: .seconds(3)) { return detail }
                try hover(waitFor("skills-title"))
            }
            return try waitFor(id, timeout: .seconds(1))
        }
        let lastAction = "js-last-action"

        // Read the initial layout of both cards once, before any test action moves or changes them.
        _ = try jsElement("skills-collapse-builtin")
        _ = try nativeElement("skills-collapse-builtin")
        let anchors = ["repo", "global", "builtin"]
        try same(["open-skills-button", "skills-page", "skills-back-button", "skills-title", "skills-kind-picker", "skills-tab-picker", "skills-search", "new-skill-button",
                  "skills-provider-timing", "skills-repo-section-login-app", "skill-row-release-notes", "skill-row-review-login", "skill-row-broken-skill",
                  "skill-name-release-notes", "skill-provider-release-notes-both", "skill-actions-release-notes",
                  "skill-conflict-review-login", "skill-fix-review-login", "skill-invalid-broken-skill",
                  "skill-fix-broken-skill", "skills-repo-section-docs-site", "skills-empty-docs-site", "skills-collapse-repo", "skills-collapse-builtin"]
                 + anchors.flatMap { ["skills-anchor-\($0)", "skills-group-\($0)"] })
        let initialIDs = ["open-skills-button", "skills-title", "skills-page", "skills-tab-picker", "skills-anchor-global", "skills-collapse-repo",
                          "skills-group-repo", "skills-group-global", "skills-group-builtin", "skills-back-button", "skills-kind-picker",
                          "skills-search", "new-skill-button", "skills-collapse-builtin", "skill-row-simplify"]
        let initial = try snapshot(initialIDs + initialIDs.map { "native-\($0)" })
        func shown(_ id: String) throws -> AccessibleElement { try unwrap(initial[id], id) }
        try assert(initial["open-skills-button"]?.name == "Skills" && initial["native-open-skills-button"]?.name == "Skills", "The Skills buttons are labelled Skills.")
        try assert(initial["skills-title"]?.name == "Skills, Rules & MCP" && initial["native-skills-title"]?.name == "Skills, Rules & MCP", "The header's icon names the page.")
        try assert(abs((initial["skills-page"]?.width ?? 0) - 403) <= 1, "Each page is as wide as the modal, 403 points: \(initial["skills-page"]?.width ?? 0)")
        try assert(initial["skills-tab-picker"]?.name == "Jump to", "The anchors are labelled Jump to.")
        try assert(initial["skills-anchor-global"]?.name == "Global", "The Global anchor is labelled Global.")
        for prefix in ["", "native-"] {
            let repo = try shown("\(prefix)skills-group-repo"), global = try shown("\(prefix)skills-group-global"), builtin = try shown("\(prefix)skills-group-builtin")
            try assert(repo.top < global.top, "Repo comes before Global in the one list.")
            try assert(global.top < builtin.top, "Global comes before Built-in in the one list.")
        }
        try assert(abs((initial["skills-title"]?.width ?? 0) - 26) <= 1, "The header shows the page's icon, not its title: \(initial["skills-title"]?.width ?? 0)")
        for prefix in ["", "native-"] {
            let close = try shown("\(prefix)skills-back-button"), title = try shown("\(prefix)skills-title"), kinds = try shown("\(prefix)skills-kind-picker")
            let anchors = try shown("\(prefix)skills-tab-picker"), search = try shown("\(prefix)skills-search"), newSkill = try shown("\(prefix)new-skill-button")
            let page = try shown("\(prefix)skills-page")
            try assert(abs(kinds.midY - title.midY) <= 4, "The Skills | Rules | MCP tabs sit in the header, in the title's place.")
            try assert(kinds.left >= title.right, "The tabs follow the header's icon.")
            try assert(kinds.right <= close.left, "The close button stays at the header's end.")
            try assert(abs(search.midY - newSkill.midY) <= 8, "The search and New Skill share one row.")
            try assert(search.top >= kinds.bottom, "The search row sits below the header.")
            try assert(anchors.top >= search.bottom, "The anchors sit on their own row below the search.")
            // The card is a narrow column, so the search fills what New Skill leaves of the row.
            try assert(newSkill.left - search.right < 24, "The search reaches New Skill.")
            try assert(Double(search.width) > Double(page.width) * 0.4, "The search fills its row.")
            try assert(newSkill.right <= page.right, "New Skill fits inside the card.")
        }
        try assert(try shown("skills-page").bottom <= shown("native-skills-page").top, "The JavaScript page sits above the native one.")
        try assert(try queryInside("skills-kind-picker").contains { $0.label == "Skills" && $0.selected }, "The page opens on Skills.")
        // Built-in starts collapsed; its header expands it on each side.
        for prefix in ["", "native-"] {
            try assert(try shown("\(prefix)skills-collapse-builtin").value == "Collapsed", "Built-in starts collapsed.")
            try assert(initial["\(prefix)skill-row-simplify"] == nil, "A collapsed group hides its skills.")
        }
        try assert(initial["skills-collapse-repo"]?.value == "Expanded", "Repo starts expanded.")
        // A section's info icon explains it in a hover hint once the pointer rests on it.
        try assert(try query("skills-intro-repo-hint") == nil, "The intro stays hidden until the pointer rests on its icon.")
        let intro = try reveal("skills-intro-repo")
        try hover(intro)
        let introHint = try waitFor("skills-intro-repo-hint", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: introHint).hasPrefix("Skills in the task's repositories") || pluginText(introHint).hasPrefix("Skills in the task's repositories"),
                   "The hint explains the Repo section: \(introHint.label)")
        try assert(introHint.top > intro.bottom - 1, "The hint opens below the icon.")
        try hover(waitFor("skills-title"))
        try waitForAbsence("skills-intro-repo-hint", timeout: .seconds(3))
        try reveal("skills-page")
        try attach("The JavaScript Skills modal: tabs in the header, Built-in collapsed", elementID: "skills-page")
        try click(reveal("skills-collapse-builtin"))
        try moveMouseAway()
        try waitUntil(timeout: .seconds(20), "Built-in's header expands it.") {
            let shown = try snapshot([lastAction, "skill-row-simplify"])
            return pluginText(shown[lastAction]) == "Last: expand builtin" && shown["skill-row-simplify"] != nil
        }
        let readout = try reveal("plugin-last-commit")
        let inlineText = readout.text ?? readout.name
        try assert(inlineText.range(of: #"^Commit 2: \d+ ops, \d+ nodes$"#, options: .regularExpression) != nil,
                   "Expanding Built-in shows a compact commit summary: \(inlineText)")
        try assert(readout.value?.contains(" → nodes ") == true,
                   "GTK exposes the full commit through the readout's accessibility value.")
        try moveMouseAway()
        try attach("Compact commit summary after expanding Built-in", elementID: "plugin-last-commit")
        try assert(js("skills-collapse-builtin")?.value == "Expanded", "Built-in reads Expanded.")
        try assert(native("skill-row-simplify") == nil, "The native page keeps Built-in collapsed.")
        try click(reveal("native-skills-collapse-builtin"))
        try moveMouseAway()
        try waitUntil(timeout: .seconds(20), "The native header expands it too.") { native("skill-row-simplify") != nil }
        try assert(try rowBadge("skill-provider-simplify-claude")?.label == "Claude only", "A Claude-only skill shows the Claude logo.")
        try assert(try rowBadge("skill-provider-skill-creator-codex")?.label == "Codex only", "A Codex-only skill shows the Codex logo.")
        try assert(try rowBadge("skill-provider-release-notes-both")?.label == "Claude and Codex", "A skill both agents use shows the green check.")
        try same(["skill-provider-simplify-claude", "skill-provider-skill-creator-codex"])
        try reveal("skills-group-builtin")
        try attach("Built-in expanded: the Claude and Codex logos", elementID: "skills-group-builtin")
        for prefix in ["", "native-"] {
            try assert(try !queryInside("\(prefix)skill-row-release-notes").contains { $0.label == "Draft release notes from the merged pull requests." },
                       "A row shows only the skill's name, not its description.")
        }
        try assert(try query("skill-description-release-notes") == nil, "The details stay hidden until the pointer rests on the row.")
        try assert(pluginText(try hint("skill-description-release-notes", row: "skill-row-release-notes")) == "Draft release notes from the merged pull requests.", "The hint shows the description.")
        try assert(pluginText(try hint("skill-location-release-notes", row: "skill-row-release-notes")) == ".agents/skills", "The hint shows the location.")
        let rowParts = try snapshot(["", "native-"].flatMap { prefix in
            ["skill-provider-release-notes-both", "skill-provider-release-notes-claude", "skill-provider-review-login-both", "skill-name-review-login", "skill-conflict-review-login"].map { prefix + $0 }
        })
        for prefix in ["", "native-"] {
            try assert(rowParts["\(prefix)skill-provider-release-notes-both"] != nil, "The row carries one provider icon.")
            try assert(rowParts["\(prefix)skill-provider-release-notes-claude"] == nil, "No separate Claude badge.")
            let badge = try unwrap(rowParts["\(prefix)skill-provider-review-login-both"]), name = try unwrap(rowParts["\(prefix)skill-name-review-login"])
            let conflict = try unwrap(rowParts["\(prefix)skill-conflict-review-login"])
            try assert(badge.right < name.left, "\(prefix)The provider icon leads the skill's name.")
            try assert(conflict.left > name.right, "\(prefix)The warning stays right of the name.")
        }
        _ = try hint("skill-hint-release-notes", row: "skill-row-release-notes")
        try assert(try queryInside("skill-hint-release-notes", id: "skill-provider-*").isEmpty, "The provider icon is on the row, not in the hint.")
        try assert(try hint("skill-hint-release-notes", row: "skill-row-release-notes").midX < waitFor("skill-row-release-notes").midX, "The hint shows left of the row.")
        try attach("Skills page: the JavaScript hover hint of release-notes")
        // A hint closes when the pointer leaves its row, so read each one's size while it shows.
        let jsHint = try hint("skill-hint-release-notes", row: "skill-row-release-notes")
        try attach("The JavaScript hint of release-notes", elementID: "skill-hint-release-notes")
        let nativeHint = try hint("native-skill-hint-release-notes", row: "native-skill-row-release-notes")
        try assert(abs(jsHint.width - nativeHint.width) <= 1 && abs(jsHint.height - nativeHint.height) <= 1,
                   "Both hints have the same size: \(jsHint.bounds) vs \(nativeHint.bounds)")
        try assert(!pluginText(try hint("skill-issue-review-login", row: "skill-row-review-login")).isEmpty, "A conflicting skill's hint explains its issue.")
        try waitForAbsence("skill-hint-release-notes", timeout: .seconds(3))
        try assert(js("skill-text-release-notes")?.name == "release-notes" && native("skill-text-release-notes")?.name == "release-notes", "Both skills start on.")
        try assert(try queryInside("skill-row-release-notes").allSatisfy { $0.checked != true && !($0.id ?? "").contains("switch") }, "A row has no switch; Enable and Disable are in its menu.")
        try assert(try !queryInside("skill-row-release-notes", id: "name:Use").contains { $0.width > 0 }, "A row has no Use button; Use is in its menu.")
        _ = try hint("skill-hint-broken-skill", row: "skill-row-broken-skill")
        try assert(try queryAll("skill-provider-broken-skill*").isEmpty, "No provider icon shows for an invalid skill.")
        try click(reveal("skill-actions-broken-skill"))
        let brokenUse = try waitFor("skill-use-broken-skill", timeout: .seconds(5))
        try assert(!brokenUse.enabled, "No provider can use an invalid skill.")
        try keys("Escape")
        try waitForAbsence("skill-use-broken-skill", timeout: .seconds(5))
        try moveMouseAway()
        try assert(js("skill-actions-release-notes")?.name == "Actions for release-notes", "The actions menu is labelled for its skill.")
        try reveal("skills-empty-docs-site")
        try assert(pluginText(js("skills-empty-docs-site")) == "No skills in docs-site.", "An empty repository says so.")
        try reveal("skills-page")
        try attach("Skills page: JavaScript above native, every section in one list")
        try attach("The JavaScript Skills modal card", elementID: "skills-page")

        // An anchor scrolls its side's list to the section; every section stays listed.
        func offset(_ group: String, in list: String) throws -> Int { try waitFor(group).top - waitFor(list).top }
        // The sample list overflows only a little, so start the JavaScript one at its top.
        try click(reveal("skills-anchor-repo"))
        try waitUntil(timeout: .seconds(90), "The Repo anchor scrolls the JavaScript list to its top.") {
            guard let current = try? snapshot([lastAction, "skills-group-repo", "skills-list"]),
                  let group = current["skills-group-repo"], let list = current["skills-list"] else { return false }
            return pluginText(current[lastAction]) == "Last: jump repo" && abs(group.top - list.top) < 20
        }
        let jsBefore = try offset("skills-group-global", in: "skills-list"), nativeBefore = try offset("native-skills-group-global", in: "native-skills-list")
        try click(reveal("skills-anchor-global"))
        try waitUntil(timeout: .seconds(5), "The Global anchor ran its handler.") { pluginText(js(lastAction)) == "Last: jump global" }
        try waitUntil(timeout: .seconds(5), "The Global anchor scrolled the JavaScript list toward Global.") {
            let now = try offset("skills-group-global", in: "skills-list")
            return now < jsBefore - 10 || abs(now) < 40
        }
        try assert(js("skill-row-release-notes") != nil && js("skill-row-shared-notes") != nil && js("skill-row-simplify") != nil, "Every expanded section stays in the list.")
        try assert(abs(try offset("native-skills-group-global", in: "native-skills-list") - nativeBefore) <= 2, "The native list keeps its own scroll.")
        _ = try hint("skill-linked-shared-notes", row: "skill-row-shared-notes")
        try assert(js("skill-text-quiet-skill")?.name == "quiet-skill, off", "A skill that is off says so (and is grayed out): \(js("skill-text-quiet-skill")?.name ?? "nil")")
        try attach("Skills page: the JavaScript Global anchor scrolled its list")
        try click(reveal("native-skills-anchor-global"))
        try waitUntil(timeout: .seconds(5), "The native anchor runs its own handler.") { pluginText(native("last-action")) == "Last: jump global" }
        try waitUntil(timeout: .seconds(5), "Both lists scroll Global to the same place.") {
            try abs(offset("native-skills-group-global", in: "native-skills-list") - offset("skills-group-global", in: "skills-list")) < 2
        }
        try same(["skill-row-shared-notes", "skill-row-quiet-skill", "skill-actions-quiet-skill"])
        try click(reveal("skills-anchor-repo"))
        try waitUntil(timeout: .seconds(5), "The Repo anchor ran its handler.") { pluginText(js(lastAction)) == "Last: jump repo" }
        try click(reveal("native-skills-anchor-repo"))

        // The menu's Use runs its handler; Disable grays the row out, turns Use off and offers Enable.
        func openMenu(_ actions: String, showing identifier: String) throws -> AccessibleElement {
            try hover(reveal(actions))
            Thread.sleep(forTimeInterval: 0.3)
            try click(waitFor(actions))
            return try waitFor(identifier, timeout: .seconds(5))
        }
        let use = try openMenu("skill-actions-release-notes", showing: "skill-use-release-notes")
        try assert(use.enabled && (try query("skill-toggle-release-notes"))?.name == "Disable", "An enabled skill's menu offers Use and Disable.")
        try click(use)
        try waitUntil(timeout: .seconds(5), "Use ran its JavaScript handler.") { pluginText(js(lastAction)) == "Last: use release-notes" }
        try waitUntil(timeout: .seconds(5), "Use changed only the readout: \(pluginText(js("plugin-last-commit")))") {
            pluginText(js("plugin-last-commit")).contains(": text → node ")
        }
        try click(openMenu("skill-actions-release-notes", showing: "skill-toggle-release-notes"))
        try waitUntil(timeout: .seconds(5), "Disable turned the skill off.") {
            js("skill-text-release-notes")?.name == "release-notes, off" && pluginText(js(lastAction)) == "Last: toggle release-notes off"
        }
        try assert(native("skill-text-release-notes")?.name == "release-notes", "The native page keeps its own state.")
        let disabledUse = try openMenu("skill-actions-release-notes", showing: "skill-use-release-notes")
        try assert(!disabledUse.enabled, "Turning a skill off disables Use.")
        try assert((try query("skill-toggle-release-notes"))?.name == "Enable", "A skill that is off offers Enable.")
        try attach("Skills page: release-notes turned off, grayed out, its menu offering Enable")
        try keys("Escape")
        try waitForAbsence("skill-use-release-notes", timeout: .seconds(5))
        try click(reveal("skill-text-release-notes"))
        try waitUntil(timeout: .seconds(5), "A grayed-out skill still responds to a click.") { pluginText(js(lastAction)) == "Last: open release-notes" }
        try click(openMenu("skill-actions-release-notes", showing: "skill-toggle-release-notes"))
        try waitUntil(timeout: .seconds(5), "Enable turned it back on.") {
            js("skill-text-release-notes")?.name == "release-notes" && pluginText(js(lastAction)) == "Last: toggle release-notes on"
        }

        // A click on a skill's text opens it; a press and hold starts selecting.
        try click(reveal("skill-text-release-notes"))
        try waitUntil(timeout: .seconds(5), "A click on the skill ran onPress.") { pluginText(js(lastAction)) == "Last: open release-notes" }
        try press(reveal("skill-row-release-notes"), duration: 1.0)
        try waitUntil(timeout: .seconds(5), "A press and hold ran onLongPress.") { pluginText(js(lastAction)) == "Last: select release-notes" }
        _ = try waitFor("skills-selection-count", timeout: .seconds(5))
        let selecting = try snapshot(["skills-selection-count", "skill-select-release-notes", "skill-select-review-login", "skill-actions-release-notes",
                                      "skills-search", "skills-fix-selected", "skills-delete-selected", "skills-selection-done", "skills-page",
                                      "skills-kind-picker", "skills-tab-picker", "native-skill-actions-release-notes"])
        func selected(_ id: String) throws -> AccessibleElement { try unwrap(selecting[id], id) }
        try assert(pluginText(selecting["skills-selection-count"]) == "1 selected", "Selecting shows 1 selected.")
        try assert(selecting["skill-select-release-notes"]?.name == "Selected", "The pressed skill's checkbox is checked.")
        try assert(selecting["skill-select-review-login"]?.name == "Not selected", "Another skill's checkbox is not.")
        try assert(selecting["skill-actions-release-notes"] == nil, "Selecting hides a row's own controls.")
        try assert(selecting["skills-search"] == nil, "Selecting replaces the search with the selection's actions.")
        try assert(selecting["skills-fix-selected"] != nil && selecting["skills-delete-selected"] != nil && selecting["skills-selection-done"] != nil, "The selection's actions show.")
        let done = try selected("skills-selection-done"), count = try selected("skills-selection-count"), page = try selected("skills-page")
        try assert(done.top >= (try selected("skills-kind-picker")).bottom, "While selecting, the actions replace the search on its row below the header.")
        try assert(abs(done.midY - count.midY) <= 4, "The selection's count and actions share one row.")
        try assert(done.bottom <= (try selected("skills-tab-picker")).top, "The anchors stay on their own row below the selection's actions.")
        try assert(count.left >= page.left && done.right <= page.right, "The selection's row fits the narrow card.")
        try assert(selecting["skills-fix-selected"]?.enabled == false, "Nothing selected is broken, so nothing can be fixed.")
        // The button's label is its Label atom's text, or the text inside it.
        func readsFix(_ id: String) -> Bool { accessibleLabelOrValue(of: (try? query(id)) ?? nil) == "Fix" || ((try? queryInside(id)) ?? []).contains { $0.label == "Fix" } }
        try assert(readsFix("skills-fix-selected"), "The selection's fix button reads Fix, short enough for the narrow modal.")
        // Each option is its widest element by name: GTK keeps a disabled option's label sensitive.
        let options = Dictionary(grouping: try queryInside("skills-kind-picker").filter { $0.id != "skills-kind-picker" && !$0.name.isEmpty }, by: \.name)
            .compactMap { $0.value.max { $0.width * $0.height < $1.width * $1.height } }
        try assert(!options.isEmpty && options.allSatisfy { !$0.enabled }, "The kind picker is locked while selecting: \(options.map { "\($0.name) \($0.enabled)" })")
        try assert(selecting["native-skill-actions-release-notes"] != nil, "The native page isn't selecting.")
        try attach("Skills page: selecting in JavaScript")
        // While selecting, the row's text area is part of the row, so a click on the row's middle lands on it.
        try reveal("skill-row-review-login")
        try clickSkillRow("review-login")
        try waitUntil(timeout: .seconds(5), "A click on another row adds it.") { pluginText(js("skills-selection-count")) == "2 selected" }
        try waitUntil(timeout: .seconds(5), "A selected conflict can be fixed.") { js("skills-fix-selected")?.enabled == true }
        try click(reveal("skills-anchor-builtin"))
        try waitUntil(timeout: .seconds(5), "The Built-in anchor ran its handler.") { pluginText(js(lastAction)) == "Last: jump builtin" }
        _ = try waitFor("skill-row-simplify", timeout: .seconds(5))
        try assert(js("skill-select-simplify") == nil, "A built-in skill shows no checkbox.")
        try press(reveal("native-skill-text-release-notes"), duration: 1.0)
        _ = try waitFor("native-skills-selection-count", timeout: .seconds(5))
        try assert(readsFix("native-skills-fix-selected"), "The native selection's fix button reads Fix too.")
        try same(["skills-fix-selected", "skills-delete-selected", "skills-selection-done"])
        // The JavaScript page reads "2 selected" and the native one "1 selected". Inter's digits are
        // proportional, so its 2 is up to 2 points wider than its 1 at this size (a batch run measured
        // 60 against 58); the height and the rest of the row match exactly.
        let counts = try snapshot(["skills-selection-count", "native-skills-selection-count"])
        let jsCount = try unwrap(counts["skills-selection-count"], "skills-selection-count")
        let nativeCount = try unwrap(counts["native-skills-selection-count"], "native-skills-selection-count")
        try assert((0...3).contains(jsCount.width - nativeCount.width), "skills-selection-count differs only by its digit: \(jsCount.width) vs \(nativeCount.width)")
        try assert(abs(jsCount.height - nativeCount.height) <= 1, "skills-selection-count has the same height in both: \(jsCount.height) vs \(nativeCount.height)")
        try click(reveal("skills-anchor-repo"))
        _ = try waitFor("skill-select-release-notes", timeout: .seconds(5))
        try same(["skill-row-release-notes", "skill-select-release-notes"])
        try click(reveal("skills-selection-done"))
        try waitUntil(timeout: .seconds(5), "Done ends selecting.") { js("skills-selection-count") == nil && pluginText(js(lastAction)) == "Last: done selecting" }
        _ = try waitFor("skill-actions-release-notes", timeout: .seconds(5))
        try click(reveal("native-skills-selection-done"))

        // The actions menu runs onMenu with the chosen item's id.
        let edit = try openMenu("skill-actions-release-notes", showing: "skill-edit-release-notes")
        try assert(try query("name:Move to docs-site") != nil && query("name:Delete…") != nil, "It lists the skill's moves and Delete.")
        try attach("Skills page: the JavaScript actions menu open")
        try click(edit)
        try waitUntil(timeout: .seconds(5), "onMenu received the item's id.") { pluginText(js(lastAction)) == "Last: menu release-notes edit" }

        // Search runs onChange with the text; Rules hides the anchors and search.
        try click(reveal("skills-search"))
        try type("rel")
        try waitUntil(timeout: .seconds(5), "Typing in the search ran onChange with the text.") { pluginText(js(lastAction)) == "Last: search rel" }
        try reveal("skills-kind-picker")
        try selectSkillsTab("Rules", picker: "skills-kind-picker")
        try waitUntil(timeout: .seconds(5), "Rules hides the anchors and the search.") { js("skills-tab-picker") == nil && js("skills-search") == nil }
        try waitUntil(timeout: .seconds(5), "Choosing Rules ran its handler.") { pluginText(js(lastAction)) == "Last: kind rules" }
        try assert(native("skills-tab-picker") != nil, "The native page stays on Skills.")
        try attach("Skills page: JavaScript on Rules, native on Skills")
        try reveal("skills-kind-picker")
        try selectSkillsTab("Skills", picker: "skills-kind-picker")
        _ = try waitFor("skills-tab-picker", timeout: .seconds(5))

        // Back closes the JavaScript page; the Skills button opens it again.
        try click(reveal("skills-back-button"))
        try waitUntil(timeout: .seconds(90), "Back closed the JavaScript page and updated the readout.") {
            let closed = try snapshot(["skills-page", lastAction])
            return closed["skills-page"] == nil && pluginText(closed[lastAction]) == "Last: back"
        }
        try assert(native("skills-page") != nil, "The native page stays open.")
        try click(reveal("open-skills-button"))
        _ = try waitFor("skills-page", timeout: .seconds(90))
        try waitUntil(timeout: .seconds(5), "The Skills button opened the page again.") { pluginText(js(lastAction)) == "Last: open" }
        try assert(pluginText(native("last-action")) == "Last: done selecting", "The native page keeps its own state.")
        try attach("Skills page: the Skills button reopened the JavaScript page")
    }

    // case-contract: test_codex_stop_during_turn_launch_stops_before_agent_starts | A Stop that arrives while Codex is still starting the thread moves the task out of In Progress at once, before Codex answers. Nothing of the message is sent: the send ends with turn_stopped, no turn starts, the prompt returns to the draft with no failure reason, and the task returns to the status it had before the send. A steer sent for that message before the Stop is stopped with it: it ends with turn_stopped, is not queued and never runs as a turn of its own. A follow-up queued during that launch stays in the queue, marked as needing the user's action, and does not run. A Stop that arrives after turn/start was sent but before Codex acknowledged the turn also leaves In Progress at once, and Codex's turn/interrupt follows as soon as the turn has its ID, leaving the task in Waiting Response. Reading history before dispatch and during launch leaves the task free of a restart notice. A stale empty draft save does not erase the restored draft. The window can read history and Stop before dispatching a follow-up with a response comment; after the Stop catches the launch, the text and comment return to the composer. In the window double-clicking Send leaves one launch active. A later Stop replaces Stop at once while the provider is still held; the stopped steer's bubble leaves the transcript and its text returns to the composer with the stopped message, without an error. Before the prompt is recorded, bridge history reports it as unrecorded and opening the task during that hold shows exactly one pending bubble.
    func test_codex_stop_during_turn_launch_stops_before_agent_starts() throws {
        let title = "Codex stop during launch"
        let prompt = "Hold until stopped."
        let steerText = "Steer the message that is about to be stopped."
        let followUpText = "Run this follow-up after the stopped message."
        let executable = try prepareLaunchFixture(provider: "codex", name: "codex-fixture-hold-interrupt")
        let taskID = try createLaunchTask(title: title, provider: "codex")
        let priorStatus = try unwrap(try taskRecord(id: taskID)?["status"] as? String)

        // Stopped while the thread is starting: nothing was sent yet.
        try writeLaunchMarker(executable, "thread-start-pause")
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: title)
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type(prompt)
        let sentText = composerText()
        try assert(sentText == prompt, "The composer holds the prompt: \(sentText)")
        // Keep the injected clicks close enough to fall within the composer's 200 ms Stop guard.
        try doubleClick(waitFor("send-message-button"), intervalMilliseconds: 20)
        try waitUntil(timeout: .seconds(15), "Codex should be held while starting the thread.") { self.launchMarkerExists(executable, "thread-start-ready") }
        let stop = try waitFor("pause-response-button", timeout: .seconds(5))
        try assert(stop.enabled, "Double-clicking Send must leave the launch active.")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "The launch remains in progress.")
        _ = try runCLI(["conversation", "history", taskID])
        try assert(try taskRecord(id: taskID)?["statusMessage"] == nil, "Reading history does not add a restart notice.")
        try assert(try queryAll("user-message-*").count == 1, "Only one message was submitted.")
        try click(waitFor("message-composer"))
        try type(steerText)
        try keys("ctrl+Return")
        try waitUntil(timeout: .seconds(2), "The steer should join the transcript at once.") { try self.transcriptMessage(steerText) != nil }
        try click(waitFor("message-composer"))
        try type(followUpText)
        try click(waitFor("composer-queue-message-button"))
        let followUpID = try waitForQueuedMessage(taskID, text: followUpText, "Queue should save a follow-up while Codex is still starting the conversation.")
        _ = try waitFor("queued-message-text-\(followUpID)", timeout: .seconds(2))
        try attach("Codex launch: Stop is available while the thread starts")
        try attach("Codex launch: the Stop button while the thread starts", elementID: "pause-response-button")
        try click(waitFor("pause-response-button"))
        try waitForAbsence("pause-response-button", timeout: .seconds(2))
        try assert(try query("send-message-button") != nil, "Stop gives way to Send.")
        try waitUntil(timeout: .seconds(5), "Stop should move the task out of In Progress while Codex is still starting.") {
            try self.taskRecord(id: taskID)?["status"] as? String != "In Progress"
        }
        try attach("Codex launch: stopped at once while the thread starts")
        try? FileManager.default.removeItem(atPath: executable + ".thread-start-pause")
        try writeLaunchMarker(executable, "thread-start-release")
        try waitUntil(timeout: .seconds(15), "The stopped message and its stopped steer should return to the composer: \(composerText())") {
            let value = self.composerText()
            return value.contains(sentText) && value.contains(steerText)
        }
        let returnedText = composerText()
        try assert(returnedText.count == sentText.count + steerText.count + 1, "Each stopped text returns once: \(returnedText.debugDescription)")
        _ = try waitFor("send-message-button", timeout: .seconds(5))
        let keptRows = queuedMessages(taskID)
        try assert(keptRows.compactMap { $0["id"] as? String } == [followUpID], "The stopped steer must not be queued; only the queued follow-up stays.")
        try assert(keptRows.first?["state"] as? String == "needsAction", "A follow-up queued for a stopped message waits for the user instead of running.")
        _ = try waitFor("queued-message-needs-action-\(followUpID)", timeout: .seconds(5))
        try assert(try queryAll("user-message-*").isEmpty, "A message stopped before it was sent should leave the transcript.")
        try attach("Codex launch: the queued follow-up waits for the user after the stop")
        try click(waitFor("remove-queued-message-\(followUpID)"))
        try waitUntil(timeout: .seconds(5), "The kept follow-up can be removed.") { self.queuedMessages(taskID).isEmpty }
        try assert(try query("codex-chat-error") == nil, "A user's stop is not an error.")
        try assert(try taskRecord(id: taskID)?["status"] as? String == priorStatus, "A message stopped before it was sent leaves the task where it was.")
        try waitUntil(timeout: .seconds(5), "The returned text is saved as the draft.") { try self.taskRecord(id: taskID)?["savedPrompt"] as? String == returnedText }
        try assert(try taskRecord(id: taskID)?["statusMessage"] as? String == nil, "A user's stop leaves no failure reason.")
        try assert(!launchMarkerExists(executable, "interrupt-ready"), "No Codex turn may start for a message stopped before it was sent.")
        try attach("Codex launch: the stopped message is back in the composer")

        // Stopped after turn/start was sent, before Codex acknowledged the turn.
        try writeLaunchMarker(executable, "turn-start-pause")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "Codex should hold its turn/start answer.") { self.launchMarkerExists(executable, "turn-start-ready") }
        try assert(try waitFor("pause-response-button", timeout: .seconds(5)).enabled, "Stop should work before Codex acknowledges the turn.")
        try click(waitFor("pause-response-button"))
        _ = try waitFor("send-message-button", timeout: .seconds(2))
        try assert(try query("pause-response-button") == nil, "Send replaces Stop.")
        try attach("Codex launch: Send before Codex acknowledged the turn")
        try attach("Codex launch: the Send button before the turn is acknowledged", elementID: "send-message-button")
        try waitForStatus(taskID, "Waiting Response", timeout: .seconds(5))
        try assert(!launchMarkerExists(executable, "interrupt-received"), "Codex cannot be interrupted before the turn has an ID.")
        try writeLaunchMarker(executable, "turn-start-release")
        try waitUntil(timeout: .seconds(15), "The interrupt should follow as soon as the turn has its ID.") { self.launchMarkerExists(executable, "interrupt-received") }
        try assert(try query("pause-response-button") == nil, "The stopped turn starting late must not bring Stop back.")
        try writeLaunchMarker(executable, "interrupt-release")
        try waitUntil(timeout: .seconds(15), "The stopped turn should settle.") { self.activeThreadIDs() == [] }
        try assert(try query("send-message-button") != nil, "The stopped turn stays resumable.")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Waiting Response", "The task waits.")
        try assert(try taskRecord(id: taskID)?["statusMessage"] as? String == nil, "No failure reason.")

        let history = try cli(["conversation", "history", taskID])
        let historyMessages = try unwrap(history["messages"] as? [[String: Any]])
        let source = try unwrap(historyMessages.last { $0["role"] as? String == "user" })
        let sourceID = try unwrap(source["id"] as? String)
        let sourceText = try unwrap(source["text"] as? String)
        let comment: [[String: Any]] = [[
            "id": UUID().uuidString, "messageID": sourceID, "blockID": 0,
            "startOffset": 0, "endBlockID": 0, "endOffset": 4, "text": String(sourceText.prefix(4)),
            "comment": "Clarify this response.", "pending": true
        ]]
        let commentJSON = String(decoding: try JSONSerialization.data(withJSONObject: comment), as: UTF8.self)
        _ = try runCLI(["task", "comments", taskID, "--json", commentJSON])
        _ = try runCLI(["conversation", "context-mode", taskID, "set", "optimized"])
        try backToBoard()
        try openTask(named: title)
        _ = try waitFor("pending-comment-count")
        let followUp = "Keep this stopped follow-up."
        try click(waitFor("message-composer"))
        try type(followUp)
        try writeLaunchMarker(executable, "thread-start-pause")
        for marker in ["thread-start-ready", "thread-start-release"] {
            try? FileManager.default.removeItem(atPath: executable + "." + marker)
        }
        // Hold the real task lock while the window attempts to save its predispatch draft.
        let barrier = try LinuxRecordLockBarrier(path: dataDirectory.appendingPathComponent("task-operation-locks/\(taskID).lock").path)
        defer { try? barrier.release() }
        let diagnosticCount = try diagnosticEvents().count
        try keys("Return")
        _ = try waitFor("pause-response-button", timeout: .seconds(2))
        try waitForAbsence("pending-comment-count", timeout: .seconds(2))
        let historyRead = try startCLIProcess(["conversation", "history", taskID])
        try waitUntil(timeout: .seconds(3), "History reaches the daemon during preflight.") {
            try self.diagnosticEvents().dropFirst(diagnosticCount).contains { row in
                row["event"] as? String == "bridge.request.started"
                    && row["command"] as? String == "conversation.history"
                    && row["argument.taskID"] as? String == taskID
            }
        }
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Waiting Response", "The daemon has yet to receive the send.")
        try assert(try taskRecord(id: taskID)?["statusMessage"] as? String == nil, "History must not write a restart notice.")
        Thread.sleep(forTimeInterval: 0.25)
        try click(waitFor("pause-response-button"))
        try waitUntil(timeout: .seconds(5), "The first Stop reaches the daemon before dispatch.") {
            try self.diagnosticEvents().dropFirst(diagnosticCount).contains { row in
                row["event"] as? String == "conversation.interrupt.skipped"
                    && row["reason"] as? String == "no_active_turn" && row["taskID"] as? String == taskID
            }
        }
        try barrier.release()
        let loadedHistory = try finishCLIProcess(historyRead)
        try assert(loadedHistory["ok"] as? Bool == true, "History loads successfully.")
        try waitUntil(timeout: .seconds(15), "The predispatch Stop should catch the launch.") {
            self.launchMarkerExists(executable, "thread-start-ready") || self.composerText() == followUp
        }
        try waitStatus(taskID, "Waiting Response", timeout: .seconds(5))
        try? FileManager.default.removeItem(atPath: executable + ".thread-start-pause")
        try writeLaunchMarker(executable, "thread-start-release")
        try waitUntil(timeout: .seconds(15), "The stopped follow-up returns to the composer.") { self.composerText() == followUp }
        _ = try waitFor("pending-comment-count")
        try waitUntil(timeout: .seconds(5), "The unsent comment is pending again.") {
            try self.taskRecord(id: taskID)?["pendingCommentCount"] as? Int == 1
        }
        try assert(try taskRecord(id: taskID)?["statusMessage"] as? String == nil, "The stopped follow-up has no restart notice.")
        try assert(try query("codex-chat-error") == nil, "Stopping the launch does not show an error.")
        try attach("Stopped before dispatch: follow-up draft and comment restored")

        clearLaunchMarkers(executable)
        let pendingTitle = "Reopen before recording the prompt"
        let pendingTask = try createLaunchTask(title: pendingTitle, provider: "codex")
        try writeLaunchMarker(executable, "thread-start-pause")
        defer { try? writeLaunchMarker(executable, "thread-start-release") }
        let pendingSend = try startCLIProcess(["conversation", "send", pendingTask, "--message", prompt])
        try waitUntil(timeout: .seconds(15), "The thread starts without recording the prompt.") {
            self.launchMarkerExists(executable, "thread-start-ready")
        }
        try openTask(named: pendingTitle)
        try assert(try transcriptMessage(prompt) != nil && queryAll("user-message-*").count == 1,
                   "The opened conversation shows the pending prompt once.")
        try attach("launch-pending-prompt-on-open")
        let pendingStop = try startCLIProcess(["conversation", "stop", pendingTask])
        try waitUntil(timeout: .seconds(10), "Stop settles the launch.") {
            try self.taskRecord(id: pendingTask)?["status"] as? String != "In Progress"
        }
        try writeLaunchMarker(executable, "thread-start-release")
        try assert(try finishCLIProcess(pendingStop)["ok"] as? Bool == true, "Stop succeeds.")
        try assert(try finishCLIProcess(pendingSend, expectedStatus: 1)["ok"] as? Bool == false, "The send was stopped.")
    }

    // case-contract: test_claude_stop_during_turn_launch_interrupts_once_started | A Stop that arrives while Claude Code is still starting the session moves the task to Waiting Response at once, before the session answers. The control interrupt follows as soon as the turn has started, the send settles as stopped without a failure reason, and the task stays in Waiting Response. In the window Stop is enabled as soon as the message is sent, and clicking it replaces Stop with Send at once while the session is still starting.
    func test_claude_stop_during_turn_launch_interrupts_once_started() throws {
        let title = "Claude stop during launch"
        let executable = try prepareLaunchFixture(provider: "claude", name: "claude-fixture-ui")
        let taskID = try createLaunchTask(title: title, provider: "claude")
        try writeLaunchMarker(executable, "launch-pause")
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: title)
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type("Hold until stopped.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "Claude Code should be held while starting the session.") { self.launchMarkerExists(executable, "launch-ready") }
        let stop = try waitFor("pause-response-button", timeout: .seconds(5))
        try assert(stop.enabled, "Stop should work while Claude Code is still starting the session.")
        try attach("Claude launch: Stop is available while the session starts")
        try attach("Claude launch: the Stop button while the session starts", elementID: "pause-response-button")
        try click(stop)
        _ = try waitFor("send-message-button", timeout: .seconds(2))
        try attach("Claude launch: the Send button while the session starts", elementID: "send-message-button")
        try assert(try query("pause-response-button") == nil, "Send replaces Stop.")
        try waitForStatus(taskID, "Waiting Response", timeout: .seconds(5))
        try assert(!launchMarkerExists(executable, "interrupt-received"), "A session that has not started cannot be interrupted yet.")
        try attach("Claude launch: stopped at once while the session starts")
        try? FileManager.default.removeItem(atPath: executable + ".launch-pause")
        try writeLaunchMarker(executable, "launch-release")
        try waitUntil(timeout: .seconds(15), "The interrupt should follow as soon as the turn has started.") { self.launchMarkerExists(executable, "interrupt-received") }
        try assert(try query("pause-response-button") == nil, "The stopped turn starting late must not bring Stop back.")
        try writeLaunchMarker(executable, "interrupt-release")
        try waitUntil(timeout: .seconds(15), "The stopped turn should settle.") { self.activeThreadIDs() == [] }
        try assert(try query("send-message-button") != nil, "The stopped turn stays resumable.")
        try assert(try query("codex-chat-error") == nil, "A user's stop is not an error.")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Waiting Response", "The task waits.")
        try assert(try taskRecord(id: taskID)?["statusMessage"] as? String == nil, "A user's stop leaves no failure reason.")
    }

    // case-contract: test_codex_steer_during_turn_launch_reaches_started_turn | A steer sent while Codex is still starting the thread waits for the turn instead of missing it: once the turn has its ID the steer reaches that turn through turn/steer and is not queued for a turn of its own. A follow-up can be queued during the same launch, before Codex has named the conversation; steered, it reaches that turn the same way and leaves the queue. One left in the queue runs once as a turn of its own after that turn ends. In the window the steer's bubble joins the transcript and the composer clears at once, a follow-up submitted with the Queue button joins the queue at once without an error, and its row gives way to its bubble at once when steered, while Codex is still held and has not received either. When Codex sends the turn's first commentary ahead of its turn/start answer, and so takes both steers only after Playhouse recorded that commentary, both steers still stay above it: in recorded history, and in the window as the turn streams and after the task is reopened while the turn still runs.
    func test_codex_steer_during_turn_launch_reaches_started_turn() throws {
        let title = "Codex steer during launch"
        let steerText = "Steer the turn that is still starting."
        let rowText = "Steer this queued follow-up into the starting turn."
        let laterText = "Run this follow-up after the starting turn."
        let executable = try prepareLaunchFixture(provider: "codex", name: "codex-fixture-steer-queue-serial-success-wait")
        let taskID = try createLaunchTask(title: title, provider: "codex")
        try writeLaunchMarker(executable, "thread-start-pause")
        // Codex sends the turn's first item ahead of its turn/start answer, so it reaches
        // Playhouse before either steer can reach Codex.
        try writeLaunchMarker(executable, "commentary-before-turn-response")
        let commentary = "Codex wrote this before Playhouse saw its turn start."
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: title)
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type("Start a turn slowly.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "Codex should be held while starting the thread.") { self.launchMarkerExists(executable, "thread-start-ready") }
        try click(waitFor("message-composer"))
        try type(steerText)
        try keys("Return")
        try waitUntil(timeout: .seconds(2), "The steer should join the transcript at once, while Codex is still held.") { try self.transcriptMessage(steerText) != nil }
        try waitUntil(timeout: .seconds(2), "The composer should clear as soon as the steer is sent.") { self.composerText().isEmpty }
        try assert(!launchMarkerExists(executable, "resolve-ready"), "Codex has not started the turn, so it cannot have the steer yet.")
        try attach("Codex launch: the steer shows before Codex has it")
        if let bubble = try transcriptMessage(steerText), let id = bubble.id { try attach("Codex launch: the steer's bubble", elementID: id) }

        // A queued follow-up steered during the same launch.
        try click(waitFor("message-composer"))
        try type(rowText)
        try click(waitFor("composer-queue-message-button"))
        let rowID = try waitForQueuedMessage(taskID, text: rowText, "Queue should save a follow-up while Codex is still starting the conversation.")
        _ = try waitFor("queued-message-text-\(rowID)", timeout: .seconds(2))
        try waitUntil(timeout: .seconds(2), "The composer should clear as soon as the follow-up is queued.") { self.composerText().isEmpty }
        try assert(try query("codex-chat-error") == nil, "Queueing during the launch is not an error.")
        try assert(!launchMarkerExists(executable, "resolve-ready"), "Codex has not started the turn.")
        try attach("Codex launch: a follow-up is queued while the thread starts")
        try click(waitFor("steer-queued-message-\(rowID)", timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(2), "The steered follow-up's bubble should join the transcript at once.") { try self.transcriptMessage(rowText) != nil }
        try waitForAbsence("queued-message-text-\(rowID)", timeout: .seconds(2))
        try assert(!launchMarkerExists(executable, "resolve-ready"), "Codex has not started the turn, so it cannot have the follow-up yet.")
        try attach("Codex launch: the steered follow-up shows before Codex has it")

        // A follow-up queued during the launch and left in the queue.
        try click(waitFor("message-composer"))
        try type(laterText)
        try click(waitFor("composer-queue-message-button"))
        let laterID = try waitForQueuedMessage(taskID, text: laterText, "Queue should save a second follow-up while Codex is still starting the conversation.")
        _ = try waitFor("queued-message-text-\(laterID)", timeout: .seconds(2))

        try? FileManager.default.removeItem(atPath: executable + ".thread-start-pause")
        try writeLaunchMarker(executable, "thread-start-release")
        try waitUntil(timeout: .seconds(15), "The steered turn should be active.") { self.launchMarkerExists(executable, "resolve-ready") }
        try waitUntil(timeout: .seconds(15), "Codex should take both steers in the turn that was starting.") {
            (try? String(contentsOfFile: executable + ".steers-received", encoding: .utf8)) == "2"
        }
        try waitUntil(timeout: .seconds(10), "Only the follow-up that was not steered stays queued.") {
            self.queuedMessages(taskID).compactMap { $0["id"] as? String } == [laterID]
        }
        try assert(try query("queued-message-text-\(laterID)") != nil, "Its row stays.")
        // Both steers were sent before the window saw anything of the turn, so what Codex wrote
        // ahead of its turn/start answer renders below them, though Codex took them after it:
        // as streamed, and as recorded once the task is reopened while the turn still runs.
        try assertSteersPrecede(commentary, steers: [steerText, rowText], state: "as the turn streams")
        try attach("Codex launch: the turn's first commentary renders below both steers")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTask(named: title)
        try assertSteersPrecede(commentary, steers: [steerText, rowText], state: "after reopening the running task")
        try attach("Codex launch: reopened, the recorded commentary stays below both steers")
        let running = try cli(["conversation", "history", taskID])
        let runningTexts = (running["messages"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        try assert(runningTexts.filter { $0 == commentary }.count == 1, "The commentary is recorded once.")
        let commentaryIndex = try unwrap(runningTexts.firstIndex(of: commentary), "History should hold the commentary: \(runningTexts)")
        let steerIndex = try unwrap(runningTexts.firstIndex(of: steerText), "History should hold the steer: \(runningTexts)")
        let rowIndex = try unwrap(runningTexts.firstIndex(of: rowText), "History should hold the steered follow-up: \(runningTexts)")
        try assert(max(steerIndex, rowIndex) < commentaryIndex, "Both steers are recorded above the commentary: \(runningTexts)")
        try writeLaunchMarker(executable, "resolve-continue")
        try waitUntil(timeout: .seconds(30), "The follow-up left in the queue should be delivered after the steered turn.") { self.queuedMessages(taskID).isEmpty }
        try waitUntil(timeout: .seconds(10), "The delivered follow-up should join the transcript.") { try self.transcriptMessage(laterText) != nil }
        try waitForAbsence("pause-response-button", timeout: .seconds(30))
        let protocolHistory = try unwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: executable + ".history"))) as? [String: Any])
        let steerRequests = try unwrap(protocolHistory["steerRequests"] as? [[String: Any]], "Codex should have received the steers through turn/steer.")
        try assert(Set(steerRequests.compactMap { ($0["input"] as? [[String: String]])?.first?["text"] }) == [steerText, rowText], "\(steerRequests)")
        try assert(steerRequests.count == 2, "\(steerRequests)")
        let turnPrompts = (protocolHistory["messages"] as? [[String: Any]] ?? []).compactMap { $0["userMessage"] as? String }
        try assert(!turnPrompts.contains(steerText), "The steer must not have started a turn of its own.")
        try assert(!turnPrompts.contains(rowText), "The steered follow-up must not have started a turn of its own.")
        try assert(turnPrompts.filter { $0 == laterText }.count == 1, "The follow-up left in the queue runs once as a turn of its own.")
        try assert(turnPrompts.firstIndex(of: laterText) == 1, "It runs right after the turn that was starting: \(turnPrompts)")
        try assert(try query("queued-message-text-\(laterID)") == nil, "Its row is gone.")
        for text in [steerText, rowText, laterText] {
            try assert(try userBubbles(labeled: text).count == 1, "The delivered steer should stay in the transcript exactly once: \(text)")
        }
        try assert(try query("queued-message-text-\(rowID)") == nil, "The steered row stays gone.")
        try attach("Codex launch: both steers stayed in the finished turn")
    }

    // case-contract: test_codex_stop_reaches_message_waiting_behind_stopping_turn | A message sent while the task's earlier turn is still being stopped waits for that turn, and a Stop that arrives while it waits stops it too. That Stop answers at once without asking Codex to interrupt a second time; once the earlier turn is over the waiting send ends with turn_stopped, no second turn starts, and the task stays in Waiting Response with no failure reason. In the window Send replaces Stop at once, the stopped follow-up leaves the transcript without an error and returns as an editable draft. A direct CLI send leaves the existing draft unchanged and clears the pending prompt.
    func test_codex_stop_reaches_message_waiting_behind_stopping_turn() throws {
        let title = "Codex stop while a message waits"
        let followUpText = "Explain the result."
        let executable = try prepareLaunchFixture(provider: "codex", name: "codex-fixture-hold-interrupt")
        let taskID = try createLaunchTask(title: title, provider: "codex")
        let events: (String) -> Int = { name in
            ((try? self.diagnosticEvents()) ?? []).filter {
                $0["event"] as? String == name && ($0["taskID"] as? String)?.lowercased() == taskID.lowercased()
            }.count
        }
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: title)
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type("Hold until stopped.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "The first turn should be running.") { self.launchMarkerExists(executable, "interrupt-ready") }
        // The primary action reuses its button when it changes between Stop
        // and Send. Resolve both paths ahead of the provider's deadline.
        let editor = try waitFor("message-composer")
        let firstStop = try waitFor("pause-response-button", timeout: .seconds(5))
        let actionPath = try unwrap(firstStop.accessibilityPath)
        let transcriptPath = try unwrap(waitFor("conversation-scroll-view").accessibilityPath)
        func waitForPrimaryAction(_ id: String, timeout: Duration) throws {
            try waitUntil(timeout: timeout, "The composer should show an enabled \(id).") {
                try self.isEnabled(id, atPath: actionPath)
            }
        }
        // Paste the draft in one edit so per-character rendering does not consume
        // the eight-second provider deadline before the second Stop.
        try setClipboard(followUpText)
        try click(firstStop)
        try waitUntil(timeout: .seconds(10), "Codex should hold its answer to the first Stop.") { self.launchMarkerExists(executable, "interrupt-received") }
        _ = try command("/usr/bin/xdotool", [
            "mousemove", String(editor.midX), String(editor.midY), "click", "1",
            "key", "--clearmodifiers", "ctrl+v",
        ])
        try waitForPrimaryAction("send-message-button", timeout: .seconds(5))
        _ = try command("/usr/bin/xdotool", ["mousemove", String(firstStop.midX), String(firstStop.midY), "click", "1"])
        try waitUntil(timeout: .seconds(5), "The follow-up should show while it waits.") {
            try self.query("user-message-*", containing: followUpText, subtree: transcriptPath) != nil
        }
        try waitUntil(timeout: .seconds(10), "The follow-up should be accepted while the first turn is still being stopped.") { events("conversation.send.accepted") == 2 }
        try waitForPrimaryAction("pause-response-button", timeout: .seconds(5))
        // The pointer is still on Send, now Stop. Avoid waiting for a no-op mouse move.
        _ = try command("/usr/bin/xdotool", ["click", "1"])
        try waitUntil(timeout: .seconds(5), "The second Stop should answer while Codex still holds the first.") {
            try self.diagnosticEvents().filter {
                $0["event"] as? String == "bridge.request.succeeded" && $0["command"] as? String == "conversation.stop"
                    && ($0["argument.taskID"] as? String)?.lowercased() == taskID.lowercased()
            }.count == 1
        }
        // Release before the full accessibility scan consumes the interrupt deadline.
        try writeLaunchMarker(executable, "interrupt-release")
        _ = try waitFor("send-message-button", timeout: .seconds(2))
        try attach("Codex waiting message: stopped at once")
        try waitUntil(timeout: .seconds(15), "The stopped turn should settle.") { self.activeThreadIDs() == [] }
        try assert(!launchMarkerExists(executable, "interrupt-release"), "The first interrupt settled through the fixture's acknowledgement.")
        try waitUntil(timeout: .seconds(5), "The waiting follow-up should end with turn_stopped.") {
            try self.diagnosticEvents().contains {
                $0["event"] as? String == "bridge.request.failed" && $0["command"] as? String == "conversation.send"
                    && $0["errorCode"] as? String == "turn_stopped"
                    && ($0["argument.taskID"] as? String)?.lowercased() == taskID.lowercased()
            }
        }
        try assert(try diagnosticEvents().filter {
            $0["event"] as? String == "codex.rpc.request.started" && $0["method"] as? String == "turn/interrupt"
        }.count == 1, "Codex should receive only the first Stop's interrupt.")
        try waitUntil(timeout: .seconds(10), "The stopped follow-up should leave the transcript.") { try self.transcriptMessage(followUpText) == nil }
        _ = try waitFor("send-message-button", timeout: .seconds(5))
        try assert(try query("continue-response-button") == nil, "No Play action after Stop.")
        try assert(try query("pause-response-button") == nil, "No Stop.")
        try attach("Codex waiting message: the Send button", elementID: "send-message-button")
        try assert(try query("codex-chat-error") == nil, "A user's stop is not an error.")
        try waitUntil(timeout: .seconds(10), "Restore the stopped draft.") { self.composerText() == followUpText }
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Waiting Response", "The task waits.")
        try assert(try taskRecord(id: taskID)?["statusMessage"] as? String == nil, "A user's stop leaves no failure reason.")
        try waitUntil(timeout: .seconds(10), "Persist the restored draft.") {
            guard let record = try self.taskRecord(id: taskID) else { return false }
            return record["hasUnsentDraft"] as? Bool == true && record["pendingSubmittedPrompt"] as? String == nil && record["savedPrompt"] as? String == followUpText
        }
        try assert(try String(contentsOfFile: executable + ".held-turns", encoding: .utf8).split(whereSeparator: \.isNewline).count == 1, "Codex should have received one turn only.")
        try assert(!launchMarkerExists(executable, "interrupt-ready"), "Codex must not be running a second turn.")
        try attach("Codex waiting message: Send remains for the first stopped turn")
    }

    // case-contract: test_claude_steer_during_turn_launch_reaches_started_turn | A steer sent while Claude Code is still starting the session waits for the turn instead of missing it: once the turn has started the steer reaches it as a next-priority message, the turn answers it, and it is not queued for a turn of its own. The steer is recorded inside the turn it steered, before any reply in it. In the window the steer's bubble joins the transcript and the composer clears at once, while the session is still starting and has not received it, and the turn's work stays above the bubble while it waits, while Claude Code holds it unanswered, and after its answer renders below it.
    func test_claude_steer_during_turn_launch_reaches_started_turn() throws {
        let title = "Claude steer during launch"
        let steerText = "Steer the session that is still starting."
        let executable = try prepareLaunchFixture(provider: "claude", name: "claude-fixture-ui")
        let taskID = try createLaunchTask(title: title, provider: "claude")
        try writeLaunchMarker(executable, "launch-pause")
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: title)
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type("Hold for a steer.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "Claude Code should be held while starting the session.") { self.launchMarkerExists(executable, "launch-ready") }
        try click(waitFor("message-composer"))
        try type(steerText)
        try keys("ctrl+Return")
        try waitUntil(timeout: .seconds(2), "The steer should join the transcript at once, while the session is still starting.") { try self.transcriptMessage(steerText) != nil }
        try waitUntil(timeout: .seconds(2), "The composer should clear as soon as the steer is sent.") { self.composerText().isEmpty }
        try assert(!launchMarkerExists(executable, "steer-ready"), "The session has not started the turn, so it cannot have the steer yet.")
        try attach("Claude launch: the steer shows before Claude Code has it")
        if let bubble = try transcriptMessage(steerText), let id = bubble.id { try attach("Claude launch: the steer's bubble", elementID: id) }
        try assertWorkStaysAboveSteer(steerText, state: "while the steer waits for the session")
        // Claude Code takes the steer but holds its answer, so the steer is the turn's newest message.
        try writeLaunchMarker(executable, "steer-answer-pause")
        try? FileManager.default.removeItem(atPath: executable + ".launch-pause")
        try writeLaunchMarker(executable, "launch-release")
        try waitUntil(timeout: .seconds(20), "Claude Code should take the steer before answering it.") { self.launchMarkerExists(executable, "steer-answer-ready") }
        try assertWorkStaysAboveSteer(steerText, state: "while Claude Code holds the steer unanswered")
        try attach("Claude launch: the turn's work stays above the unanswered steer")
        try writeLaunchMarker(executable, "steer-answer-release")
        try waitUntil(timeout: .seconds(20), "Claude Code should answer the steer inside the launched turn.") { try self.transcriptMessage("STEERED: \(steerText)") != nil }
        try waitForAbsence("pause-response-button", timeout: .seconds(20))
        // The outcome nudge that follows the turn scrolls the transcript; the order is read once
        // that private turn has settled the task, so both frames come from the same layout.
        try waitUntil(timeout: .seconds(15), "The outcome nudge after the steered turn settles the task.") {
            (try self.taskRecord(id: taskID)?["status"] as? String).map { $0 != "In Progress" } ?? false
        }
        let steerID = try unwrap(try transcriptMessage(steerText)?.id)
        _ = try waitForStableFrame(steerID, timeout: .seconds(10))
        try assertWorkStaysAboveSteer(steerText, state: "after the turn ends")
        let answer = try unwrap(try transcriptMessage("STEERED: \(steerText)"))
        try assert(try unwrap(try transcriptMessage(steerText)).bottom <= answer.top, "The steer's answer renders below it.")
        try assert(queuedMessages(taskID).isEmpty, "The steer should not be queued for a turn of its own.")
        try assert(try userBubbles(labeled: steerText).count == 1, "The delivered steer should stay in the transcript exactly once.")
        try attach("Claude launch: the steer was answered in the launched turn")
    }
    // Each test ID is prefixed with the plugin's id, so two sections never share one.
    static let sidebarSectionSource = """
        function Section() {
          var props = Playhouse.useProps();
          var id = props.plugin.id;
          var launches = React.useState(0);
          var late = React.useState(0);
          var result = React.useState("idle");
          var agents = props.agents || {};
          React.useEffect(function () {
            return Playhouse.on("app.launched", function () { launches[1](function (count) { return count + 1; }); });
          }, []);
          function act(name, call) {
            return h(Button, { testID: id + "-" + name, style: "bordered", onPress: function () {
              call().then(function (value) { result[1](name + ": " + JSON.stringify(value)); }, function (error) { result[1](name + ": " + error.code); });
            } }, h(Text, { size: 11 }, name));
          }
          var running = agents.runningTasks ? "claude " + agents.runningTasks.claude + ", codex " + agents.runningTasks.codex : "no agents";
          var usage = agents.usage ? agents.usage.providers.map(function (entry) { return entry.provider + (entry.installed ? " installed" : " missing"); }).join(", ") : "no usage";
          return h(Stack, { spacing: 4, align: "leading" },
            h(Text, { size: 11, testID: id + "-running" }, running),
            h(Text, { size: 11, testID: id + "-usage" }, usage),
            h(Text, { size: 11, testID: id + "-launches" }, "launches " + launches[0] + ", late " + late[0]),
            h(Text, { size: 11, testID: id + "-result" }, result[0]),
            h(Stack, { axis: "h", spacing: 4 },
              h(Button, { testID: id + "-listen", style: "bordered", onPress: function () {
                Playhouse.on("app.launched", function () { late[1](function (count) { return count + 1; }); });
              } }, h(Text, { size: 11 }, "listen")),
              act("confirm", function () { return Playhouse.ui.confirm({ title: "Run " + id + "?", message: "Asked from the sidebar bottom.", confirm: "Run It", destructive: true }); })),
            h(Stack, { axis: "h", spacing: 4 },
              act("open", function () { return Playhouse.ui.openURL("https://example.com/usage"); }),
              act("open-file", function () { return Playhouse.ui.openURL("file:///etc/hosts"); })));
        }
        Playhouse.render(h(Section));
        """

    // case-contract: test_plugin_sidebar_bottom_sections_and_agents_context | The board sidebar's bottom is the mainSidebarBottom placement, whose plugins always use the section presentation: a manifest or an authoring request with any other presentation there, or with section anywhere else, is invalid with an error naming the rule. A section plugin gets `props.agents` with the last-known agent usage report (the same providers `usage get` reports, each with whether its CLI is installed) and `runningTasks`, each provider's count of In Progress tasks, which counts a running Codex turn. The app.launched event reaches a plugin once per launch, and the first listener a plugin adds after it was emitted still hears it once; a later listener does not. ui.confirm and ui.openURL are host calls: confirm is answered only by the board (unavailable at the conversation sidebar; in `plugin render` it resolves null), and openURL accepts only http and https URLs (anything else is invalid_argument). In the window, sections stack at the bottom of the sidebar, each under a collapsible header with the plugin's name, open by default: collapsed, they sit one above the other at the bottom, and expanding the lower one grows it upward and pushes the upper one up. A section's collapsed state is its plugin state `collapsed` and survives a relaunch. The section's plugin hears app.launched, reads both providers' running counts, gets true from ui.confirm when the user confirms the board's dialog (showing its title, message and confirm button) and false when they cancel, opens http URLs and is refused other URLs, and the built-in Agents info section is not shown when no agent CLI is installed. Authoring a plugin there starts it as a section without asking how it opens: `plugin author --placement mainSidebarBottom` with a name and the section presentation records both and the placement, and in the window Add Plugin mode shows an Add here button below the sections whose setup goes from the name straight to the editor, which says it opens as a collapsible section.
    func test_plugin_sidebar_bottom_sections_and_agents_context() throws {
        try writeInstalledPlugin("section-a", source: Self.sidebarSectionSource, placement: "mainSidebarBottom", presentation: "section", name: "Section A")
        try writeInstalledPlugin("section-b", source: Self.sidebarSectionSource, placement: "mainSidebarBottom", presentation: "section", name: "Section B")
        try writeInstalledPlugin("bottom-popover", source: Self.sidebarSectionSource, placement: "mainSidebarBottom", presentation: "popover")
        try writeInstalledPlugin("sidebar-section", source: Self.sidebarSectionSource, placement: "mainSidebar", presentation: "section")
        // Neither agent CLI is installed, so the built-in Agents info section is not there.
        codexFixtureExecutable = "none"
        claudeFixtureExecutable = "none"
        try launchApp(defaultParent: fixture.parent.path)
        let refreshed = try unwrap((try runCLI(["plugin", "refresh"])["result"] as? [String: Any])?["plugins"] as? [[String: Any]])
        let byID = Dictionary(uniqueKeysWithValues: refreshed.compactMap { plugin in (plugin["id"] as? String).map { ($0, plugin) } })
        try assert(byID["section-a"]?["valid"] as? Bool == true, "\(byID["section-a"] ?? [:])")
        try assert(byID["section-b"]?["presentation"] as? String == "section", "\(byID["section-b"] ?? [:])")
        try assert(byID["bottom-popover"]?["valid"] as? Bool == false, "A popover at the sidebar bottom is invalid.")
        try assert((byID["bottom-popover"]?["errors"] as? [String] ?? []).contains { $0.contains("always a collapsible section; its presentation must be \"section\"") }, "\(byID["bottom-popover"] ?? [:])")
        try assert(byID["sidebar-section"]?["valid"] as? Bool == false, "A section elsewhere is invalid.")
        try assert((byID["sidebar-section"]?["errors"] as? [String] ?? []).contains { $0.contains("only at the Main sidebar bottom") }, "\(byID["sidebar-section"] ?? [:])")
        for (placement, presentation) in [("mainSidebarBottom", "popover"), ("mainSidebar", "section")] {
            try assertCLIError(try runCLI(["plugin", "author", "--placement", placement, "--name", "Bottom", "--presentation", presentation], expectedStatus: 2), code: "invalid_argument")
        }
        func visibleSidebarBottom() throws -> Int {
            let window = try windowBounds()
            return min(try waitFor("name:Kanban sidebar").bottom, window[1] + window[3])
        }
        func text(_ id: String) -> String { pluginText(try? query(id)) }

        // Both sections are open by default, stacked at the sidebar's bottom.
        let headerAID = "plugin-section-section-a-toggle", headerBID = "plugin-section-section-b-toggle"
        _ = try waitFor(headerAID, timeout: .seconds(15))
        _ = try waitFor(headerBID, timeout: .seconds(5))
        _ = try waitFor("section-a-running", timeout: .seconds(10))
        _ = try waitFor("section-b-running", timeout: .seconds(5))
        let headerA = try waitForStableFrame(headerAID), headerB = try waitForStableFrame(headerBID)
        try assert(headerA.top < headerB.top, "Section A sits above Section B.")
        try assert(headerB.bottom < (try waitFor("section-b-running")).top + 1, "A section's content is below its header.")
        try assert((try waitFor("section-a-running")).bottom < headerB.top + 1, "The upper section's content sits above the lower header.")
        try assert(try query("plugin-section-bottom-popover") == nil, "An invalid plugin has no section.")
        try assert(try query("plugin-section-agents-info") == nil, "Agents info is not shown when no agent CLI is installed.")

        // The plugin's context: launches, running agents, and the usage report.
        try waitUntil(timeout: .seconds(10), "The section hears app.launched once: \(text("section-a-launches"))") { text("section-a-launches") == "launches 1, late 0" }
        try assert(text("section-b-launches") == "launches 1, late 0", text("section-b-launches"))
        try assert(text("section-a-running") == "claude 0, codex 0", "Both providers' running counts are listed: \(text("section-a-running"))")
        let usage = try unwrap(try runCLI(["usage", "get"])["result"] as? [String: Any])
        let expectedUsage = (usage["providers"] as? [[String: Any]] ?? []).map { "\($0["provider"] as? String ?? "") \($0["installed"] as? Bool == true ? "installed" : "missing")" }.joined(separator: ", ")
        try waitUntil(timeout: .seconds(15), "props.agents.usage is the usage report: \(text("section-a-usage"))") { text("section-a-usage") == expectedUsage }
        try click(waitFor("section-a-listen"))
        try assert(staysTrue(for: 2) { text("section-a-launches") == "launches 1, late 0" }, "A launch that was heard is not heard again.")
        try attach("Sidebar bottom: two open sections stacked above each other")
        try attach("Sidebar bottom: Section A open", elementID: "plugin-section-section-a")

        // ui.confirm asks with the board's dialog; ui.openURL opens only web pages.
        try click(waitFor("section-a-confirm"))
        let message = try waitForAlert(title: "Run section-a?", timeout: .seconds(10))
        try assert(message == "Asked from the sidebar bottom.", "The dialog shows the message: \(message)")
        try assert(try query("name:Run It") != nil, "The dialog shows the confirm button.")
        try attach("Sidebar bottom: a section's ui.confirm dialog")
        try dismissAlert("Run It")
        try waitUntil(timeout: .seconds(5), "Confirming answers true: \(text("section-a-result"))") { text("section-a-result") == "confirm: true" }
        try click(waitFor("section-a-confirm"))
        _ = try waitForAlert(title: "Run section-a?", timeout: .seconds(10))
        try dismissAlert("Cancel")
        try waitUntil(timeout: .seconds(5), "Cancelling answers false: \(text("section-a-result"))") { text("section-a-result") == "confirm: false" }
        try click(waitFor("section-a-open"))
        try waitUntil(timeout: .seconds(5), "An https URL opens: \(text("section-a-result"))") { text("section-a-result") == "open: null" }
        try click(waitFor("section-a-open-file"))
        try waitUntil(timeout: .seconds(5), "A file URL is refused: \(text("section-a-result"))") { text("section-a-result") == "open-file: invalid_argument" }

        // Collapsed, they sit one above the other at the bottom.
        try click(waitFor(headerAID))
        try waitForAbsence("section-a-running", timeout: .seconds(5))
        try click(waitFor(headerBID))
        try waitForAbsence("section-b-running", timeout: .seconds(5))
        var collapsedA = try waitFor(headerAID), collapsedB = try waitFor(headerBID)
        try waitUntil(timeout: .seconds(5), "Collapsed, Section A's header sits right above Section B's: \(collapsedA.bounds) \(collapsedB.bounds)") {
            collapsedB = try self.waitForStableFrame(headerBID)
            collapsedA = try self.waitFor(headerAID)
            return abs(collapsedA.bottom - collapsedB.top) < 24
        }
        try assert(try visibleSidebarBottom() - collapsedB.bottom < 60, "The collapsed sections sit at the sidebar's bottom: \(collapsedB.bounds) above \(try visibleSidebarBottom())")
        try attach("Sidebar bottom: both sections collapsed at the bottom")
        func states() -> [[String: Any]] { ((try? runCLI(["plugin", "list"]))?["result"] as? [String: Any])?["plugins"] as? [[String: Any]] ?? [] }
        try waitUntil(timeout: .seconds(10), "Each section's collapsed state is its plugin state.") {
            states().filter { ["section-a", "section-b"].contains($0["id"] as? String ?? "") }.allSatisfy { ($0["state"] as? [String: Any])?["collapsed"] as? Bool == true }
        }

        // Expanding the lower one grows it upward and pushes the upper one up.
        try click(waitFor(headerBID))
        _ = try waitFor("section-b-running", timeout: .seconds(5))
        var expandedB = collapsedB
        try waitUntil(timeout: .seconds(5), "Section B's header moves up as it grows: \(expandedB.bounds)") {
            expandedB = try self.waitForStableFrame(headerBID)
            return expandedB.top < collapsedB.top - 40
        }
        try assert((try waitFor(headerAID)).top < collapsedA.top - 40, "Section A is pushed up: \(try waitFor(headerAID).bounds) from \(collapsedA.bounds)")
        try assert((try waitFor("section-b-running")).top > expandedB.bottom - 1, "The lower section's content is below its header.")
        try assert(try query("section-a-running") == nil, "Section A stays collapsed.")
        try attach("Sidebar bottom: the lower section expanded pushes the upper one up")

        // The collapsed state survives a relaunch, and the next launch is heard again.
        try waitUntil(timeout: .seconds(10), "Section B's open state is stored.") {
            (states().first { $0["id"] as? String == "section-b" }?["state"] as? [String: Any])?["collapsed"] as? Bool == false
        }
        try relaunchApp()
        _ = try waitFor("section-b-running", timeout: .seconds(40))
        _ = try waitFor(headerAID, timeout: .seconds(5))
        try assert(try query("section-a-running") == nil, "Section A is still collapsed after a relaunch.")
        try waitUntil(timeout: .seconds(10), "The new launch is heard once: \(text("section-b-launches"))") { text("section-b-launches") == "launches 1, late 0" }
        try attach("Sidebar bottom: sections keep their collapsed state after a relaunch")

        // Authoring there goes from the name straight to the editor: a section never asks how it opens.
        try cli(["plugin", "mode", "--on"])
        let placeholder = try waitFor("plugin-add-here-mainSidebarBottom", timeout: .seconds(10))
        try assert(placeholder.top >= (try waitFor(headerBID)).bottom - 1, "The placeholder sits below the sections.")
        try attach("Sidebar bottom: Add here below the sections")
        try click(placeholder)
        try click(waitFor("plugin-creation-name", timeout: .seconds(10)))
        try type("Usage")
        try clickPluginCreationContinue()
        _ = try waitFor("plugin-creation-preview", timeout: .seconds(15))
        try assert(try query("plugin-creation-presentation") == nil, "A section never asks how it opens.")
        _ = try waitFor("plugin-detail-placement", timeout: .seconds(15))
        try assert(accessibleLabelOrValue(of: try query("plugin-detail-placement")) == "Placement: Main sidebar bottom", "The placement detail.")
        try assert(accessibleLabelOrValue(of: try query("plugin-detail-presentation")) == "Opens as: Collapsible section", "The presentation detail.")
        let sessions = try unwrap((try runCLI(["plugin", "sessions"])["result"] as? [String: Any])?["sessions"] as? [[String: Any]])
        let usageSession = try unwrap(sessions.first { $0["title"] as? String == "Usage" })
        try assert(usageSession["pluginPlacement"] as? String == "mainSidebarBottom", "\(usageSession)")
        try assert(usageSession["pluginAuthoringPresentation"] as? String == "section", "\(usageSession)")
        try attach("Sidebar bottom: a new plugin there opens as a collapsible section", elementID: "plugin-details")
    }

    // case-contract: test_slash_commands_menu_lists_commands_and_items | The composer's / commands come from the built-in Built-in Commands headless plugin, which reads everything it shows through bridge commands and acts through ui calls. Typing / where a word starts anywhere in the composer opens a command menu listing /mcp, /plan, /goal, /skill, /login and /plugin in that order, narrowed to the commands whose name starts with what follows the /. On an OpenCode task /goal can't be chosen and says goal mode isn't supported by OpenCode, while on Claude and Codex tasks it can. Choosing /plan turns plan mode on and choosing /goal on a Claude or Codex task opens the goal entry, each removing the typed command from the draft. The command menu shares the mention menu's look: the same floating panel, as wide as the mention menu, with the same section headers and highlighted-row surface. Typing a command with its own list in full lists its items, narrowed by text after a space: /mcp lists the MCP servers the composer can mention, and asked with sign-in status marks each server with the agents that need a sign-in to it (shown as a Sign in button per agent on its row); /skill lists the mentionable skills, editable ones with a working gear and built-in ones with a disabled gear; choosing either mentions it as @handle in place of the command. /login lists both agents, the task's own first, and choosing one starts that agent's sign-in, opening the link Codex's sign-in returns. /plugin lists Create Plugin first, which turns on Add Plugin mode, then the user's own plugins (never built-in ones), disabled ones marked so, each with edit, which opens the plugin's editor conversation, delete, which asks first, and a settings gear that stays disabled until plugins have settings. In the window an MCP server's gear opens the MCP page with that server's editor, its Sign in button opens the MCP page filtered to it and starts that agent's sign-in, and every choice removes the typed command. slash-commands run runs a command, chooses one of its items or presses an item's button the same way the window does and reports the plugin's host calls. Disabling the Built-in Commands plugin removes its commands from the menu and from slash-commands, and enabling it restores them. Listing without a task is a usage error and for an unknown task is not_found; running without a command, with an item for a command without a list, without an item for a command with a list, or with a button but no item is a usage error, and an unknown command, item or button is not_found.
    func test_slash_commands_menu_lists_commands_and_items() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let codexPath = try unwrap(codexFixtureExecutable)
        let codexAccount = URL(fileURLWithPath: codexPath + ".account")
        for suffix in [".mcp-status", ".mcp-login", ".account"] { try? FileManager.default.removeItem(atPath: codexPath + suffix) }
        let repository = try makeSkillRepository("slash-repo", skills: [
            ".agents/skills/slash-skill/SKILL.md": skillManifest("slash-skill", "A skill the slash menu lists"),
            ".mcp.json": #"{"mcpServers": {"slash-docs": {"type": "stdio", "command": "node", "args": ["docs.js"]}}}"#,
        ])
        try writeSkill(in: skillsCodexHome.appendingPathComponent("skills/.system"), "slash-system-skill", "Bundled with Codex")
        try writeMcpJSON(mcpClaudeState, ["mcpServers": ["slash-remote": ["type": "http", "url": "https://remote.example.com/mcp"]]])
        let claude = try installClaudeFixtureExecutable(named: "claude-fixture-slash")
        // Installed so the window shows the OpenCode task as OpenCode's rather than falling back.
        _ = try installOpenCodeFixture(named: "opencode-fixture-slash")
        let claudeAuth = URL(fileURLWithPath: claude.path + ".auth-state")
        try writeMcpJSON(URL(fileURLWithPath: claude.path + ".mcp-status"), [["name": "slash-remote", "status": "needs-auth"]])
        try writeMcpJSON(URL(fileURLWithPath: codexPath + ".mcp-status"), [["name": "slash-remote", "authStatus": "notLoggedIn", "tools": [:]]])
        try writeInstalledPlugin("slash-panel", source: "function Panel() { return h(Text, null, 'hi'); }", placement: "conversationToolbar", presentation: "modal")
        try writeInstalledPlugin("slash-doomed", source: "function Panel() { return h(Text, null, 'bye'); }", placement: "conversationToolbar", presentation: "modal")
        try writeInstalledPlugin("slash-off", source: "function Panel() { return h(Text, null, 'off'); }", placement: "conversationToolbar", presentation: "modal")
        try launchApp(defaultParent: fixture.parent.path)
        try cli(["plugin", "disable", "--id", "slash-off"])
        let task = try createSkillsTask("Slash task", repositories: [repository], provider: "claude")
        let taskID = try unwrap(task["id"] as? String)
        _ = try createSkillsTask("Slash Codex task", repositories: [repository], provider: "codex")
        let openCodeTaskID = try unwrap(try createSkillsTask("Slash OpenCode task", repositories: [repository], provider: "opencode")["id"] as? String)
        func value(_ id: String) -> String { ((try? query(id)) ?? nil)?.value ?? "" }

        try openTask(named: "Slash task")
        let composer = try waitFor("message-composer", timeout: .seconds(10))
        _ = try waitFor("conversation-plan-button", timeout: .seconds(10))
        try assert(try !isModeOn("conversation-plan-button"), "The task starts outside plan mode.")
        try click(composer)
        try type("Draft first, then /")
        let menu = try waitFor("slash-menu", timeout: .seconds(10))
        try assert(menu.bottom <= (try waitFor("message-composer")).top + 1, "The menu opens above the composer.")
        // Measured from the rows, which fill the panel's inner width.
        let planRow = try waitFor("slash-command-plan")
        let slashRowWidth = planRow.width, slashRowHeight = planRow.height
        let slashTitleInset = (try waitFor("slash-menu-title")).left - planRow.left
        let highlighted = try queryAll("slash-command-*").filter(\.selected)
        try assert(highlighted.count == 1, "Only one command row is highlighted.")
        try assert(highlighted.first?.id == "slash-command-mcp", "The first row starts highlighted.")
        try assert(slashRows() == ["mcp", "plan", "goal", "skill", "login", "plugin"], "Every command is listed, in order: \(slashRows())")
        let goal = try waitFor("slash-command-goal")
        try assert(goal.enabled, "Claude runs goal mode, so /goal can be chosen.")
        try assert(goal.value == "Turn on goal mode", "An enabled /goal shows its description: \(goal.value ?? "nil")")
        try attach("Typing / lists the commands; /goal is available on Claude")
        try attach("Command menu with /goal enabled on Claude", elementID: "slash-menu")
        try clickSlashRow("slash-command-goal")
        try waitUntil(timeout: .seconds(5), "Choosing /goal on Claude removes the typed command: \(composerText())") { self.composerText() == "Draft first, then " }
        try waitUntil(timeout: .seconds(5), "Choosing /goal on Claude opens the goal entry.") { try self.isModeOn("conversation-goal-button") }
        try waitForAbsence("slash-menu", timeout: .seconds(5))
        try attach("Choosing /goal on a Claude task opens the goal entry")
        try click(waitFor("conversation-goal-button"))
        try waitUntil(timeout: .seconds(5), "The Goal button turns goal entry off again.") { try !self.isModeOn("conversation-goal-button") }
        try click(waitFor("message-composer"))
        try keys("ctrl+End")
        try type("/")
        _ = try waitFor("slash-menu", timeout: .seconds(10))

        try type("pl")
        try waitUntil(timeout: .seconds(5), "Typing after the / narrows the commands by prefix: \(slashRows())") { self.slashRows() == ["plan", "plugin"] }
        try keys("Return")
        try waitUntil(timeout: .seconds(5), "Choosing /plan removes the typed command and keeps the rest: \(composerText())") { self.composerText() == "Draft first, then " }
        try waitUntil(timeout: .seconds(5), "Choosing /plan turns plan mode on.") { try self.isModeOn("conversation-plan-button") }
        try waitForAbsence("slash-menu", timeout: .seconds(5))
        try attach("Choosing /plan turns plan mode on and removes the command")
        try clearComposer()
        try type("@")
        _ = try waitFor("mention-menu", timeout: .seconds(10))
        var mentionHeader: AccessibleElement?, mentionRow: AccessibleElement?
        try waitUntil(timeout: .seconds(10), "The mention menu lists a section with rows.") {
            mentionHeader = try self.queryAll("mention-section-*").first ?? self.query("mention-menu-title")
            mentionRow = try self.queryAll("mention-item-*").first
            return mentionHeader != nil && mentionRow != nil
        }
        let header = try unwrap(mentionHeader), row = try unwrap(mentionRow)
        try assert(abs(slashTitleInset - (header.left - row.left)) <= 1, "Both menus' headers sit at the same inset from their rows: \(slashTitleInset) vs \(header.left - row.left)")
        try assert(abs(slashRowHeight - row.height) <= 1, "Both menus' rows are the same height: \(slashRowHeight) vs \(row.height)")
        try assert(abs(slashRowWidth - row.width) <= 1, "The command menu sits in the mention menu's panel, as wide as it: \(slashRowWidth) vs \(row.width)")
        try attach("The mention menu, the design the command menu shares")
        try clearComposer()
        try waitForAbsence("mention-menu", timeout: .seconds(5))

        // /mcp: choosing a server mentions it.
        try type("/mcp")
        _ = try waitFor("slash-item-mcp-slash-docs", timeout: .seconds(10))
        try assert(try query("slash-item-mcp-slash-remote") != nil, "The remote server is listed.")
        try assert(accessibleLabelOrValue(of: try query("slash-menu-title")) == "MCP servers", "The menu is titled MCP servers.")
        _ = try waitFor("slash-signin-claude-mcp-slash-remote", timeout: .seconds(30))
        try assert(try query("slash-signin-codex-mcp-slash-remote") != nil, "and one for Codex, on the same row.")
        try assert(try query("slash-signin-claude-mcp-slash-docs") == nil, "A server that needs no sign-in has no button.")
        try assert(try waitFor("slash-gear-mcp-slash-docs").enabled, "Every server has a gear.")
        try attach("/mcp lists servers, with Sign in buttons and gears")
        try attach("/mcp list with sign-in buttons", elementID: "slash-menu")
        try type(" doc")
        try waitForAbsence("slash-item-mcp-slash-remote", timeout: .seconds(5))
        try clickSlashRow("slash-item-mcp-slash-docs")
        try waitUntil(timeout: .seconds(5), "Choosing a server mentions it in place of the command: \(composerText())") { self.composerText() == "@slash-docs " }
        try waitForAbsence("slash-menu", timeout: .seconds(5))

        // The gear opens the server's editor on the MCP page.
        try type("/mcp")
        try clickSlashRow("slash-gear-mcp-slash-remote")
        _ = try waitFor("mcp-page", timeout: .seconds(10))
        _ = try waitFor("mcp-editor-panel", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: try query("mcp-editor-title")) == "slash-remote", "The editor is the server's own.")
        try attach("The /mcp gear opens the server's editor")
        try click(waitFor("mcp-editor-cancel"))
        try waitForAbsence("mcp-editor-panel", timeout: .seconds(5))
        try click(waitFor("skills-back-button"))
        try waitForAbsence("skills-page", timeout: .seconds(10))
        try assert(composerText() == "@slash-docs ", "The gear removes the typed command: \(composerText())")

        // Sign in opens the MCP page on that server and starts that agent's sign-in.
        try click(waitFor("message-composer"))
        try keys("ctrl+End")
        try type("/mcp")
        try clickSlashRow("slash-signin-claude-mcp-slash-remote")
        _ = try waitFor("mcp-page", timeout: .seconds(10))
        // The page narrows the list once its server catalog has loaded, a moment after it shows.
        try waitUntil(timeout: .seconds(10), "The page is narrowed to the server: \(textOf("mcp-search") ?? "nil")") {
            (textOf("mcp-search") ?? "") == "slash-remote"
        }
        try waitUntil(timeout: .seconds(20), "Claude's sign-in to the server has started.") {
            accessibleLabelOrValue(of: try self.query("mcp-signin-slash-remote-claude")).contains("Waiting for sign-in")
        }
        func logged(_ path: String) -> [[String: String]] {
            ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: String]
            }
        }
        try waitUntil(timeout: .seconds(20), "Claude Code is asked to sign in to that server only.") { logged(claude.path + ".mcp-authenticate") == [["serverName": "slash-remote"]] }
        try assert(logged(codexPath + ".mcp-login").isEmpty, "Codex is not asked.")
        try attach("/mcp Sign in starts Claude's sign-in on the MCP page")
        try click(waitFor("skills-back-button"))
        try waitForAbsence("skills-page", timeout: .seconds(10))
        try assert(composerText() == "@slash-docs ", "Sign in removes the typed command: \(composerText())")

        // /skill: choosing a skill mentions it; its gear opens its editor.
        try click(waitFor("message-composer"))
        try keys("ctrl+End")
        try type("/skill slash")
        _ = try waitFor("slash-item-skill-slash-skill", timeout: .seconds(10))
        try assert(try waitFor("slash-gear-skill-slash-skill").enabled, "A repository skill's gear can open its editor.")
        try attach("/skill list narrowed by its filter", elementID: "slash-menu")
        try keys("Return")
        try waitUntil(timeout: .seconds(5), "Return mentions the highlighted skill in place of the command: \(composerText())") { self.composerText() == "@slash-docs @slash-skill " }
        try type("/skill")
        try clickSlashRow("slash-gear-skill-slash-skill")
        _ = try waitFor("skill-editor-panel", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: try query("skill-editor-name")) == "slash-skill" || textOf("skill-editor-name") == "slash-skill", "The editor is that skill's.")
        try attach("The /skill gear opens the skill's editor")
        try click(waitFor("skill-editor-cancel"))
        try waitForAbsence("skill-editor-panel", timeout: .seconds(5))
        try click(waitFor("skills-back-button"))
        try waitForAbsence("skills-page", timeout: .seconds(10))
        try assert(composerText() == "@slash-docs @slash-skill ", "The skill's gear removes the typed command: \(composerText())")
        try clearComposer()

        // /login lists both agents, the task's own first; choosing one starts its sign-in.
        try type("/login")
        let loginClaude = try waitFor("slash-item-login-claude", timeout: .seconds(10))
        let loginCodex = try waitFor("slash-item-login-codex")
        try assert(loginClaude.top < loginCodex.top, "The task's own agent comes first.")
        try attach("/login lists both agents, the task's own first", elementID: "slash-menu")
        try keys("Escape")
        try waitForAbsence("slash-menu", timeout: .seconds(5))
        try assert(composerText() == "/login", "Escape keeps the typed text: \(composerText())")
        try clearComposer()
        try JSONSerialization.data(withJSONObject: ["loggedIn": false]).write(to: claudeAuth)
        try type("Before /login")
        try clickSlashRow("slash-item-login-claude")
        try waitUntil(timeout: .seconds(5), "Choosing an agent removes the typed command: \(composerText())") { self.composerText() == "Before " }
        try waitUntil(timeout: .seconds(20), "Choosing Claude runs Claude Code's sign-in.") {
            ((try? String(contentsOf: claudeAuth, encoding: .utf8)) ?? "").contains("claude-second@example.com")
        }
        try clearComposer()

        // /plugin: Create Plugin, then the user's plugins with edit, delete and a settings gear.
        try type("/plugin")
        let create = try waitFor("slash-item-create-plugin", timeout: .seconds(10))
        let panelRow = try waitFor("slash-item-plugin-slash-panel")
        try assert(try query("slash-item-plugin-slash-doomed") != nil, "The doomed plugin is listed.")
        try assert(try query("slash-item-plugin-scheduled-tasks") == nil, "Built-in plugins are not listed.")
        try assert(create.top < panelRow.top, "Create Plugin comes first.")
        try assert(try waitFor("slash-edit-plugin-slash-panel").enabled, "Each plugin has an edit button.")
        try assert(try waitFor("slash-delete-plugin-slash-panel").enabled, "and a delete button.")
        let pluginGear = try waitFor("slash-gear-plugin-slash-panel")
        try assert(!pluginGear.enabled, "The settings gear is disabled until plugins have settings.")
        try assert(value("slash-item-plugin-slash-off") == "Conversation sidebar toolbar (Disabled)", "A disabled plugin is listed, marked as disabled: \(value("slash-item-plugin-slash-off"))")
        try assert(panelRow.value == "Conversation sidebar toolbar", "An enabled plugin isn't marked: \(panelRow.value ?? "nil")")
        try attach("/plugin offers Create Plugin and the user's plugins")
        try attach("/plugin list with edit, delete and settings", elementID: "slash-menu")
        try clickSlashRow("slash-delete-plugin-slash-doomed")
        try waitForNativeDialog("Delete the plugin Slash Doomed?")
        try pressNativeDialogButton("Delete", closing: "Delete the plugin Slash Doomed?")
        try waitUntil(timeout: .seconds(10), "Confirming deletes the plugin.") { try !self.installedPluginIDs().contains("slash-doomed") }
        try assert(!FileManager.default.fileExists(atPath: pluginsFolder.appendingPathComponent("slash-doomed").path), "Its folder is gone.")
        try waitUntil(timeout: .seconds(5), "Delete removes the typed command: \(composerText())") { self.composerText().isEmpty }
        try click(waitFor("message-composer"))
        try type("/plugin")
        _ = try waitFor("slash-item-create-plugin", timeout: .seconds(10))
        try assert(try query("slash-item-plugin-slash-doomed") == nil, "A deleted plugin is no longer listed.")
        try clickSlashRow("slash-edit-plugin-slash-panel")
        try waitUntil(timeout: .seconds(15), "Edit opens the plugin's editor conversation.") {
            try self.queryAll("*", containing: "Plugin editor").contains { $0.label == "Plugin editor" && $0.width > 0 }
        }
        let editors = try unwrap((try runCLI(["plugin", "sessions"])["result"] as? [String: Any])?["sessions"] as? [[String: Any]])
        try assert(editors.contains { $0["authoredPluginID"] as? String == "slash-panel" }, "The editor is that plugin's.")
        try attach("Edit in /plugin opens the plugin's editor")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Slash task")
        _ = try waitFor("message-composer", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(5), "Edit removes the typed command: \(composerText())") { self.composerText().isEmpty }
        try click(waitFor("message-composer"))
        try type("/plugin")
        _ = try waitFor("slash-item-create-plugin", timeout: .seconds(10))
        try keys("Return")
        _ = try waitFor("plugin-mode-banner", timeout: .seconds(10))
        try assert(try pluginMode(), "Create Plugin turns on Add Plugin mode.")
        try waitUntil(timeout: .seconds(5), "Create Plugin removes the typed command: \(composerText())") { self.composerText().isEmpty }
        try attach("Create Plugin turns on Add Plugin mode")
        try click(waitFor("plugin-mode-close"))
        try waitForAbsence("plugin-mode-banner", timeout: .seconds(5))

        // On a Codex task, /goal can be chosen and opens the goal entry.
        try openTask(named: "Slash Codex task")
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type("/skill slash")
        let systemGear = try waitFor("slash-gear-skill-slash-system-skill", timeout: .seconds(10))
        try assert(!systemGear.enabled, "A built-in skill's gear is disabled.")
        try assert(try waitFor("slash-gear-skill-slash-skill").enabled, "A repository skill's gear is enabled.")
        try attach("/skill on a Codex task: a built-in skill's gear is disabled", elementID: "slash-menu")
        try keys("Escape")
        try waitForAbsence("slash-menu", timeout: .seconds(5))
        try clearComposer()

        // On a Codex task, /login lists Codex first; choosing it runs Codex's sign-in, which returns a link to open.
        try JSONSerialization.data(withJSONObject: ["loggedIn": false, "email": NSNull(), "used": [0, 0]]).write(to: codexAccount)
        try type("/login")
        let codexLogin = try waitFor("slash-item-login-codex", timeout: .seconds(10))
        try assert(codexLogin.top < (try waitFor("slash-item-login-claude")).top, "The Codex task's own agent comes first.")
        try attach("/login on a Codex task lists Codex first", elementID: "slash-menu")
        try click(codexLogin)
        try waitUntil(timeout: .seconds(5), "Choosing Codex removes the typed command: \(composerText())") { self.composerText().isEmpty }
        try waitUntil(timeout: .seconds(20), "Choosing Codex runs Codex's sign-in.") {
            ((try? String(contentsOf: codexAccount, encoding: .utf8)) ?? "").contains("codex-second@example.com")
        }
        try assert(try query("codex-chat-error") == nil, "Opening the sign-in link succeeds.")

        try type("/go")
        let codexGoal = try waitFor("slash-command-goal", timeout: .seconds(10))
        try assert(codexGoal.enabled, "Codex runs goal mode.")
        try assert(codexGoal.value == "Turn on goal mode", "An enabled /goal shows its description, not an unsupported reason.")
        try keys("Return")
        try waitUntil(timeout: .seconds(5), "Choosing /goal removes the typed command: \(composerText())") { self.composerText().isEmpty }
        try waitUntil(timeout: .seconds(5), "Choosing /goal opens the goal entry.") { try self.isModeOn("conversation-goal-button") }
        try attach("Choosing /goal on a Codex task opens the goal entry")

        // OpenCode has no goal mode: its /goal row is disabled, says why and does nothing.
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Slash OpenCode task")
        _ = try waitFor("message-composer", timeout: .seconds(15))
        try waitUntil(timeout: .seconds(10), "The window shows the task's OpenCode provider.") { (try self.query("conversation-provider-menu")?.name ?? "").contains("OpenCode") }
        try clearComposer()
        try type("/go")
        let openCodeGoal = try waitFor("slash-command-goal", timeout: .seconds(10))
        try assert(!openCodeGoal.enabled, "OpenCode can't run goal mode, so /goal can't be chosen.")
        let openCodeReason = openCodeGoal.value ?? ""
        try assert(openCodeReason.contains("isn't supported by OpenCode"), "The row says why: \(openCodeReason)")
        try attach("Command menu with /goal disabled on OpenCode", elementID: "slash-menu")
        try click(openCodeGoal)
        try assert(staysTrue(for: 2) { self.composerText() == "/go" }, "A disabled command does nothing when clicked.")
        try assert(try query("slash-menu") != nil, "and the menu stays open.")
        try keys("Escape")
        try waitForAbsence("slash-menu", timeout: .seconds(5))
        try clearComposer()

        let listed = try cli(["slash-commands", "list", "--task", taskID])
        let commands = try unwrap(listed["commands"] as? [[String: Any]])
        try assert(commands.compactMap { $0["name"] as? String } == ["mcp", "plan", "goal", "skill", "login", "plugin"], "\(commands)")
        try assert(Set(commands.compactMap { $0["pluginID"] as? String }) == ["built-in-commands"], "Every command is the Built-in Commands plugin's.")
        try assert(commands.first { $0["name"] as? String == "goal" }?["enabled"] as? Bool == true, "Claude runs goal mode.")
        let openCodeListed = try cli(["slash-commands", "list", "--task", openCodeTaskID])
        let openCodeListedGoal = try unwrap((openCodeListed["commands"] as? [[String: Any]])?.first { $0["name"] as? String == "goal" })
        try assert(openCodeListedGoal["enabled"] as? Bool == false, "OpenCode can't run goal mode.")
        try assert((openCodeListedGoal["disabledReason"] as? String ?? "").contains("isn't supported by OpenCode"), "\(openCodeListedGoal)")
        let planRun = try cli(["slash-commands", "run", "--task", taskID, "--command", "plan"])
        try assert((planRun["hostCalls"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["composer.setMode"], "/plan is one host call that turns plan mode on.")
        let goalRun = try cli(["slash-commands", "run", "--task", taskID, "--command", "goal"])
        try assert((goalRun["hostCalls"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["composer.setMode"], "/goal on Claude turns goal mode on.")
        try assertCLIError(try runCLI(["slash-commands", "run", "--task", openCodeTaskID, "--command", "goal"], expectedStatus: 1), code: "unavailable")

        // Disabling the Built-in Commands plugin takes its commands out of the composer.
        try cli(["plugin", "disable", "--id", "built-in-commands"])
        try openTask(named: "Slash task")
        _ = try waitFor("message-composer", timeout: .seconds(10))
        try clearComposer()
        try type("/")
        try assert(staysTrue(for: 3) { ((try? self.query("slash-menu")) ?? nil) == nil }, "With no plugin's commands, / opens no menu.")
        try clearComposer()
        try cli(["plugin", "enable", "--id", "built-in-commands"])
        try type("/")
        _ = try waitFor("slash-menu", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(5), "Enabled again, its commands are back: \(slashRows())") { self.slashRows() == ["mcp", "plan", "goal", "skill", "login", "plugin"] }
        try assertCLIError(try runCLI(["slash-commands", "list"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["slash-commands", "list", "--task", UUID().uuidString], expectedStatus: 3), code: "not_found")
    }

    // case-contract: test_headless_plugin_exposes_slash_commands | An installed plugin whose presentation is headless and whose placement is composerActions has no button or surface, only the / commands its manifest's commands declare and its script registers with Playhouse.commands.register. They are listed after the built-in commands with the plugin's id, its icon for a command without one, and the composer and slash-commands run them alike with the composer's context: a command without a list runs at once and the text it returns replaces the typed command; a command with a list shows the items its list handler builds from bridge commands, narrowed by the typed filter, which also matches an item's keywords, choosing an item inserts the text its choose handler returns, and an item's button calls the press handler, whose host calls are reported; a command whose available handler says it can't run is listed disabled with its reason and can't be run. A command whose handler throws fails with its message, which the window shows under the composer after removing the typed command, and a plugin whose available handler fails lists its commands disabled with the error as the reason. A disabled plugin's commands aren't offered. A headless plugin without commands or at another placement, a command named like a built-in one, and a declared command its script never registers each make the plugin invalid, and an invalid plugin offers no commands.
    func test_headless_plugin_exposes_slash_commands() throws {
        let source = #"""
        Playhouse.commands.register("greet", {
          run: function () { return { text: "Hello from " + Playhouse.props.task.title + " " }; }
        });
        Playhouse.commands.register("notes", {
          list: function () {
            return Playhouse.bridge("task.get", { taskID: Playhouse.props.task.id }).then(function (task) {
              return {
                title: "Notes", empty: "No notes", noMatch: "No note matches",
                items: [
                  { id: "note-title", title: "Task title", detail: task.title, icon: "note.text", keywords: ["heading"],
                    buttons: [{ id: "plan", label: "Plan it", help: "Plan from this note", icon: "list.bullet" }], data: { text: task.title } },
                  { id: "note-plain", title: "Plain note", detail: "No buttons", data: { text: "plain" } }
                ]
              };
            });
          },
          choose: function (request) { return { text: "Note: " + request.item.data.text + " " }; },
          press: function () { return Playhouse.ui.composer.setMode("plan").then(function () { return {}; }); }
        });
        Playhouse.commands.register("later", {
          available: function () { return { enabled: false, reason: "Not yet" }; },
          run: function () { return { text: "never" }; }
        });
        Playhouse.commands.register("broken", {
          run: function () { throw new Error("Broken on purpose"); }
        });
        """#
        let commands: [[String: Any]] = [
            ["name": "greet", "detail": "Greets the task", "icon": "hand.wave"],
            ["name": "notes", "detail": "Lists the task's notes", "list": true],
            ["name": "later", "detail": "Not ready"],
            ["name": "broken", "detail": "Always fails"],
        ]
        try writeInstalledPlugin("note-commands", source: source, presentation: "headless", commands: commands)
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try unwrap(try cli([
            "task", "create", "--title", "Headless task", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        func pluginRecords() throws -> [String: [String: Any]] {
            let plugins = (try runCLI(["plugin", "list"])["result"] as? [String: Any])?["plugins"] as? [[String: Any]] ?? []
            return Dictionary(uniqueKeysWithValues: plugins.compactMap { plugin in (plugin["id"] as? String).map { ($0, plugin) } })
        }
        let record = try unwrap(try pluginRecords()["note-commands"])
        try assert(record["presentation"] as? String == "headless", "\(record)")
        try assert(record["valid"] as? Bool == true, "\(record["errors"] ?? "")")
        let allCommands = ["mcp", "plan", "goal", "skill", "login", "plugin", "greet", "notes", "later", "broken"]

        try openTask(named: "Headless task")
        try click(waitFor("message-composer", timeout: .seconds(10)))
        _ = try waitFor("conversation-plan-button", timeout: .seconds(10))
        try assert(try query("plugin-entry-note-commands") == nil, "A headless plugin has no button in the composer.")
        try type("/")
        _ = try waitFor("slash-menu", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The plugin's commands follow the built-in ones: \(slashRows())") { self.slashRows() == allCommands }
        let later = try waitFor("slash-command-later")
        try assert(!later.enabled, "The available handler disables /later.")
        try assert(later.value == "Not yet", "The row shows the reason: \(later.value ?? "nil")")
        try attach("A headless plugin's commands follow the built-in ones")
        try attach("The command menu with /greet, /notes and a disabled /later", elementID: "slash-menu")
        try click(later)
        try assert(staysTrue(for: 2) { self.composerText() == "/" }, "A disabled command does nothing when clicked.")
        try assert(try query("slash-menu") != nil, "and the menu stays open.")

        // A command without a list runs at once; its text replaces the command.
        try type("g")
        try waitUntil(timeout: .seconds(5), "Typing narrows the commands by prefix: \(slashRows())") { self.slashRows() == ["goal", "greet"] }
        try clickSlashRow("slash-command-greet")
        try waitUntil(timeout: .seconds(10), "/greet's text replaces the command: \(composerText())") { self.composerText() == "Hello from Headless task " }
        try waitForAbsence("slash-menu", timeout: .seconds(5))
        try clearComposer()

        // A handler that throws shows its message under the composer and removes the typed command.
        try type("Keep /bro")
        try clickSlashRow("slash-command-broken")
        try waitUntil(timeout: .seconds(10), "The failed command is removed: \(composerText())") { self.composerText() == "Keep " }
        let failure = try waitFor("codex-chat-error", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: failure).contains("Broken on purpose") || (failure.text ?? "").contains("Broken on purpose"), accessibleLabelOrValue(of: failure))
        try attach("A failing command shows its error under the composer")
        try clearComposer()

        // A command with a list shows the items its list handler builds through task.get.
        try type("/notes")
        let titleNote = try waitFor("slash-item-note-title", timeout: .seconds(10))
        try assert(try query("slash-item-note-plain") != nil, "The plain note is listed.")
        try assert(accessibleLabelOrValue(of: try query("slash-menu-title")) == "Notes", "The list's title.")
        try assert(titleNote.value == "Headless task", "The item's detail is the task title the plugin read: \(titleNote.value ?? "nil")")
        try assert(try query("slash-plan-note-title") != nil, "The item has its button.")
        try assert(try query("slash-plan-note-plain") == nil, "An item without buttons has none.")
        try attach("/notes lists the items the plugin built from task.get")
        try attach("/notes list with an item button", elementID: "slash-menu")
        try type(" heading")
        try waitForAbsence("slash-item-note-plain", timeout: .seconds(5))
        try clickSlashRow("slash-item-note-title")
        try waitUntil(timeout: .seconds(10), "Choosing an item inserts its choose text: \(composerText())") { self.composerText() == "Note: Headless task " }
        try waitForAbsence("slash-menu", timeout: .seconds(5))
        try clearComposer()

        // An item's button calls the press handler, which turns plan mode on.
        try assert(try !isModeOn("conversation-plan-button"), "The task starts outside plan mode.")
        try type("/notes")
        try clickSlashRow("slash-plan-note-title")
        try waitUntil(timeout: .seconds(10), "The press handler's composer.setMode turns plan mode on.") { try self.isModeOn("conversation-plan-button") }
        try waitUntil(timeout: .seconds(5), "Pressing removes the typed command: \(composerText())") { self.composerText().isEmpty }
        try attach("The item's button turned plan mode on through the plugin")
        try clearComposer()

        // A disabled plugin's commands aren't offered.
        try cli(["plugin", "disable", "--id", "note-commands"])
        try type("/")
        try waitUntil(timeout: .seconds(10), "Disabling the plugin removes its commands: \(slashRows())") { self.slashRows() == Array(allCommands.prefix(6)) }
        try clearComposer()
        try cli(["plugin", "enable", "--id", "note-commands"])
        try type("/")
        try waitUntil(timeout: .seconds(10), "Enabling it restores them: \(slashRows())") { self.slashRows() == allCommands }
        try clearComposer()

        // Invalid headless plugins and commands.
        try writeInstalledPlugin("no-commands", source: "var x = 1;", presentation: "headless")
        try writeInstalledPlugin("headless-board", source: source, placement: "mainSidebar", presentation: "headless", commands: commands)
        try writeInstalledPlugin("plan-again", source: "Playhouse.commands.register('plan', { run: function () { return {}; } });",
                                 presentation: "headless", commands: [["name": "plan", "detail": "Another plan"]])
        try writeInstalledPlugin("never-registered", source: "var x = 1;", presentation: "headless", commands: [["name": "ghost", "detail": "Never registered"]])
        // A plugin whose available handler fails lists its commands disabled with the error.
        try writeInstalledPlugin("flaky-commands", source: """
            Playhouse.commands.register("flaky", {
              available: function () { throw new Error("Can't tell yet"); },
              run: function () { return { text: "never" }; }
            });
            """, presentation: "headless", commands: [["name": "flaky", "detail": "Can't tell"]])
        // Refreshing bumps the plugins revision, so the window reads the new folders too.
        try cli(["plugin", "refresh"])
        let records = try pluginRecords()
        let expectedErrors = [
            "no-commands": "needs at least one command",
            "headless-board": "its placement must be \"composerActions\"",
            "plan-again": "/plan is a built-in command.",
            "never-registered": "never calls Playhouse.commands.register(\"ghost\"",
        ]
        for (pluginID, error) in expectedErrors {
            let errors = records[pluginID]?["errors"] as? [String] ?? []
            try assert(records[pluginID]?["valid"] as? Bool == false, pluginID)
            try assert(errors.contains { $0.contains(error) }, "\(pluginID): \(errors)")
        }
        try assert(records["flaky-commands"]?["valid"] as? Bool == true, "\(records["flaky-commands"] ?? [:])")
        try type("/")
        let flaky = try waitFor("slash-command-flaky", timeout: .seconds(10))
        try assert(!flaky.enabled, "A failing available handler disables the plugin's commands.")
        try assert((flaky.value ?? "").contains("Can't tell yet"), "The row shows the error: \(flaky.value ?? "")")
        let refreshedCommands = Array(allCommands.prefix(6)) + ["flaky"] + Array(allCommands.dropFirst(6))
        try assert(slashRows() == refreshedCommands, "Invalid plugins offer no commands: \(slashRows())")
        try attach("A failing available handler lists /flaky disabled with its error", elementID: "slash-menu")
        let entries = try cli(["slash-commands", "list", "--task", taskID])["commands"] as? [[String: Any]] ?? []
        try assert(entries.first { $0["name"] as? String == "plan" }?["pluginID"] as? String == "built-in-commands", "/plan stays the built-in one.")
    }

    // case-contract: test_conversation_history_defers_earlier_images | A reader that asks history to defer images (--defer-images, as the app does) gets image data only for the newest turn the user started: earlier messages with images come back marked imagesDeferred with no image data, on the newest page, on an earlier --before page, where every image waits, and in the history a send returns, while plain history stays complete and never carries the mark, and the mark is never stored. conversation images returns the exact stored images of the named messages and nothing for a message without images; in a Codex conversation, whose user images Playhouse stores the same way, an earlier image is deferred the same way and read back from the store. Naming no message fails with invalid_argument and an unknown task fails with not_found. Reopening the conversation in the visible UI reads no image data until the reader scrolls up: each earlier image then loads when its message comes into view and is shown, and a turn sent afterwards from the composer keeps the loaded images without reading them again.
    func test_conversation_history_defers_earlier_images() throws {
        let claude = dataDirectory.appendingPathComponent("claude-fixture-deferred-images")
        try copyFixtureFile(at: fixture.root.appendingPathComponent("claude-fixture-ui"), to: claude)
        let codex = dataDirectory.appendingPathComponent("codex-fixture-image-serial-success")
        try copyFixtureFile(at: fixture.root.appendingPathComponent("codex-fixture-ui"), to: codex)
        for (executable, owner, contents) in [
            (claude, ".playhouse-claude-fixture-owner", "Playhouse test owns this Claude Code protocol fixture (v1).\n"),
            (codex, ".playhouse-codex-fixture-owner", "Playhouse test owns this Codex protocol fixture (v1).\n"),
        ] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            try Data(contents.utf8).write(to: dataDirectory.appendingPathComponent(owner))
        }
        claudeFixtureExecutable = claude.path
        codexFixtureExecutable = codex.path
        try launchApp(defaultParent: fixture.parent.path)

        /// A 48-pixel square PNG of one color, written with Python's zlib (the image has no PIL).
        func writeImage(_ name: String, red: Int, green: Int, blue: Int) throws -> String {
            let url = dataDirectory.appendingPathComponent(name)
            let script = """
                import struct, sys, zlib
                r, g, b = (int(v) for v in sys.argv[2:5])
                raw = b"".join(b"\\x00" + bytes([r, g, b, 255]) * 48 for _ in range(48))
                def chunk(kind, data):
                    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)
                png = b"\\x89PNG\\r\\n\\x1a\\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 48, 48, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
                open(sys.argv[1], "wb").write(png)
                """
            try command("/usr/bin/python3", ["-c", script, url.path, String(red), String(green), String(blue)])
            return url.path
        }
        let firstImage = try writeImage("first-turn.png", red: 26, green: 153, blue: 178)
        let secondImage = try writeImage("second-turn.png", red: 230, green: 128, blue: 26)
        func result(_ arguments: [String]) throws -> [String: Any] { try cli(arguments) }
        func messages(_ history: [String: Any]) -> [[String: Any]] { history["messages"] as? [[String: Any]] ?? [] }
        func imageURLs(_ message: [String: Any]) -> [String] { message["imageDataURLs"] as? [String] ?? [] }
        func imageMessages(_ history: [String: Any]) -> [[String: Any]] {
            messages(history).filter { !imageURLs($0).isEmpty || $0["imagesDeferred"] as? Bool == true }
        }
        /// Each message holding or deferring images, as "id:image count:deferred".
        func imageStates(_ history: [String: Any]) -> [String] {
            imageMessages(history).map { "\($0["id"] as? String ?? ""):\(imageURLs($0).count):\($0["imagesDeferred"] as? Bool == true)" }
        }
        func reads(_ event: String, taskID: String) throws -> [[String: Any]] {
            try diagnosticEvents().filter { $0["event"] as? String == event && $0["taskID"] as? String == taskID.uppercased() }
        }
        /// Whether two decoded JSON values are equal, compared as their sorted-key JSON.
        func same(_ a: Any?, _ b: Any?) -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            func json(_ value: Any) -> Data? { try? JSONSerialization.data(withJSONObject: [value], options: [.sortedKeys]) }
            return json(a) != nil && json(a) == json(b)
        }
        /// Rows of the conversation store, each column as text.
        func conversationRows(_ sql: String) throws -> [[String?]] {
            let script = """
                import json, sqlite3, sys
                db = sqlite3.connect(sys.argv[1], timeout=30)
                rows = db.execute(sys.argv[2]).fetchall()
                print(json.dumps([[None if v is None else (v.decode() if isinstance(v, bytes) else str(v)) for v in row] for row in rows]))
                """
            let output = try command("/usr/bin/python3", ["-c", script, dataDirectory.appendingPathComponent("Conversations-v1.sqlite").path, sql])
            return try unwrap(try JSONSerialization.jsonObject(with: output) as? [[Any]]).map { $0.map { $0 as? String } }
        }

        let taskID = try unwrap(try result([
            "task", "create", "--title", "Claude deferred images", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        _ = try runCLI(["conversation", "send", taskID, "--message", "Say hello.", "--image", firstImage])
        let second = try result(["conversation", "send", taskID, "--message", "Long history turn 2.", "--image", secondImage, "--defer-images"])
        let full = try result(["conversation", "history", taskID])
        let fullImageMessages = imageMessages(full)
        try assert(fullImageMessages.map { $0["text"] as? String } == ["Say hello.", "Long history turn 2."], "\(fullImageMessages.map { $0["text"] ?? "" })")
        let firstMessage = fullImageMessages[0], secondMessage = fullImageMessages[1]
        let firstID = try unwrap(firstMessage["id"] as? String), secondID = try unwrap(secondMessage["id"] as? String)
        try assert(fullImageMessages.allSatisfy { imageURLs($0).count == 1 && imageURLs($0)[0].hasPrefix("data:image/png;base64,") }, "Each image message holds its PNG.")
        try assert(imageURLs(firstMessage) != imageURLs(secondMessage), "The two images differ.")
        try assert(messages(full).allSatisfy { $0["imagesDeferred"] == nil }, "Plain history is complete and unmarked.")

        func assertFirstDeferred(_ history: [String: Any], _ context: String) throws {
            try assert(imageStates(history) == ["\(firstID):0:true", "\(secondID):1:false"], "\(context): \(imageStates(history))")
            try assert(same(imageMessages(history).last, secondMessage), "\(context): the newest turn keeps its image and is not marked.")
        }
        try assertFirstDeferred(second, "The history a send returns defers the earlier turn's image")
        let deferred = try result(["conversation", "history", taskID, "--defer-images"])
        try assertFirstDeferred(deferred, "Complete history defers the earlier turn's image")
        func withoutImages(_ history: [String: Any]) -> [[String: Any]] {
            messages(history).map { message -> [String: Any] in
                var message = message
                message["imageDataURLs"] = [String]()
                message["imagesDeferred"] = nil
                return message
            }
        }
        try assert(same(withoutImages(deferred), withoutImages(full)), "Deferring changes nothing but the image data.")
        let page = try result(["conversation", "history", taskID, "--limit", "80", "--defer-images"])
        try assertFirstDeferred(page, "The newest page defers the earlier turn's image")
        try assert(page["earlierMessageCount"] as? Int == 0, "The page is the whole conversation.")
        let newestRead = try unwrap(try reads("conversation.history.read", taskID: taskID).last)
        try assert(["source", "deferredImageMessageCount", "hydratedImageMessageCount"].map { newestRead[$0] as? String } == ["stored-page", "1", "1"], "\(newestRead)")
        let earlier = try result(["conversation", "history", taskID, "--limit", "80", "--before", secondID, "--defer-images"])
        try assert(imageStates(earlier) == ["\(firstID):0:true"], "An earlier page defers every image it holds: \(imageStates(earlier))")
        let earlierRead = try unwrap(try reads("conversation.history.read", taskID: taskID).last)
        try assert(["deferredImageMessageCount", "hydratedImageMessageCount"].map { earlierRead[$0] as? String } == ["1", "0"], "\(earlierRead)")
        let plainReadCount = try reads("conversation.history.read", taskID: taskID).count
        _ = try result(["conversation", "history", taskID, "--limit", "80"])
        let plainRead = try reads("conversation.history.read", taskID: taskID)[plainReadCount]
        try assert(["deferredImageMessageCount", "hydratedImageMessageCount"].map { plainRead[$0] as? String } == ["0", "2"], "\(plainRead)")

        let imageless = try unwrap(messages(full).first { $0["role"] as? String == "assistant" }?["id"] as? String)
        func images(_ arguments: [String]) throws -> [[String: Any]] {
            try unwrap(try runCLI(["conversation", "images"] + arguments)["result"] as? [[String: Any]])
        }
        let read = try images([taskID, "--message", secondID, "--message", imageless, "--message", firstID])
        try assert(Dictionary(uniqueKeysWithValues: read.map { ($0["id"] as? String ?? "", imageURLs($0)) }) == [firstID: imageURLs(firstMessage), secondID: imageURLs(secondMessage)],
                   "The named messages' exact images are returned, and nothing for a message without images.")
        try assert(Dictionary(uniqueKeysWithValues: read.map { ($0["id"] as? String ?? "", $0["turnID"] as? String) }) == [firstID: firstMessage["turnID"] as? String, secondID: secondMessage["turnID"] as? String],
                   "Each image's turn is returned.")
        let imagesRead = try unwrap(try reads("conversation.images.read", taskID: taskID).last)
        try assert(["requestedMessageCount", "returnedMessageCount"].map { imagesRead[$0] as? String } == ["3", "2"], "\(imagesRead)")
        try assert(try images([taskID, "--message", imageless, "--message", "no-such-message"]).isEmpty, "No images for imageless or unknown messages.")
        try assertCLIError(try runCLI(["conversation", "images", taskID], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["conversation", "images", UUID().uuidString, "--message", firstID], expectedStatus: 3), code: "not_found")

        let third = try result(["conversation", "send", taskID, "--message", "Say hello.", "--defer-images"])
        try assert(imageStates(third) == ["\(firstID):0:true", "\(secondID):0:true"], "Once a later turn starts, both earlier images are deferred: \(imageStates(third))")
        try assert(try reads("conversation.history.read", taskID: taskID).last?["deferredImageMessageCount"] as? String == "2", "Both are counted deferred.")
        let payloads = try conversationRows("SELECT payload FROM conversation_messages WHERE task_id = '\(taskID.uppercased())'").compactMap { $0[0] }
        try assert(!payloads.isEmpty, "The conversation is stored.")
        try assert(!payloads.contains { $0.contains("imagesDeferred") }, "The mark describes one read and is never stored.")
        let resumed = try result(["conversation", "history", taskID])
        try assert(same(imageMessages(resumed), [firstMessage, secondMessage]), "Plain history still carries every image after deferred reads.")

        // A Codex user's images are stored by Playhouse too, so a deferred one is read back from the store.
        let codexTask = try unwrap(try result([
            "task", "create", "--title", "Codex deferred images", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "codex",
        ])["id"] as? String)
        _ = try runCLI(["conversation", "send", codexTask, "--image", firstImage])
        _ = try runCLI(["conversation", "send", codexTask, "--message", "Continue using the earlier image as context."])
        let codexImageMessages = imageMessages(try result(["conversation", "history", codexTask]))
        try assert(codexImageMessages.map { $0["role"] as? String } == ["user"], "\(codexImageMessages)")
        let codexImageID = try unwrap(codexImageMessages.first?["id"] as? String)
        try assert(imageStates(try result(["conversation", "history", codexTask, "--defer-images"])) == ["\(codexImageID):0:true"], "A Codex thread's earlier image is deferred too.")
        let codexImages = try images([codexTask, "--message", codexImageID])
        try assert(codexImages.map { $0["id"] as? String } == [codexImageID], "The Codex image's message is returned.")
        try assert(codexImages.first.map(imageURLs) == codexImageMessages.first.map(imageURLs), "Its exact image is returned.")
        try assert(try reads("conversation.images.read", taskID: codexTask).last?["returnedMessageCount"] as? String == "1", "A Codex image is read from Playhouse's store.")
        let storedCodexImages = try conversationRows("SELECT image_data_urls FROM conversation_messages WHERE task_id = '\(codexTask.uppercased())' AND id = '\(codexImageID)'")
        try assert(storedCodexImages.count == 1 && storedCodexImages.first?[0] != nil, "A Codex user image is stored with its message.")

        // The app defers images itself: opening the conversation reads none of the earlier ones.
        let latestQuestionID = try unwrap(messages(third).last { $0["role"] as? String == "user" && $0["text"] as? String == "Say hello." }?["id"] as? String)
        let historyReadsBeforeOpen = try reads("conversation.history.read", taskID: taskID).count
        let imageReadsBeforeOpen = try reads("conversation.images.read", taskID: taskID).count
        func imageReadsSinceOpen() -> [[String: Any]] {
            Array(((try? reads("conversation.images.read", taskID: taskID)) ?? []).dropFirst(imageReadsBeforeOpen))
        }
        try openTask(named: "Claude deferred images")
        let scrollView = try waitFor("conversation-scroll-view")
        try waitUntil(timeout: .seconds(20), "The latest question is visible on open.") {
            guard let question = try self.query("user-message-\(latestQuestionID)") else { return false }
            return question.bottom > scrollView.top && question.top < scrollView.bottom
        }
        try waitUntil(timeout: .seconds(10), "Opening reads the newest page with both earlier images deferred.") {
            ((try? reads("conversation.history.read", taskID: taskID)) ?? []).dropFirst(historyReadsBeforeOpen).contains {
                $0["deferredImageMessageCount"] as? String == "2" && $0["hydratedImageMessageCount"] as? String == "0"
            }
        }
        let firstChatImage = "chat-image-\(firstID)-0", secondChatImage = "chat-image-\(secondID)-0"
        try assert(try query(firstChatImage) == nil && query(secondChatImage) == nil, "No earlier image is shown before the reader scrolls up.")
        try assert(imageReadsSinceOpen().isEmpty, "Opening the conversation reads no deferred image data.")
        try attach("Deferred images: conversation opens on the latest turn without reading earlier images")

        func isVisible(_ id: String) -> Bool {
            guard let image = (try? query(id)) ?? nil, image.width > 0, image.height > 0,
                  let view = (try? query("conversation-scroll-view")) ?? nil else { return false }
            return image.bottom > view.top && image.top < view.bottom
        }
        // The fixture's turns hold many replies, so each step scrolls a screenful's worth. It stops at
        // the image's placeholder too: the image loads only after that shows, and a step taken before
        // it did could scroll past the message.
        func scrollUp(until id: String, messageID: String) throws {
            let view = try waitFor("conversation-scroll-view")
            for _ in 0..<40 {
                guard !isVisible(id), !isVisible("deferred-chat-image-\(messageID)") else { break }
                try scroll(over: view, clicks: -8)
                Thread.sleep(forTimeInterval: 0.3)
            }
        }
        try assert(imageReadsSinceOpen().isEmpty, "No image data is read while the reader stays on the latest turn.")
        try scrollUp(until: secondChatImage, messageID: secondID)
        try waitUntil(timeout: .seconds(10), "The second turn's image loads once its message scrolls into view.") { isVisible(secondChatImage) }
        try assert(try query("deferred-chat-image-\(secondID)") == nil, "The loaded image replaces its placeholder.")
        try attach("Deferred images: the second turn's image loaded on scroll")
        try scrollUp(until: firstChatImage, messageID: firstID)
        try waitUntil(timeout: .seconds(10), "The first turn's image loads once its message scrolls into view.") { isVisible(firstChatImage) }
        try attach("Deferred images: the first turn's image loaded on scroll")
        let loaded = imageReadsSinceOpen()
        try assert(loaded.compactMap { Int($0["returnedMessageCount"] as? String ?? "") }.reduce(0, +) == 2, "Each earlier image is read once, when its message comes into view: \(loaded)")

        // A turn sent from the composer brings back history with the images deferred again; the loaded ones stay.
        let historyReadsBeforeSend = try reads("conversation.history.read", taskID: taskID).count
        try sendFromComposer("Say hello again.")
        func sentTurnAnswered() -> Bool {
            guard let history = try? result(["conversation", "history", taskID]) else { return false }
            let ordinary = ordinaryMessages(messages(history))
            return ordinary.dropLast().last?["text"] as? String == "Say hello again." && ordinary.last?["role"] as? String == "assistant"
        }
        try waitUntil(timeout: .seconds(60), "The new turn and its status nudges should finish.") { try sentTurnAnswered() && self.noTurnIsRunning() }
        // The test's own polls read complete history without a limit; only the window reads the newest 80.
        try waitUntil(timeout: .seconds(10), "The history the window receives for the completed turn defers the earlier images again.") {
            ((try? reads("conversation.history.read", taskID: taskID)) ?? []).dropFirst(historyReadsBeforeSend).contains {
                $0["messageLimit"] as? String == "80" && $0["deferredImageMessageCount"] as? String == "2" && $0["hydratedImageMessageCount"] as? String == "0"
            }
        }
        try assert(!(try reads("conversation.history.read", taskID: taskID).dropFirst(historyReadsBeforeSend).contains {
            $0["messageLimit"] as? String == "80" && $0["hydratedImageMessageCount"] as? String != "0"
        }), "No history the window receives after the send carries earlier image data.")
        try scrollUp(until: secondChatImage, messageID: secondID)
        try waitUntil(timeout: .seconds(10), "The second turn's image stays loaded after a later turn.") { isVisible(secondChatImage) }
        try scrollUp(until: firstChatImage, messageID: firstID)
        try waitUntil(timeout: .seconds(10), "The first turn's image stays loaded after a later turn.") { isVisible(firstChatImage) }
        try assert(imageReadsSinceOpen().count == loaded.count, "Images already loaded are not read again after a later turn.")
        try attach("Deferred images: loaded images kept after a later turn")
    }

    // case-contract: test_task_reply_shows_turn_token_usage | An ordinary task's conversation shows what each turn cost under the turn's last reply, as the standalone chat does. Before any turn the task's history marks no message; after two Claude fixture turns (Tell me a story.) the history marks only each turn's last assistant reply, with that turn's recorded usage exactly as its Token Stats row (1,000 input, 200 output, 300 cache read, 100 cache write), leaving the prompts and the turns' earlier replies unmarked. `task token-usage --turn` for each task turn lists only that turn's row (1,600 tokens) with the model calls only its own requests made in the task's one session (3 model calls, all main agent), and an unknown turn is not_found. In the open task, each turn sent from the composer shows a token line (1.6K tokens (input 1.1K / 300, output 200)) directly beneath its last reply, below the reply's own call line on the line with its time, whose tooltip names the turn's total and its parts and explains that the number after the slash is the cached input, while the prompts show none, and each turn keeps its own counter after the next turn; clicking the first turn's counter opens the window's Token Stats modal for that turn alone, with its total (1,600, not the task's 3,200), only its own turn row and its 3 model calls, which Done closes, leaving the task open, and the second turn's counter opens its own row. The history marking and the counter are Playhouse-owned and read the turn rows that the shared recording path writes for both Claude and Codex, so one representative provider (Claude) covers the case.
    func test_task_reply_shows_turn_token_usage() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-task-turn-token-usage")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        // The fixture logs each turn's requests in the task's session file here, which a turn's Token
        // Stats read; the window's own bridge requests take the directory from PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR.
        let claudeConfig = dataDirectory.appendingPathComponent("claude-config").path
        environment["CLAUDE_CONFIG_DIR"] = claudeConfig
        environment["PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR"] = claudeConfig
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let title = "Task turn tokens"
        let taskID = try createTask(title)
        _ = try cli(["conversation", "provider", taskID, "set", "claude", "--keep-default"], extraEnvironment: environment)
        try openTask(named: title)
        func counters() -> [AccessibleElement] { ((try? queryAll("message-token-usage-*")) ?? []).filter { $0.width > 0 } }
        try assert(counters().isEmpty, "A task with no turn has no reply to show tokens under.")

        // "Tell me a story." reports its outcome, so each send is exactly one Claude turn.
        let prompt = "Tell me a story."
        func send() throws {
            let earlier = fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt)
            try sendFromComposer(prompt)
            try waitUntil(timeout: .seconds(30), "The task's turn should finish.") {
                try self.fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt) > earlier && self.noTurnIsRunning()
            }
        }
        func markedReplies() throws -> [(id: String, turnID: String, usage: [String: Int])] {
            try unwrap(try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]]).compactMap { message in
                guard let usage = message["turnTokenUsage"] as? [String: Int], let id = message["id"] as? String,
                      let turnID = message["turnID"] as? String else { return nil }
                return (id, turnID, usage)
            }
        }
        // A counter sits directly beneath its reply: below the reply's bubble and above whatever follows.
        func assertCounter(_ counterID: String, under replyID: String) throws {
            let reply = try unwrap(try query("assistant-message-\(replyID)"), "The marked reply is on screen.")
            let counter = try waitFor(counterID)
            // The reply's own call line sits on its time's line above it. The story's answer always carries its two calls (see test_claude_items_show_call_token_usage).
            _ = try assertCallLineBesideTime(of: replyID, reads: "1.3K tokens in 2 calls (input 300 / 900, output 60)")
            try assert(counter.top >= reply.bottom - 2, "The counter sits under its reply: \(counter.bounds) vs \(reply.bounds)")
            try assert(counter.top - reply.bottom < 30, "The counter sits right under its reply: \(counter.bounds) vs \(reply.bounds)")
        }
        func assertText(_ id: String, equals expected: String) throws {
            try waitUntil(timeout: .seconds(10), "Unexpected text for \(id): \(String(describing: try? query(id)))") {
                guard let element = try self.query(id) else { return false }
                return element.label == expected || element.value == expected || element.name == expected
            }
        }
        // Matches TURN_USAGE in scripts/fixtures/claude-code-fixture.py: 1,000 + 200 + 300 + 100, the
        // input before the slash with its cache write, the cached input after it.
        let description = "This turn used 1,600 tokens: input 1,100 / 300, output 200. In input, the number before the slash "
            + "was sent fresh (1,000 new, 100 written to the cache) and the number after the slash was read from the cache"

        try send()
        let first = try unwrap(try markedReplies().first, "History marks the turn's last reply.")
        try assert(first.usage == ["inputTokens": 1_000, "outputTokens": 200, "cacheReadTokens": 300, "cacheCreationTokens": 100], "\(first.usage)")
        let firstCounterID = "message-token-usage-\(first.id)"
        let firstCounter = try waitFor(firstCounterID, timeout: .seconds(15))
        try assert([firstCounter.name, firstCounter.help ?? "", firstCounter.label].contains { $0.hasPrefix(description) },
                   "The counter names the turn's total, its parts and the slash: \(firstCounter.name) / \(firstCounter.help ?? "")")
        // Hovering the line explains its slash in its tooltip, which ends by offering Token Stats.
        try assert(firstCounter.help?.hasPrefix(description) == true && firstCounter.help?.hasSuffix("Click for Token Stats") == true,
                   "The counter's tooltip explains the slash: \(firstCounter.help ?? "none")")
        let line = "1.6K tokens (input 1.1K / 300, output 200)"
        try waitUntil(timeout: .seconds(5), "The counter reads the turn's total and its parts.") { self.textShown(line) || (firstCounter.text ?? "").contains(line) }
        try assert(counters().count == 1, "Only the turn's last reply shows tokens; the prompt shows none.")
        try assertCounter(firstCounterID, under: first.id)

        try send()
        let marked = try markedReplies()
        try assert(marked.count == 2, "Each turn marks its own last reply: \(marked.map(\.id))")
        try assert(marked[0].id == first.id, "The first turn's reply keeps its mark.")
        try assert(marked[0].turnID != marked[1].turnID, "The marks belong to different turns.")
        let secondCounterID = "message-token-usage-\(marked[1].id)"
        _ = try waitFor(secondCounterID, timeout: .seconds(15))
        try waitUntil(timeout: .seconds(10), "Each reply keeps its own counter.") { counters().count == 2 }
        try assertCounter(secondCounterID, under: marked[1].id)
        try attach("A task's replies show their turn's tokens")
        try attachRegionScreenshot([try waitFor("message-time-\(marked[1].id)"), try waitFor("assistant-message-\(marked[1].id)"), try waitFor(secondCounterID)], named: "The task reply's call line beside its time and its turn's counter beneath it")

        // The first turn's counter opens Token Stats for that turn alone, not the whole task (3,200).
        // The transcript opens the second turn at its top, which can leave the first turn's counter above the viewport.
        try assert(try revealInConversation(firstCounterID), "The first turn's counter scrolls into view.")
        try click(waitFor(firstCounterID))
        _ = try waitFor("token-stats", timeout: .seconds(10))
        try assertText("token-stats-total", equals: "1,600")
        _ = try waitFor("token-stats-turn-\(first.turnID)", timeout: .seconds(5))
        try assert(try query("token-stats-turn-\(marked[1].turnID)") == nil, "Token Stats lists no other turn of the task.")
        // Its model calls are only its own requests in the task's session, not the later turn's.
        _ = try waitFor("token-stats-total-calls", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The turn counts only its own requests: \(accessibleLabelOrValue(of: try? query("token-stats-total-calls")))") {
            accessibleLabelOrValue(of: try self.query("token-stats-total-calls")) == "3 model calls · 3 main, 0 across 0 subagents"
        }
        try attach("The task reply's counter opens Token Stats for that turn alone")
        try click(waitFor("close-token-stats-button"))
        try waitForAbsence("token-stats", timeout: .seconds(5))
        _ = try waitFor("task-view-title", timeout: .seconds(5))

        try assert(try revealInConversation(secondCounterID), "The second turn's counter scrolls into view.")
        try click(waitFor(secondCounterID))
        _ = try waitFor("token-stats-turn-\(marked[1].turnID)", timeout: .seconds(10))
        try assert(try query("token-stats-turn-\(first.turnID)") == nil, "The second turn's Token Stats leave out the first turn.")
        try assertText("token-stats-total", equals: "1,600")
        try click(waitFor("close-token-stats-button"))
        try waitForAbsence("token-stats", timeout: .seconds(5))
    }
    // case-contract: test_claude_items_show_call_token_usage | Each message and tool call a Claude model call produced shows what that call cost: its new input, cached input, cache writes and output. After a Claude task turn (Show call tokens.) that writes commentary and reads README.md with a shell command in one call, runs Glob in a second, runs Playhouse's own outcome report in a third and answers in a fourth, the history marks each call once, on the last item it produced that the conversation shows: the shell call carries the first call's final usage (12 input, 1,000 cached, 0 cache write, 30 output), which arrives once the call's stream ends and replaces the 2 output tokens its content blocks streamed with, the Glob call the second's (20, 1,100, 50, 15), the report call, a timeline row with its command and place like any other tool call, the third's (9, 1,300, 0, 4) and the final answer, stored under its own final ID, the fourth's (5, 1,200, 0, 8), each as one call, while the commentary and the prompt carry none, a second read returns the same marks, and a second such turn marks its own items the same way. An earlier story turn (Tell me a story.), whose answer joins the text of its two calls, marks only that answer, with both calls summed (2 calls: 220 input, 900 cached, 80 cache write, 60 output). A paged read (--limit) that splits these turns gives every item it holds the same marks as the full read. A standalone chat turn with the same prompt, whose report is its chat page close-turn, marks its shell call, Glob call, report call and answer the same way, through the same history read. Each line reads its calls' total, then the input sent fresh (cache writes included), a slash and the cached input, then the output, so its parts add up to the total. In the open task an answer shows its own calls' line on the line with its time, above the answer: the story answer's 1.3K tokens in 2 calls (input 300 / 900, output 60) and the call-tokens answer's 1.2K tokens (input 5 / 1.2K, output 8), and an answer that ends its turn also shows the whole turn's token counter directly beneath it; in the turn's Worked for the commentary shows no line, and the shell call's, the Glob call's and the report call's rows, which are collapsed, show none until expanded, when each shows its call's line at its bottom, beside its duration (1K tokens (input 12 / 1K, output 30); 1.2K tokens (input 70 / 1.1K, output 15); 1.3K tokens (input 9 / 1.3K, output 4)), hidden again once collapsed, and hovering the Glob call's line shows a tooltip with its exact counts that explains the number after the slash is the cached input. After the second turn the first turn's calls, loaded on an earlier page as the reader scrolls up, render inline with the same marks: the Glob call, which does not collapse, shows its line at its bottom, while the shell call, which collapses, shows none until expanded, and the outcome report renders inline as a shell call showing its task outcome command and, once shown, its own call's line (1.3K tokens (input 9 / 1.3K, output 4)). The standalone chat shows its answer's call line beside its time, wrapped in its narrow column rather than cut off, and its turn's counter beneath the answer the same way. Claude reports each call's usage on the events of its content blocks with the call's message ID, a Claude-specific path, so Codex has its own case.
    func test_claude_items_show_call_token_usage() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-call-tokens")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        // The standalone chat runs on the default provider.
        try cli(["settings", "set-default-provider", "claude"])
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let title = "Call tokens"
        let taskID = try createTask(title)
        _ = try cli(["conversation", "provider", taskID, "set", "claude", "--keep-default"], extraEnvironment: environment)
        try openTask(named: title)
        func send(_ prompt: String) throws {
            let earlier = fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt)
            try sendFromComposer(prompt)
            try waitUntil(timeout: .seconds(30), "The turn \(prompt) should finish.") {
                try self.fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt) > earlier && self.noTurnIsRunning()
            }
        }
        func lineText(_ itemID: String) -> String? { textOf("conversation-item-token-usage-\(itemID)") }
        func assertLine(_ itemID: String, reads expected: String) throws {
            try waitUntil(timeout: .seconds(15), "The line of \(itemID) reads \(expected): \(lineText(itemID) ?? "none")") { lineText(itemID) == expected }
        }
        // An answer shows its own calls beside its time; one that ends its turn also shows the turn's line under it.
        func assertTurnLine(_ answerID: String, ownCalls: String) throws -> [AccessibleElement] {
            let counter = try waitFor("message-token-usage-\(answerID)", timeout: .seconds(15))
            try assert(![counter.name, counter.help ?? "", counter.label].contains { $0.contains("own call") }, "The turn's counter names only the turn: \(counter.help ?? "")")
            let callLine = try assertCallLineBesideTime(of: answerID, reads: ownCalls)
            let answer = try waitFor("assistant-message-\(answerID)")
            try assert(counter.top >= answer.bottom - 2 && counter.top - answer.bottom < 30, "The turn's line sits right under its answer: \(counter.bounds) vs \(answer.bounds)")
            return [callLine, answer, counter]
        }

        // The story's answer joins the text of its two calls, so its line names both.
        try send("Tell me a story.")
        let storyAnswer = try unwrap((try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]] ?? []).last {
            $0["role"] as? String == "assistant" && $0["callTokenUsage"] != nil
        }?["id"] as? String)
        _ = try assertTurnLine(storyAnswer, ownCalls: "1.3K tokens in 2 calls (input 300 / 900, output 60)")

        let prompt = "Show call tokens."
        try send(prompt)
        let turn = try callTokensTurnLinux(conversationID: taskID, prompt: prompt, index: 0)
        let answerLines = try assertTurnLine(turn.answer, ownCalls: "1.2K tokens (input 5 / 1.2K, output 8)")
        try attachRegionScreenshot(answerLines, named: "The answer's call tokens beside its time and the turn's beneath it")

        // The finished turn folds its commentary and calls into Worked for, where each row is collapsed.
        try toggleDisclosure("codex-activity-disclosure", to: "Expanded")
        _ = try waitFor("codex-activity-details", timeout: .seconds(5))
        try openToolCallGroup("codex-activity-tool-group-\(turn.read)")
        try assert(lineText(turn.commentary) == nil, "The commentary's call is shown on its Read call.")
        // The shell call's output is its call's final 30, not the 2 its blocks streamed with, and
        // Playhouse's own outcome report is a row like any other, with its own call's tokens.
        for (call, label) in [
            (turn.read, "1K tokens (input 12 / 1K, output 30)"), (turn.glob, "1.2K tokens (input 70 / 1.1K, output 15)"),
            (turn.report, "1.3K tokens (input 9 / 1.3K, output 4)"),
        ] {
            _ = try waitFor("codex-activity-row-\(call)", timeout: .seconds(5))
            try assert(lineText(call) == nil, "A collapsed row shows no tokens.")
            try click(waitFor("codex-activity-toggle-\(call)"))
            try assertLine(call, reads: label)
            let row = try waitFor("codex-activity-row-\(call)")
            let callLine = try waitFor("conversation-item-token-usage-\(call)")
            try assert(row.bottom - callLine.bottom < 16, "The line sits at the bottom of the expanded row: \(callLine.bounds) in \(row.bounds)")
            let duration = try waitFor("codex-activity-duration-\(call)")
            try assert(abs((duration.top + duration.bottom) - (callLine.top + callLine.bottom)) / 2 < 4, "The line sits beside the row's duration: \(callLine.bounds) vs \(duration.bounds)")
            if call == turn.glob {
                // Hovering the line explains its slash; the Glob call wrote 50 tokens to the cache.
                let help = "The model call that produced this used 1,185 tokens: input 70 / 1,100, output 15. "
                    + "In input, the number before the slash was sent fresh (20 new, 50 written to the cache) "
                    + "and the number after the slash was read from the cache."
                try assert(callLine.help == help, "The line's tooltip explains the slash: \(callLine.help ?? "none")")
                try attachRegionScreenshot([row, callLine], named: "An expanded Worked for row with its call tokens at the bottom")
            }
            if call == turn.report {
                try attachRegionScreenshot([row, callLine], named: "Playhouse's outcome report is a Worked for row with its own call tokens")
            }
            try click(waitFor("codex-activity-toggle-\(call)"))
            try waitForAbsence("conversation-item-token-usage-\(call)", timeout: .seconds(5))
        }
        try click(waitFor("codex-activity-disclosure"))

        // A later turn leaves the first one's calls inline, where only a call that collapses hides its tokens.
        try send(prompt)
        try assert(try revealWholeTranscript(), "The earlier turn should load as the reader scrolls up.")
        try openToolCallGroup("conversation-tool-group-\(turn.read)")
        _ = try unwrap(try scrollTranscriptUntilExists("conversation-tool-call-\(turn.glob)"), "The first turn's Glob call renders inline.")
        try assertLine(turn.glob, reads: "1.2K tokens (input 70 / 1.1K, output 15)")
        // The row can exist before it is laid out in view (its toggle reads as zero-sized), so bring it into view first.
        func revealReadCall() throws {
            _ = try unwrap(try scrollTranscriptUntilExists("conversation-tool-call-\(turn.read)"), "The first turn's Read call renders inline.")
            try assert(try revealInConversation("conversation-tool-call-\(turn.read)"), "The first turn's Read call scrolls into view.")
        }
        try revealReadCall()
        try assert(lineText(turn.read) == nil, "A collapsed call shows no tokens.")
        try click(waitFor("conversation-tool-call-toggle-\(turn.read)"))
        // On Linux the transcript has been seen reopening on its newest turn after this scroll (a late
        // history reload whose trigger is still open), taking the expanded call away; scroll back and expand it again.
        if (try? waitUntil(timeout: .seconds(5)) { lineText(turn.read) != nil }) == nil {
            try revealReadCall()
            if lineText(turn.read) == nil { try click(waitFor("conversation-tool-call-toggle-\(turn.read)")) }
        }
        try assertLine(turn.read, reads: "1K tokens (input 12 / 1K, output 30)")
        try attach("Inline tool calls show their call tokens")
        try click(waitFor("conversation-tool-call-toggle-\(turn.read)"))
        try waitForAbsence("conversation-item-token-usage-\(turn.read)", timeout: .seconds(5))
        // Playhouse's own outcome report renders inline like any other shell call, with its command and its own tokens.
        _ = try unwrap(try scrollTranscriptUntilExists("conversation-tool-call-\(turn.report)"), "The first turn's outcome report renders inline.")
        try assert(try revealInConversation("conversation-tool-call-\(turn.report)"), "The first turn's outcome report scrolls into view.")
        try assert((textOf("conversation-tool-call-command-\(turn.report)") ?? "").contains("task outcome"), "The report row shows its command.")
        if lineText(turn.report) == nil { try click(waitFor("conversation-tool-call-toggle-\(turn.report)")) }
        try assertLine(turn.report, reads: "1.3K tokens (input 9 / 1.3K, output 4)")
        try attachRegionScreenshot([waitFor("conversation-tool-call-\(turn.report)"), waitFor("conversation-item-token-usage-\(turn.report)")],
                                   named: "Playhouse's outcome report renders inline with its own call tokens")

        // The standalone chat draws its messages with the same rows; its entry is on the board.
        try click(waitFor("back-to-board-button"))
        try click(waitFor("chat-sidebar-button"))
        _ = try waitFor("chat-sidebar")
        let chatID = try unwrap(try cli(["chat", "open"])["id"] as? String)
        let earlier = fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt)
        try typeIntoField("message-composer", text: prompt)
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(30), "The chat turn should finish.") {
            try self.fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt) > earlier && self.noTurnIsRunning()
        }
        let chatTurn = try callTokensTurnLinux(conversationID: chatID, prompt: prompt, index: 0)
        let chatLines = try assertTurnLine(chatTurn.answer, ownCalls: "1.2K tokens (input 5 / 1.2K, output 8)")
        try attachRegionScreenshot(chatLines, named: "The chat answer's call tokens beside its time and the turn's beneath it")
    }

    /// A reply's own call line: on the line with its time, above the reply's bubble.
    func assertCallLineBesideTime(of messageID: String, reads expected: String? = nil) throws -> AccessibleElement {
        let id = "conversation-item-token-usage-\(messageID)"
        if let expected {
            try waitUntil(timeout: .seconds(15), "The reply's call line reads \(expected): \(textOf(id) ?? "none")") { self.textOf(id) == expected }
        }
        let callLine = try waitFor(id)
        let time = try waitFor("message-time-\(messageID)")
        try assert(abs((time.top + time.bottom) - (callLine.top + callLine.bottom)) / 2 < 4, "The call line sits on the time's line: \(callLine.bounds) vs \(time.bounds)")
        let reply = try waitFor("assistant-message-\(messageID)")
        try assert(callLine.bottom <= reply.top + 2, "The call line sits above the reply: \(callLine.bounds) vs \(reply.bounds)")
        return callLine
    }

    /// The items of one call-tokens turn, read from the conversation's history.
    func callTokensTurnLinux(conversationID: String, prompt: String, index: Int) throws -> (answer: String, commentary: String, read: String, glob: String, report: String) {
        let history = try cli(["conversation", "history", conversationID])
        let messages = try unwrap(history["messages"] as? [[String: Any]])
        let activities = history["timelineActivities"] as? [[String: Any]] ?? []
        var turnIDs: [String] = []
        for message in messages where message["role"] as? String == "user" && message["text"] as? String == prompt {
            if let id = message["turnID"] as? String, !turnIDs.contains(id) { turnIDs.append(id) }
        }
        let turnID = try unwrap(turnIDs.indices.contains(index) ? turnIDs[index] : nil, "The conversation has the turn.")
        func message(_ phase: String) throws -> String {
            try unwrap(messages.first { $0["turnID"] as? String == turnID && $0["phase"] as? String == phase }?["id"] as? String)
        }
        func activity(_ prefix: String) throws -> String {
            try unwrap(activities.first { $0["turnID"] as? String == turnID && ($0["id"] as? String)?.hasPrefix(prefix) == true }?["id"] as? String)
        }
        return (try message("final_answer"), try message("commentary"), try activity("toolu_call_tokens_read_"), try activity("toolu_call_tokens_glob_"),
                try activity("toolu_call_tokens_report_"))
    }

    // case-contract: test_codex_items_show_call_token_usage | Each message and tool call a Codex model call produced shows what that call cost. After a Codex task turn whose app-server streams commentary and reports a first call's usage, streams a command and reports a second call's, then streams the answer and reports a third call's, the history marks the commentary with the first call (100 input, 700 cached, 0 cache write, 10 output; Codex's input count includes its cached part), the command with the second (200, 1,000, 0, 30) and the final answer, stored under its own final ID, with the third (100, 1,400, 0, 12), each as one call, while the prompt carries none, and a second such turn marks its own items the same way. In the open task the answer, which ends its turn, shows its own call's line on the line with its time, above the answer (1.5K tokens (input 100 / 1.4K, output 12)), and the turn's token counter directly beneath it (1,050 tokens: input 650 / 250, output 150); in the turn's Worked for, which the final answer folds closed and the reader opens, the commentary's progress panel shows 810 tokens (input 100 / 700, output 10) at its bottom, and the command row shows no line until expanded, when it shows 1.2K tokens (input 200 / 1K, output 30) at its bottom, beside its duration. Codex reports a call's usage once its items have started, without naming the call, so its items are attributed by order, a Codex-specific path.
    func test_codex_items_show_call_token_usage() throws {
        let environment = try installCodexFixture(named: "codex-fixture-call-tokens-unique-turns-success")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let prompt = "Check the workspace."
        let taskID = try openTaskAndSend37(title: "Codex call tokens", provider: "codex", message: prompt, environment: environment)
        try waitUntil(timeout: .seconds(30), "The Codex turn should finish with an answer.") {
            let messages = (try? self.cli(["conversation", "history", taskID]))?["messages"] as? [[String: Any]] ?? []
            let answered = messages.contains { $0["phase"] as? String == "final_answer" }
            return try answered && self.noTurnIsRunning()
        }
        let history = try cli(["conversation", "history", taskID])
        let messages = try unwrap(history["messages"] as? [[String: Any]])
        let answerID = try unwrap(messages.first { $0["phase"] as? String == "final_answer" }?["id"] as? String)
        let commentaryID = try unwrap(messages.first { $0["phase"] as? String == "commentary" }?["id"] as? String)
        let commandID = try unwrap((history["timelineActivities"] as? [[String: Any]] ?? []).first {
            ($0["id"] as? String)?.hasPrefix("item_command_fixture_") == true
        }?["id"] as? String)
        func lineText(_ itemID: String) -> String? { textOf("conversation-item-token-usage-\(itemID)") }
        func assertLine(_ itemID: String, reads expected: String) throws {
            try waitUntil(timeout: .seconds(15), "The line of \(itemID) reads \(expected): \(lineText(itemID) ?? "none")") { lineText(itemID) == expected }
        }

        // The answer ends its turn: its own call sits beside its time, and the turn's line under it
        // (TURN_USAGE in the Codex fixture: 900 input, 250 of it cached, 150 output).
        let answerLine = try waitFor("message-token-usage-\(answerID)", timeout: .seconds(15))
        let named = [answerLine.name, answerLine.help ?? "", answerLine.label]
        try assert(named.contains { $0.hasPrefix("This turn used 1,050 tokens: input 650 / 250, output 150.") }, "\(named)")
        try assert(!named.contains { $0.contains("own call") }, "The turn's counter names only the turn: \(named)")
        let answerCallLine = try assertCallLineBesideTime(of: answerID, reads: "1.5K tokens (input 100 / 1.4K, output 12)")
        let answer = try waitFor("assistant-message-\(answerID)")
        try assert(answerLine.top >= answer.bottom - 2 && answerLine.top - answer.bottom < 30, "The turn's line sits right under its answer.")
        try attachRegionScreenshot([answerCallLine, answer, answerLine], named: "The Codex answer's call tokens beside its time and the turn's beneath it")

        // The final answer folds Worked for: the commentary's line shows only once it is expanded.
        try assert(lineText(commentaryID) == nil, "Collapsed Worked for shows no progress tokens.")
        try toggleDisclosure("codex-activity-disclosure", to: "Expanded")
        _ = try waitFor("codex-activity-details", timeout: .seconds(5))
        try assertLine(commentaryID, reads: "810 tokens (input 100 / 700, output 10)")
        let progress = try waitFor("codex-progress-message-\(commentaryID)")
        let progressLine = try waitFor("conversation-item-token-usage-\(commentaryID)")
        try assert(progressLine.top >= progress.bottom - 2 && progressLine.top - progress.bottom < 20, "The line sits right under the progress text.")
        try attachRegionScreenshot([progress, progressLine], named: "A Codex progress message with its call tokens")
        _ = try waitFor("codex-activity-row-\(commandID)", timeout: .seconds(5))
        try assert(lineText(commandID) == nil, "A collapsed row shows no tokens.")
        try click(waitFor("codex-activity-toggle-\(commandID)"))
        try assertLine(commandID, reads: "1.2K tokens (input 200 / 1K, output 30)")
        let row = try waitFor("codex-activity-row-\(commandID)")
        let commandLine = try waitFor("conversation-item-token-usage-\(commandID)")
        try assert(row.bottom - commandLine.bottom < 16, "The line sits at the bottom of the expanded row.")
        let duration = try waitFor("codex-activity-duration-\(commandID)")
        try assert(abs((duration.top + duration.bottom) - (commandLine.top + commandLine.bottom)) / 2 < 4, "The line sits beside the row's duration.")
        try attachRegionScreenshot([row, commandLine], named: "The expanded Codex command with its call tokens")
    }
    // case-contract: test_standalone_chat_reply_shows_turn_token_usage | A standalone chat shows what each turn cost under the turn's last reply. Providers report usage once per turn, so a history read marks only the last assistant reply of each turn with that turn's recorded usage (input, output, cache read and cache write exactly as the turn's Token Stats row), leaving the user's message and earlier commentary unmarked, and an empty chat has nothing marked. A second turn that replies twice (Claude Code's no-visible-output notice between its answer and a later reply) marks only its last reply, with its own row, while the first reply keeps the first turn's. A history page that ends inside a turn marks none of that turn's messages, because its last reply is on a later page, while an earlier turn whose reply is in the page stays marked, including a reply that ends the page when the next page starts another turn. In the chat, the marked reply shows a token line (1.6K tokens (input 1.1K / 300, output 200)) directly beneath it, whose tooltip names the turn's total and its parts and explains that the number after the slash is the cached input, while prompts and a turn's earlier replies show none, and clicking it opens the window's usual Token Stats modal for that turn alone, which Done closes. A turn's Token Stats read only the session the turn ran in, its page's own session rather than the page the chat is on now, and only the requests sent from the turn's first message until the next turn's: after a third turn (Saturn again) on a new page, the chat's own map reads the new page's session (3 requests) and its own summary still covers every turn (4,800 tokens), while with --turn the first turn's map reads its 2 requests and each Saturn turn's its 3, each holding the prompt that turn sent and listing, by what it says, the injected reminder that turn was sent and no other turn's, every listed item's preview is the start of the text Show reads for it, the second turn's summary lists only its row (1,600 tokens) with its 3 model calls, Raw Input numbers its requests from 1 to 3 and exports its first request with its prompt, a request past its last is not_found, and an unknown turn is not_found. In the window, after that third turn the second turn's counter opens Token Stats with its total (1,600), only its own turn row and 3 model calls, and the first turn's counter opens Token Stats with its 2 model calls, whose Raw Input single-request scope shows Request 2 of 2 and where Show reads that turn's injected reminder and not the other turn's, and its prompt row the Jupiter prompt and not the Saturn one (on the CLI, the first turn's summary has 2 model calls and its latest request's third and fourth items are that reminder and that Jupiter prompt). A fourth turn (Jupiter again) that switches topic with close-turn --continues false is filed on the new page it opens, which has no session yet, but ran in the third turn's page session: with --turn its map reads its own 2 requests with the close_first reminder and its summary lists 2 model calls, and in the window its counter opens Token Stats with 2 model calls and Wasters listing that turn's items rather than the request log's empty state. Every turn's usage row records the session it ran in; with those removed, as in rows recorded before, each turn reads its page's session and the topic-switching turn, which began before its page existed, the previous page's, so the four turns still read 2, 3, 3 and 2 requests. Usage is attributed to Playhouse's local turn on the shared recording path for both Claude and Codex, so one representative provider (Claude) covers the case.
    func test_standalone_chat_reply_shows_turn_token_usage() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-chat-token-usage")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        // The fixture writes each page's session file here, which a turn's Token Stats read; the
        // window's own bridge requests take the same directory from PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR.
        let claudeConfig = dataDirectory.appendingPathComponent("claude-config").path
        environment["CLAUDE_CONFIG_DIR"] = claudeConfig
        environment["PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR"] = claudeConfig
        try cli(["settings", "set-default-provider", "claude"])
        try cli(["settings", "clear-parent"])
        try launchApp(defaultParent: nil, environmentOverrides: environment)
        try click(waitFor("chat-sidebar-button", timeout: .seconds(10)))
        _ = try waitFor("chat-sidebar", timeout: .seconds(10))
        let chatID = try unwrap(try cli(["chat", "open"])["id"] as? String)
        func counters() -> [AccessibleElement] { ((try? queryAll("message-token-usage-*")) ?? []).filter { $0.width > 0 } }
        try assert(counters().isEmpty, "An empty chat has no reply to show tokens under.")

        // The fixture's close-turn-first chat turn answers once; its Saturn turn answers, gets Claude
        // Code's no-visible-output notice, and replies again, so that turn has two replies.
        _ = try waitFor("message-composer", timeout: .seconds(10))
        func send(_ prompt: String) throws {
            let earlier = fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt)
            try sendFromComposer(prompt)
            try waitUntil(timeout: .seconds(30), "The chat turn \(prompt) should finish.") {
                try self.fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt) > earlier && self.noTurnIsRunning()
            }
        }
        func assistantMessageID(_ text: String) throws -> String {
            let messages = try unwrap(try cli(["conversation", "history", chatID])["messages"] as? [[String: Any]])
            return try unwrap(messages.first { ($0["role"] as? String) == "assistant" && ($0["text"] as? String) == text }?["id"] as? String, text)
        }
        // A counter sits directly beneath its reply: below the reply's bubble and above whatever follows.
        func assertCounter(_ counterID: String, under replyID: String) throws {
            let reply = try unwrap(try query("assistant-message-\(replyID)"), "The marked reply is on screen.")
            let counter = try waitFor(counterID)
            // The reply's own call line, when history gives it one, sits on its time's line above it.
            let entry = (try cli(["conversation", "history", chatID])["messages"] as? [[String: Any]] ?? []).first { $0["id"] as? String == replyID }
            if entry?["callTokenUsage"] != nil {
                _ = try assertCallLineBesideTime(of: replyID)
            } else {
                try assert(try query("conversation-item-token-usage-\(replyID)") == nil, "A reply without call usage shows no call line.")
            }
            try assert(counter.top >= reply.bottom - 2, "The counter sits under its reply: \(counter.bounds) vs \(reply.bounds)")
            try assert(counter.top - reply.bottom < 30, "The counter sits right under its reply: \(counter.bounds) vs \(reply.bounds)")
        }
        func markedReplies() throws -> [(id: String, turnID: String, usage: [String: Int])] {
            try unwrap(try cli(["conversation", "history", chatID])["messages"] as? [[String: Any]]).compactMap { message in
                guard let usage = message["turnTokenUsage"] as? [String: Int], let id = message["id"] as? String,
                      let turnID = message["turnID"] as? String else { return nil }
                return (id, turnID, usage)
            }
        }
        func assertText(_ id: String, equals expected: String) throws {
            try waitUntil(timeout: .seconds(10), "Unexpected text for \(id): \(String(describing: try? query(id)))") {
                guard let element = try self.query(id) else { return false }
                return element.label == expected || element.value == expected || element.name == expected
            }
        }
        // Matches TURN_USAGE in scripts/fixtures/claude-code-fixture.py: 1,000 + 200 + 300 + 100, the
        // input before the slash with its cache write, the cached input after it.
        let description = "This turn used 1,600 tokens: input 1,100 / 300, output 200. In input, the number before the slash "
            + "was sent fresh (1,000 new, 100 written to the cache) and the number after the slash was read from the cache"

        try send("Name the largest moon of Jupiter.")
        let first = try unwrap(try markedReplies().first, "History marks the turn's last reply.")
        try assert(first.usage == ["inputTokens": 1_000, "outputTokens": 200, "cacheReadTokens": 300, "cacheCreationTokens": 100], "\(first.usage)")
        let firstCounterID = "message-token-usage-\(first.id)"
        let firstCounter = try waitFor(firstCounterID, timeout: .seconds(15))
        try assert([firstCounter.name, firstCounter.help ?? "", firstCounter.label].contains { $0.hasPrefix(description) },
                   "The counter names the turn's total, its parts and the slash: \(firstCounter.name) / \(firstCounter.help ?? "")")
        let line = "1.6K tokens (input 1.1K / 300, output 200)"
        try waitUntil(timeout: .seconds(5), "The counter reads the turn's total and its parts.") { self.textShown(line) || (firstCounter.text ?? "").contains(line) }
        try assert(counters().count == 1, "Only the turn's last reply shows tokens; the prompt shows none.")
        try assertCounter(firstCounterID, under: first.id)

        try send("Name the largest moon of Saturn.")
        let marked = try markedReplies()
        try assert(marked.count == 2, "Each turn marks its own last reply: \(marked.map(\.id))")
        try assert(marked[0].turnID != marked[1].turnID, "The marks belong to different turns.")
        let secondCounterID = "message-token-usage-\(marked[1].id)"
        _ = try waitFor(secondCounterID, timeout: .seconds(15))
        try waitUntil(timeout: .seconds(10), "Each reply keeps its own counter.") { counters().count == 2 }
        try assert(marked[1].id == (try assistantMessageID("I already answered above.")), "The turn's last reply carries its tokens.")
        let earlierReplyID = try assistantMessageID("Titan is the largest moon of Saturn.")
        try assert(try query("message-token-usage-\(earlierReplyID)") == nil, "The turn's earlier reply shows no counter.")
        try assertCounter(firstCounterID, under: first.id)
        try assertCounter(secondCounterID, under: marked[1].id)
        try attach("Standalone chat replies show their turn's tokens")
        try attachRegionScreenshot([try waitFor("assistant-message-\(marked[1].id)"), try waitFor(secondCounterID)], named: "A reply's small token counter beneath it")

        // A third turn (Saturn again) on a new page runs in a session of its own, which becomes the
        // chat's current one. The fixture logs 2 requests for the Jupiter turn and 3 for each Saturn turn.
        _ = try runCLI(["chat", "page", "new", "--title", "Another topic"], extraEnvironment: environment)
        try send("Name the largest moon of Saturn.")
        // The transcript renders only the replies near the viewport, so the earlier turns' counters,
        // scrolled away above, may be gone from the tree; `reveal` scrolls back to each below.
        try waitUntil(timeout: .seconds(15), "The new page's turn shows its own counter.") {
            counters().filter { ![firstCounterID, secondCounterID].contains($0.id ?? "") }.count == 1
        }
        // The chat keeps its newest reply in view, so scroll until the counter sits between the
        // chat's top and its composer.
        func reveal(_ counterID: String) throws -> AccessibleElement {
            func visible() throws -> Bool {
                guard let counter = try query(counterID) else { return false }
                let top = try waitFor("chat-sidebar").top, composerTop = try waitFor("message-composer").top
                return counter.top >= top + 40 && counter.bottom <= composerTop - 20
            }
            for _ in 0..<20 {
                guard try !visible() else { break }
                let counter = try query(counterID)
                let below = counter.map { $0.bottom > ((try? waitFor("message-composer").top) ?? 0) - 20 } ?? false
                try scroll(over: waitFor("conversation-scroll-view"), clicks: below ? 2 : -2)
                Thread.sleep(forTimeInterval: 0.3)
            }
            try assert(try visible(), "The earlier turn's counter is in view: \(String(describing: try? query(counterID)))")
            return try waitFor(counterID)
        }
        try click(reveal(secondCounterID))
        _ = try waitFor("token-stats", timeout: .seconds(10))
        try assertText("token-stats-total", equals: "1,600")
        _ = try waitFor("token-stats-turn-\(marked[1].turnID)", timeout: .seconds(5))
        try assert(try query("token-stats-turn-\(marked[0].turnID)") == nil, "Token Stats lists no other turn of the chat.")
        // Its model calls are the turn's own requests in its page's session, not the current page's.
        _ = try waitFor("token-stats-total-calls", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The turn's model calls: \(accessibleLabelOrValue(of: try? query("token-stats-total-calls")))") {
            accessibleLabelOrValue(of: try self.query("token-stats-total-calls")) == "3 model calls · 3 main, 0 across 0 subagents"
        }
        try attach("The reply's counter opens Token Stats for that turn alone")
        try click(waitFor("close-token-stats-button"))
        try waitForAbsence("token-stats", timeout: .seconds(5))

        // The first turn shares the second's page session, so only its own 2 requests count, and
        // Raw Input and Show opened from its Token Stats read that turn too: its latest request is
        // its second, and the prompt that request sent is the Jupiter one.
        try click(reveal(firstCounterID))
        _ = try waitFor("token-stats-total-calls", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The first turn counts only its own requests: \(accessibleLabelOrValue(of: try? query("token-stats-total-calls")))") {
            accessibleLabelOrValue(of: try self.query("token-stats-total-calls")) == "2 model calls · 2 main, 0 across 0 subagents"
        }
        try waitUntil(timeout: .seconds(10), "The raw input opens once the map has loaded.") { try self.query("token-stats-raw-input-button")?.enabled == true }
        try click(waitFor("token-stats-raw-input-button"))
        try click(waitFor("raw-input-scope-request", timeout: .seconds(10)))
        try assertText("raw-input-request-number", equals: "Request 2 of 2")
        // The system prompt and the Bash tool definition lead the request; the turn's injected
        // reminder follows, then its prompt. Show reads each as this turn sent it.
        func textLines(containing text: String) -> [AccessibleElement] {
            ((try? queryAll("raw-input-text-line-*", containing: text)) ?? []).filter { $0.label.contains(text) || $0.name.contains(text) || ($0.text ?? "").contains(text) }
        }
        func selectRow(_ id: String) throws {
            let list = try waitFor("raw-input-list", timeout: .seconds(10))
            for _ in 0..<30 {
                if let row = try query(id), row.top >= list.top, row.bottom <= list.bottom { break }
                let row = try query(id)
                try scroll(over: list, clicks: row.map { $0.top < list.top } == true ? -3 : 3)
                Thread.sleep(forTimeInterval: 0.2)
            }
            try click(waitFor(id, timeout: .seconds(5)) { $0.top >= list.top && $0.bottom <= list.bottom })
        }
        try selectRow("raw-input-request-row-2")
        try waitUntil(timeout: .seconds(10), "Show reads the reminder the first turn was sent.") { !textLines(containing: "Chat fixture reminder sent with the close_first turn.").isEmpty }
        try assert(textLines(containing: "sent with the notice turn").isEmpty, "Show reads no other turn's reminder.")
        try attach("Show reads the injected reminder this turn sent")
        try selectRow("raw-input-request-row-3")
        try waitUntil(timeout: .seconds(10), "Show reads the prompt the first turn sent.") { !textLines(containing: "Name the largest moon of Jupiter.").isEmpty }
        try assert(textLines(containing: "Name the largest moon of Saturn.").isEmpty, "Show reads no other turn's prompt.")
        try attach("Raw Input from a turn's Token Stats shows only that turn's requests")
        try click(waitFor("close-raw-input-button"))
        try click(waitFor("close-token-stats-button"))
        try waitForAbsence("token-stats", timeout: .seconds(5))

        // A fourth turn switches topic: its close-turn opens a new page the turn is filed on, but the
        // turn ran in the third turn's page session, so its Token Stats read its requests there.
        FileManager.default.createFile(atPath: executable + ".close-first-new-page", contents: Data())
        try send("Name the largest moon of Jupiter.")
        // The chat opens the turn's new page, so only that page's counter need be in view.
        try waitUntil(timeout: .seconds(15), "History marks the topic-switching turn's reply.") { ((try? markedReplies()) ?? []).count == 4 }
        let switched = try unwrap(try markedReplies().last)
        _ = try waitFor("message-token-usage-\(switched.id)", timeout: .seconds(15))
        let pages = try unwrap((try runCLI(["chat", "page", "list"], extraEnvironment: environment)["result"] as? [String: Any])?["pages"] as? [[String: Any]])
        let switchedPage = try unwrap(pages.first { ($0["title"] as? String) == "Jupiter moons" }, "The turn opened a new page.")
        try assert(switchedPage["providerSessionID"] == nil, "The new page has no session of its own until its next turn.")
        try click(reveal("message-token-usage-\(switched.id)"))
        _ = try waitFor("token-stats-total-calls", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The turn's model calls are read from the session it ran in: \(accessibleLabelOrValue(of: try? query("token-stats-total-calls")))") {
            accessibleLabelOrValue(of: try self.query("token-stats-total-calls")) == "2 model calls · 2 main, 0 across 0 subagents"
        }
        try showTokenStatsSection("wasters")
        _ = try waitFor("token-stats-waster-0", timeout: .seconds(10))
        try assert(try query("token-stats-map-unavailable") == nil, "The turn's map is not the empty request log.")
        try attach("A topic-switching turn's Token Stats list its wasters")
        try click(waitFor("close-token-stats-button"))
        try waitForAbsence("token-stats", timeout: .seconds(5))
    }
}

extension LinuxUIFixture {
    static let cases32: [String: LinuxUICase] = [
        "test_standalone_chat_reply_shows_turn_token_usage": { try $0.test_standalone_chat_reply_shows_turn_token_usage() },
        "test_task_reply_shows_turn_token_usage": { try $0.test_task_reply_shows_turn_token_usage() },
        "test_claude_items_show_call_token_usage": { try $0.test_claude_items_show_call_token_usage() },
        "test_codex_items_show_call_token_usage": { try $0.test_codex_items_show_call_token_usage() },
        "test_conversation_history_defers_earlier_images": { try $0.test_conversation_history_defers_earlier_images() },
        "test_headless_plugin_exposes_slash_commands": { try $0.test_headless_plugin_exposes_slash_commands() },
        "test_slash_commands_menu_lists_commands_and_items": { try $0.test_slash_commands_menu_lists_commands_and_items() },
        "test_plugin_sidebar_bottom_sections_and_agents_context": { try $0.test_plugin_sidebar_bottom_sections_and_agents_context() },
        "test_plugin_repository_chips_renders_from_atoms_like_native": { try $0.test_plugin_repository_chips_renders_from_atoms_like_native() },
        "test_debug_highlight_native_atoms_outlines_atoms": { try $0.test_debug_highlight_native_atoms_outlines_atoms() },
        "test_plugin_composer_renders_from_atoms_like_native": { try $0.test_plugin_composer_renders_from_atoms_like_native() },
        "test_plugin_skills_page_renders_from_atoms_like_native": { try $0.test_plugin_skills_page_renders_from_atoms_like_native() },
        "test_codex_stop_during_turn_launch_stops_before_agent_starts": { try $0.test_codex_stop_during_turn_launch_stops_before_agent_starts() },
        "test_claude_stop_during_turn_launch_interrupts_once_started": { try $0.test_claude_stop_during_turn_launch_interrupts_once_started() },
        "test_codex_steer_during_turn_launch_reaches_started_turn": { try $0.test_codex_steer_during_turn_launch_reaches_started_turn() },
        "test_codex_stop_reaches_message_waiting_behind_stopping_turn": { try $0.test_codex_stop_reaches_message_waiting_behind_stopping_turn() },
        "test_claude_steer_during_turn_launch_reaches_started_turn": { try $0.test_claude_steer_during_turn_launch_reaches_started_turn() },
    ]
}
