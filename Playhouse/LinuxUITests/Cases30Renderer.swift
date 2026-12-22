import Foundation

// Linux ports of the renderer cases in PlayhouseUITests/PlayhouseUITests+Cases30.swift
// (test_plugin_renderer_commits_minimal_ops_and_runs_handlers, test_plugin_composite_props_and_new_atoms).
extension LinuxUIFixture {
    // case-contract: test_plugin_renderer_commits_minimal_ops_and_runs_handlers | The Plugins menu opens the Plugin Catalog, whose sidebar lists every atom (Stack, Text, Markdown, Icon, Image, Label, Button, Link, Spinner, Spacer, PillPicker, Card, Disclosure, Panel, Meter, Scroll, Divider, ChoiceBar, Toggle, TextField, Segmented, Menu, PressArea, Overlay, Editor, Popover, StepSlider, Modal, Page, SidePanel, ResizeHandle, DatePicker) and the Task Item, Agents Info, Token Stats, Skills Page, Repository Chips, Composer and Done Archive examples; each atom page renders its JavaScript page through the React renderer into native SwiftUI with no plugin error and lists the atom's props. Clicking a Button atom runs its JavaScript onPress handler, whose state change commits a single text op on that Text's string node, and clicking a Disclosure's title runs its onToggle handler, which collapses it (its children hide while staying in the tree: one commit updating only the Disclosure's props and the state readout) and expands it again, and clicking a ChoiceBar's option runs its onChange handler with that option's value, which selects it (one commit updating only the ChoiceBar's props and the readout), while clicking the option already selected commits nothing, and the Scroll page's scroll view shrinks to its four rows, then, once added rows pass its 120-point maxHeight, stays 120 points tall and scrolls to reach the last row. On the Skills page's controls' pages, clicking the Toggle runs its onToggle handler, which flips it (one commit updating only the Toggle's props and the readout), typing in the TextField runs onChange with the new text, Return in it runs onSubmit and an arrow key runs onArrow with its direction, choosing a Segmented segment runs onChange with its value, choosing a Menu item runs onMenu with that item's id, and the PressArea tells a click (onPress) from a press and hold (onLongPress). On the Overlay page, the badge drawn over the chip's top trailing corner leaves the chip its own size and runs its own onPress. `plugin render` runs a plugin headlessly through the same runtime and node tree: the first render is one commit, each event sent by testID runs its handler and commits only the ops for the nodes that changed (a toggled label is one text op on one node), an interval advanced with --advance updates only its own node, and every bundled catalog page renders without errors. An unknown atom, an unknown or mistyped prop, a missing required prop, an event the atom doesn't raise, a child the atom can't hold, a string outside a Text or Markdown, or a handler that throws is reported in errors with exit 1 (a mistyped or missing prop, decoded straight from the plugin's values, names its path and what is wrong, such as size: expected a number, found a string or options.0.label: missing), and an event for a missing testID, an event the atom has no handler for, or an unknown catalog page is refused as invalid_argument. Commits, the plugin's props and event values cross between JavaScript and Swift as JavaScript values with JSON.stringify's rules: props keep their types and nesting, NaN becomes null, a Date becomes its ISO string, undefined, function and inherited fields are left out of nested values, toJSON is called once per value (one that returns itself gives an empty object), an event value arrives as a string, and a circular prop or an op whose node id is out of range is reported in errors. The Button page also shows a link-style Button and a large one (taller than a regular Button), each running onPress, the Menu page's disabled Run Now item is shown but can't be chosen and its Edit… item shows its pencil icon before its title, and its text pull-down (Codex, with its chevron, as the composer's provider picker) opens its items and runs onMenu with the chosen id (Chosen: claude); its chevron follows the title, which, with no tint set, is drawn in the label color; the prominent Button's bezel (in the system accent, as the Catalog sets no tint), the on Toggle's track, the chosen Segmented segment and the chosen radio button draw in the accent color, while a bordered Button, the switched-off Toggle and a segment not chosen don't, and the Icon page draws the app logo asset in its own colors (original) in a 50-point frame with its accessibility label, and its gallery shows every Playhouse icon once, in order and labelled with its SF Symbol name, each at that symbol's frame and ink box (archivebox at 15 points takes an 18 by 16 frame and draws 15 by 14 points of ink, an outline in the text color rather than a filled silhouette) and drawn by a glyph the app bundles for Linux, whose shapes paint only in GTK's symbolic foreground, among them the built-in plugins' plusminus, arrow.triangle.pull and gauge.with.dots.needle.33percent, and an SF Symbol outside that set (textformat.123) reaches the Icon atom by its name, which macOS draws and Linux draws as the puzzlepiece.extension glyph at that symbol's frame rather than nothing; a mistyped original or Menu item disabled is reported with its path. The Scroll page's lazy paged list raises onEndReached each time its end scrolls into view: it starts at 1 pages loaded, and scrolling to its end appends a page and then, scrolled to the new end, another (2, then 3 pages loaded); in `plugin render` each onEndReached is one commit that adds the page's rows and changes the readout. The TextField page's plain field (style plain) draws no border on its rounded Stack, so it is shorter than the rounded field, and typing in it runs its onChange. On the Editor page, Return in the editor runs onSubmit with the typed text (Last: submit hi) and Command-Return runs onSteerSubmit (Last: steer), and on the PillPicker page choosing the PR option runs onChange with its value (Selected: pr).
    func test_plugin_renderer_commits_minimal_ops_and_runs_handlers() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try click(waitFor("plugins-menu"))
        try click(waitFor("open-plugin-catalog"))
        _ = try waitFor("plugin-catalog-atom-Stack", timeout: .seconds(15))
        for example in ["task-item", "agents-info", "token-stats", "skills-page", "repository-chips", "composer", "done-archive"] {
            try assert(try query("plugin-catalog-\(example)") != nil, "The sidebar lists the \(example) example.")
        }

        let rendered = try cli(["plugin", "render", "--page", "Stack"])
        let atoms = try unwrap(rendered["atoms"] as? [String], "the catalog's atoms")
        try assert(atoms == ["Stack", "Text", "Markdown", "Icon", "Image", "Label", "Button", "Link", "Spinner", "Spacer", "PillPicker", "Card", "Disclosure", "Panel", "Meter",
                             "Scroll", "Divider", "ChoiceBar", "Toggle", "TextField", "Segmented", "Menu", "PressArea", "Overlay", "Editor", "Popover", "StepSlider",
                             "Modal", "Page", "SidePanel", "ResizeHandle", "DatePicker"], "The catalog lists every atom: \(atoms)")
        try r30AssertPluginValuesCrossWithJSONRules()
        let readyIDs = ["plugin-catalog-title", "plugin-catalog-surface", "plugin-last-commit"]
        let pageIDs = readyIDs + ["plugin-error", "plugin-node-error", "plugin-catalog-props"]
        for atom in atoms {
            try click(r30SidebarRow("plugin-catalog-atom-\(atom)"))
            var page: [String: AccessibleElement] = [:]
            try waitUntil(timeout: .seconds(10), "The Catalog shows the \(atom) page and its initial commit.") {
                let previous = page
                page = try self.queryEach(pageIDs)
                return self.pluginText(page["plugin-catalog-title"]) == atom && readyIDs.allSatisfy { id in
                    guard let element = page[id] else { return false }
                    return element.width > 0 && element.height > 0 && element.settled(since: previous[id])
                }
            }
            let commit = pluginText(page["plugin-last-commit"])
            try assert(commit.hasPrefix("Commit 1: initial render"), commit)
            try assert(page["plugin-error"] == nil, "The \(atom) page renders without a plugin error.")
            try assert(page["plugin-node-error"] == nil, "Every node on the \(atom) page has a registered atom.")
            try assert(!pluginText(page["plugin-catalog-props"]).isEmpty, "The \(atom) page lists its props.")
            try attach("Plugin Catalog — \(atom)")
        }

        // Linux only: the rich label opens links itself (GTK's `<a>` links abort the accessibility
        // cache), so a click on the Markdown page's link must reach `Platform.services.open`.
        try click(r30SidebarRow("plugin-catalog-atom-Markdown"))
        try r30ShowInCatalog("markdown-skill")
        try r30ClickLink(in: "markdown-skill", named: "Markdown atom link drawn in the link color")
        try waitUntil(timeout: .seconds(10), "Clicking the Markdown atom's link opens it.") {
            try self.diagnosticEvents().contains { $0["event"] as? String == "rich_text.link.opened" && $0["url"] as? String == "https://github.com" }
        }

        try click(r30SidebarRow("plugin-catalog-atom-Text"))
        _ = try waitFor("text-title") { self.pluginText($0) == "Title: 13 semibold, tracking 0.35" }

        try click(r30SidebarRow("plugin-catalog-atom-Button"))
        _ = try waitFor("button-press-count") { self.pluginText($0) == "Pressed 0 times" }
        try click(waitFor("button-plain"))
        _ = try waitFor("button-press-count") { self.pluginText($0) == "Pressed 1 times" }
        _ = try waitFor("plugin-last-commit") { self.pluginText($0).hasPrefix("Commit 2: text → node ") }
        try attach("Button atom after one press")
        try click(waitFor("button-disabled"))
        try assert(try staysFalse(for: 2) { self.pluginText(try self.query("button-press-count")) != "Pressed 1 times" },
                   "A disabled Button doesn't call its handler.")
        try assert(pluginText(try query("plugin-last-commit")).hasPrefix("Commit 2: "), "No commit followed the disabled tap.")
        let linkStyled = try waitFor("button-link")
        let large = try waitFor("button-large")
        try assert(large.height > (try waitFor("button-automatic")).height, "A large Button is taller than a regular one.")
        // The prominent bezel takes the window's accent color; a bordered one stays gray.
        let prominentShare = try accentShare(of: waitFor("button-prominent"))
        try assert(prominentShare > 0.4, "The prominent Button's bezel is the accent color (\(prominentShare)).")
        let prominentBlue = try accentMean(of: waitFor("button-prominent"))?.2 ?? 0
        try assert(prominentBlue >= 235, "With no tint, the Catalog draws it in the system accent (blue \(prominentBlue)).")
        let borderedShare = try accentShare(of: waitFor("button-bordered"))
        try assert(borderedShare < 0.05, "A bordered Button's bezel isn't tinted (\(borderedShare)).")
        try hover(large)
        try attach("Button atom hovered bordered control")
        try click(linkStyled)
        _ = try waitFor("button-press-count") { self.pluginText($0) == "Pressed 2 times" }
        try click(large)
        _ = try waitFor("button-press-count") { self.pluginText($0) == "Pressed 3 times" }
        try attach("Button atom link style and large control size")

        try click(r30SidebarRow("plugin-catalog-atom-Icon"))
        let logo = try waitFor("icon-asset-original")
        // The logo keeps its aspect ratio inside its 50-point frame, the board header's size.
        try assert(abs(max(logo.width, logo.height) - 50) <= 1, "The logo fills a 50-point frame: \(logo.bounds)")
        // GTK forbids the identified wrapper a name, so the image inside it carries the label.
        let labelled = try queryInside("icon-asset-original").first { $0.name == "Playhouse logo" }
        try assert(labelled.map { $0.bounds == logo.bounds } == true, "The logo has its accessibility label.")
        // The logo's own teal, purple and orange, which a template (single-tint) image can't show.
        try attach("Icon atom with an original-color asset logo", elementID: "icon-asset-original")
        // GTK rasterizes the 50-point logo on a slightly different pixel grid, so each color is
        // looked for within 2 pixels of where macOS samples it.
        let spots: [([Double], [Int], Int)] = [([0.20, 0.44], [0, 153, 187], 30), ([0.78, 0.44], [103, 60, 237], 30),
                                               ([0.50, 0.64], [248, 157, 33], 30), ([0.20, 0.80], [0, 153, 187], 30),
                                               ([0.78, 0.82], [103, 60, 237], 30)]
        for (spot, expected, accuracy) in spots {
            let around = (-2...2).flatMap { dx in (-2...2).map { dy in [spot[0] + Double(dx) / 50, spot[1] + Double(dy) / 50] } }
            let nearest = try r30Pixels("Icon atom with an original-color asset logo", around).map { r30ColorDistance($0, expected) }.min() ?? .max
            try assert(nearest <= accuracy, "The logo keeps its own color \(expected) near \(spot): off by \(nearest)")
        }
        try attach("Icon atom with an original-color asset")
        // The gallery shows every PHIcon once, each labelled with its SF Symbol name, at the symbol's frame,
        // drawn by the glyph the app bundles for it: an icon without a glyph has no element, and one whose
        // glyph GTK can't draw leaves its frame blank, which the ink check below catches.
        let galleryElement = try waitFor("icon-gallery")
        let galleryIcons = try queryInside("icon-gallery").filter { $0.name != "Icon gallery" && !$0.name.isEmpty && $0.width > 0 }
        let galleryNames = Set(galleryIcons.map(\.name))
        try assert(galleryIcons.count == 103 && galleryNames.count == 103,
                   "The gallery shows each of PHIcon's 103 icons once: \(galleryIcons.count) icons, \(galleryNames.count) names")
        for name in ["archivebox", "tray", "bubble.left.and.bubble.right", "arrow.up", "arrow.triangle.branch", "sparkle", "lightbulb.max", "person.2", "pause"] {
            try assert(galleryNames.contains(name), "The gallery labels the \(name) icon with its name.")
        }
        let archivebox = try unwrap(galleryIcons.first { $0.name == "archivebox" }, "the archivebox icon")
        try attach("Icon gallery with every Playhouse icon", elementID: "icon-gallery")
        // The ink both platforms draw at the SF Symbol's size, as macOS measures it (the frame itself is checked by the CLI).
        let ink = try r30InkSize("Icon gallery with every Playhouse icon", of: archivebox, in: galleryElement)
        try assert(abs(ink[0] - 15) <= 1.5 && abs(ink[1] - 14) <= 1.5, "archivebox at 15 points draws 15 by 14 points of ink: \(ink)")
        // GTK 4.24 fills a glyph shape that names no symbolic paint in black (Resources/LinuxIcons/README.md).
        try assert(ink[2] < 0.6, "archivebox draws its outline in the text color, not a filled silhouette: \(ink[2]) of its ink box is inked.")
        let blank = try r30BlankIcons("Icon gallery with every Playhouse icon", in: galleryElement, icons: galleryIcons)
        try assert(blank.isEmpty, "Every gallery icon draws its glyph; blank: \(blank)")
        for name in ["plusminus", "arrow.triangle.pull", "gauge.with.dots.needle.33percent"] {
            try assert(galleryNames.contains(name), "The gallery shows the built-in plugins' \(name) icon.")
        }
        // A plugin's SF Symbol outside the Playhouse set draws the puzzlepiece.extension glyph in its
        // place, at that symbol's frame (21 by 16 points at 15 points), rather than nothing.
        let substituteExample = try waitFor("icon-substitute-example")
        let substitute = try unwrap(try queryInside("icon-substitute-example").first { $0.name == "textformat.123" && $0.width > 0 }, "the substituted icon")
        try assert(abs(substitute.width - 21) <= 1 && abs(substitute.height - 16) <= 1,
                   "textformat.123 takes the stand-in puzzlepiece.extension's frame: \(substitute.bounds)")
        try attach("Icon outside the Playhouse set", elementID: "icon-substitute-example")
        let substituteInk = try r30InkSize("Icon outside the Playhouse set", of: substitute, in: substituteExample)
        try assert(abs(substituteInk[0] - 18) <= 2 && abs(substituteInk[1] - 14) <= 2,
                   "The stand-in draws puzzlepiece.extension's 18 by 14 points of ink: \(substituteInk)")

        try click(r30SidebarRow("plugin-catalog-atom-Disclosure"))
        let disclosureToggle = try waitFor("disclosure-toggle") { $0.value == "Expanded" }
        try assert(try query("disclosure-first") != nil, "An expanded Disclosure shows its children.")
        try click(disclosureToggle)
        try waitForAbsence("disclosure-first", timeout: .seconds(5))
        _ = try waitFor("disclosure-toggle") { $0.value == "Collapsed" }
        _ = try waitFor("disclosure-state") { self.pluginText($0) == "Collapsed" }
        _ = try waitFor("plugin-last-commit") { self.pluginText($0).hasPrefix("Commit 2: update, text → nodes ") }
        try attach("Disclosure atom collapsed")
        try click(waitFor("disclosure-toggle"))
        _ = try waitFor("disclosure-first", timeout: .seconds(5))
        _ = try waitFor("disclosure-toggle") { $0.value == "Expanded" }

        try click(r30SidebarRow("plugin-catalog-atom-ChoiceBar"))
        _ = try waitFor("choice-overview") { $0.selected }
        let wastersChoice = try waitFor("choice-wasters") { !$0.selected }
        try click(wastersChoice)
        _ = try waitFor("choice-selected") { self.pluginText($0) == "Selected: wasters" }
        _ = try waitFor("choice-wasters") { $0.selected }
        _ = try waitFor("choice-overview") { !$0.selected }
        _ = try waitFor("plugin-last-commit") { self.pluginText($0).hasPrefix("Commit 2: update, text → nodes ") }
        try attach("ChoiceBar atom after choosing Wasters")
        try click(waitFor("choice-wasters"))
        try assert(try staysFalse(for: 2) { !self.pluginText(try self.query("plugin-last-commit")).hasPrefix("Commit 2: ") },
                   "Clicking the selected option commits nothing.")

        try click(r30SidebarRow("plugin-catalog-atom-Scroll"))
        _ = try waitFor("scroll-row-4")
        try assert(try waitFor("scroll-demo").height < 119, "Four rows fit, so the Scroll shrinks to them.")
        try click(waitFor("scroll-add"))
        _ = try waitFor("scroll-count") { self.pluginText($0) == "8 rows" }
        _ = try waitFor("scroll-row-8")
        let scroll = try waitFor("scroll-demo") { abs($0.height - 120) <= 1 }
        try assert(try waitFor("scroll-row-8").bottom > scroll.bottom + 1, "The last row starts below the Scroll's visible area.")
        for _ in 0..<10 {
            guard try waitFor("scroll-row-8").bottom > scroll.bottom + 1 else { break }
            try self.scroll(over: scroll, clicks: 1)
            Thread.sleep(forTimeInterval: 0.2)
        }
        try assert(try waitFor("scroll-row-8").bottom <= scroll.bottom + 1, "Scrolling inside the Scroll brings its last row into view.")
        try attach("Scroll atom capped at 120 points and scrolled to its last row")
        // A lazy Scroll raises onEndReached each time its end scrolls into view.
        let paged = try waitFor("scroll-paged")
        try assert(pluginText(try waitFor("scroll-pages")) == "1 pages loaded", "The paged list's end starts out of view.")
        for expected in ["2 pages loaded", "3 pages loaded"] {
            for _ in 0..<40 {
                guard pluginText(try query("scroll-pages")) != expected else { break }
                try self.scroll(over: paged, clicks: 3)
                Thread.sleep(forTimeInterval: 0.1)
            }
            _ = try waitFor("scroll-pages", timeout: .seconds(5)) { self.pluginText($0) == expected }
        }
        // The list is lazy, so the third page's last row is built only once it scrolls near.
        for _ in 0..<20 {
            guard try query("scroll-paged-row-60") == nil else { break }
            try self.scroll(over: paged, clicks: 3)
            Thread.sleep(forTimeInterval: 0.1)
        }
        try assert(try query("scroll-paged-row-60") != nil, "The third page's rows are in the list.")
        try attach("Lazy Scroll appended two pages as its end scrolled into view")

        // The Skills page's controls.
        try click(r30SidebarRow("plugin-catalog-atom-Toggle"))
        let toggle = try waitFor("toggle-demo")
        try assert(isOn(toggle), "The Toggle page's switch starts on.")
        let onShare = try accentShare(of: toggle)
        try assert(onShare > 0.25, "An on switch's track is the accent color (\(onShare)).")
        try click(toggle)
        _ = try waitFor("toggle-demo") { !self.isOn($0) }
        try waitUntil(timeout: .seconds(5), "An off switch's track is gray.") { try self.accentShare(of: self.waitFor("toggle-demo")) < 0.05 }
        _ = try waitFor("toggle-state") { self.pluginText($0) == "Off" }
        _ = try waitFor("plugin-last-commit") { self.pluginText($0).hasPrefix("Commit 2: update, text → nodes ") }
        try attach("Toggle atom switched off")

        try click(r30SidebarRow("plugin-catalog-atom-TextField"))
        let field = try waitFor("text-field-demo")
        try click(field)
        try type("release")
        _ = try waitFor("text-field-value") { self.pluginText($0) == "Text: release" }
        let plainField = try waitFor("text-field-plain")
        try assert(plainField.height < field.height - 1, "The plain field draws no border, so it is shorter than the rounded one.")
        let plainBox = try waitFor("text-field-plain-box")
        try assert(plainBox.left <= plainField.left && plainBox.top <= plainField.top
                   && plainField.right <= plainBox.right && plainField.bottom <= plainBox.bottom,
                   "The plain field sits inside its rounded Stack.")
        try click(plainField)
        try type("quiet")
        _ = try waitFor("text-field-plain-value") { self.pluginText($0) == "Plain: quiet" }
        try click(field)
        try keys("Down")
        _ = try waitFor("text-field-key") { self.pluginText($0) == "Key: down" }
        try keys("Up")
        _ = try waitFor("text-field-key") { self.pluginText($0) == "Key: up" }
        try keys("Return")
        _ = try waitFor("text-field-key") { self.pluginText($0) == "Key: return" }
        try assert(r30FieldText(try waitFor("text-field-demo")) == "release", "The handled keys leave the text alone.")
        try attach("TextField atom after typing")
        try attach("Plain TextField atom inside its rounded Stack", elementID: "text-field-plain-box")
        try click(waitFor("text-field-clear"))
        _ = try waitFor("text-field-value") { self.pluginText($0) == "Text: " }
        _ = try waitFor("text-field-demo") { self.r30FieldText($0) == "" }

        try click(r30SidebarRow("plugin-catalog-atom-Segmented"))
        _ = try waitFor("segmented-demo")
        try click(r30Segment("Global", in: "segmented-demo"))
        _ = try waitFor("segmented-selected") { self.pluginText($0) == "Selected: global" }
        try waitUntil(timeout: .seconds(5), "The Global segment is selected.") { self.r30SegmentOn(try self.r30Segment("Global", in: "segmented-demo")) }
        try waitUntil(timeout: .seconds(5), "The chosen segment is the accent color.") {
            try self.accentShare(of: self.r30Segment("Global", in: "segmented-demo")) > 0.4
        }
        let repoShare = try accentShare(of: r30Segment("Repo", in: "segmented-demo"))
        try assert(repoShare < 0.05, "A segment not chosen isn't tinted (\(repoShare)).")
        // The page's radio buttons show the same choice.
        try waitUntil(timeout: .seconds(5), "The chosen radio button is the accent color.") {
            try self.accentShare(of: self.r30Segment("Global", in: "segmented-radio")) > 0.05
        }
        try attach("Segmented atom on Global")

        try click(r30SidebarRow("plugin-catalog-atom-Menu"))
        try click(waitFor("menu-demo"))
        let delete = try waitFor("menu-delete", timeout: .seconds(5))
        try assert(try query("menu-reveal")?.label.contains("Reveal in Finder") == true, "The Menu shows Reveal in Finder.")
        let disabledItem = try waitFor("menu-disabled")
        try assert(!disabledItem.enabled, "A disabled Menu item can't be chosen.")
        try attach("Menu atom open with its groups")
        // The Edit… row draws its pencil from the bundled glyphs, as an image before its title.
        let editRow = try waitFor("menu-edit")
        let pencil = try unwrap(try queryInside("menu-edit", role: "image").first { $0.width > 0 }, "the Edit… row's icon")
        let title = try unwrap(try queryInside("menu-edit", role: "label").first { $0.label.contains("Edit") && $0.width > 0 }, "the Edit… row's title")
        try assert(pencil.right <= title.left && pencil.height >= 10, "The pencil leads the title: \(pencil.bounds), \(title.bounds)")
        try attach("Menu Edit row with its pencil icon", elementID: "menu-edit")
        try assert(try r30BlankIcons("Menu Edit row with its pencil icon", in: editRow, icons: [pencil]).isEmpty, "The pencil draws its glyph.")
        try click(delete)
        _ = try waitFor("menu-chosen") { self.pluginText($0) == "Chosen: delete" }
        try moveMouseAway()
        // A text pull-down with its chevron, as the composer's provider picker.
        let textMenu = try waitFor("menu-text")
        let titleInk = try pixels(of: textMenu, at: (1...19).map { (Double($0) / 20, 0.5) })
        try assert(titleInk.contains { max($0.0, $0.1, $0.2) < 120 }, "The text pull-down draws its title.")
        try assert(try trailingInk(of: textMenu) > 1, "A chevron follows the title.")
        let textMenuShare = try accentShare(of: textMenu)
        try assert(textMenuShare < 0.05, "With no tint, the pull-down draws its title in the label color (\(textMenuShare)).")
        try click(textMenu)
        try click(waitFor("menu-text-claude", timeout: .seconds(5)))
        _ = try waitFor("menu-chosen") { self.pluginText($0) == "Chosen: claude" }
        try moveMouseAway()
        try attach("Menu atom text pull-down after choosing Claude")

        try click(r30SidebarRow("plugin-catalog-atom-Editor"))
        let editorInput = try waitFor("editor-input")
        try click(editorInput)
        try type("hi")
        _ = try waitFor("editor-text") { self.pluginText($0) == "Text: hi" }
        try keys("Return")
        _ = try waitFor("editor-last") { self.pluginText($0) == "Last: submit hi" }
        try keys("ctrl+Return")
        _ = try waitFor("editor-last") { self.pluginText($0) == "Last: steer" }
        try attach("Editor atom after Return and Command-Return")

        try click(r30SidebarRow("plugin-catalog-atom-PillPicker"))
        let pill = try waitFor("pill-picker") { $0.value == "autopilot" }
        try click(pill)
        // waitFor returns an element only once two reads in a row agree on its frame.
        let prOption = try waitFor("pill-option-pr", timeout: .seconds(5)) { $0.enabled }
        try assert(try query("pill-option-merge") != nil, "Clicking the PillPicker opens every option.")
        try attach("PillPicker atom open with every option", elementID: "plugin-catalog-surface")
        try click(prOption)
        _ = try waitFor("pill-selected") { self.pluginText($0) == "Selected: pr" }
        _ = try waitFor("pill-picker") { $0.value == "pr" }
        try waitForAbsence("pill-option-merge", timeout: .seconds(5))
        try attach("PillPicker atom folded back on PR", elementID: "plugin-catalog-surface")

        try click(r30SidebarRow("plugin-catalog-atom-PressArea"))
        let area = try waitFor("press-area-demo")
        try click(area)
        _ = try waitFor("press-area-count") { self.pluginText($0) == "Clicked 1 · held 0" }
        try press(area, duration: 1.0)
        _ = try waitFor("press-area-count") { self.pluginText($0) == "Clicked 1 · held 1" }
        try attach("PressArea atom after a click and a press and hold")

        try click(r30SidebarRow("plugin-catalog-atom-Overlay"))
        let overlaid = try waitFor("overlay-base")
        let overlayBadge = try waitFor("overlay-badge")
        try assert(abs((try waitFor("overlay-count")).top - (overlaid.bottom + 12)) <= 2, "The badge drawn over the chip leaves it its own size.")
        try assert(abs(overlayBadge.width - 20) <= 1, "The badge is 20 points wide: \(overlayBadge.bounds)")
        try assert(abs(overlayBadge.midX - (overlaid.right + 6 - 10)) <= 2, "The badge sits on the chip's trailing edge, moved 6 points out.")
        try assert(abs(overlayBadge.midY - (overlaid.top - 6 + 10)) <= 2, "The badge sits on the chip's top edge, moved 6 points up.")
        try click(overlayBadge)
        _ = try waitFor("overlay-count") { self.pluginText($0) == "Pressed the badge 1 times" }
        try attach("Overlay atom- a badge on a chip's top trailing corner")
    }

    // case-contract: test_plugin_composite_props_and_new_atoms | The atoms the native composites are built from cover their layout, styling and the two controls composition can't make. On the Plugin Catalog's Stack page, a Stack with axis z layers its children (a badge at the top trailing corner of the base it is drawn over), a Stack with material regular, a 12-point clip and an 8-point shadow draws its translucent surface, a row with an onHover handler reports the pointer entering it (its label turns hovering, and leaving turns it back to idle), and a stretched row capped by maxWidth 160 is 160 points wide and keeps its frameAlign trailing, paddingTop 6 and paddingLeading 12. The Text page's selectable text keeps selectable. The TextField page's secure field hides what is typed while onChange still reports it (Secret length), Escape in it runs onEscape (Key: escape), its multiline monospaced field keeps multiline, size and design, and each Focus the note press raises focusRequest, which moves the keyboard into the note. The Segmented page also shows the same choice as a pop-up menu (style menu) and radio buttons (style radio), each running onChange with the chosen value. The new ResizeHandle page's 9-point invisible handle along a pane's right edge raises onDrag with the drag's translation, which widens the pane (Width: 240 after 40 points, clamped at 320), and onDragEnd once the drag ends (Drags ended: 1); the DatePicker page shows a date and time field, a date field and a time field for the same value, and editing a field runs onChange with the new date in seconds since 1970. `plugin render` reports these props and events, each event one commit; a ResizeHandle given an onPress handler, a Stack given an onPress handler, a DatePicker without a date or with a mistyped one, a mistyped Segmented style or a mistyped Stack shadow is reported in errors.
    func test_plugin_composite_props_and_new_atoms() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try click(waitFor("plugins-menu"))
        try click(waitFor("open-plugin-catalog"))
        func open(_ atom: String) throws {
            try click(r30SidebarRow("plugin-catalog-atom-\(atom)"))
            _ = try waitFor("plugin-catalog-title") { self.pluginText($0) == atom }
            try assert(try query("plugin-error") == nil, "The \(atom) page renders without errors.")
        }

        // Stack: layers, a translucent clipped shadowed surface, hover and the new frame props.
        try open("Stack")
        let layers = try waitFor("stack-layers")
        try assert(abs((try waitFor("stack-layers-base")).width - 120) <= 1, "The base keeps its own 120-point size under the badge.")
        try assert(try query("stack-layers-badge") == nil, "The decorative badge is hidden from accessibility.")
        _ = try waitFor("stack-material")
        try r30ShowInCatalog("stack-layers")
        try attach("Stack atom- layers in the catalog")
        try attach("Stack atom- layers with a top trailing badge", elementID: layers.id)
        try r30ShowInCatalog("stack-material")
        let material = try waitFor("stack-material")
        let viewport = try waitFor("plugin-catalog-scroll")
        try attach("Stack shadow in the Catalog viewport", elementID: viewport.id)
        let y = Double(material.midY - viewport.top) / Double(viewport.height)
        let shadowCoordinates = [2, 24].map { offset in
            [Double(material.right + offset - viewport.left) / Double(viewport.width), y]
        }
        let shadowColors = try catalogPixels("Stack shadow in the Catalog viewport", shadowCoordinates)
        try assert(shadowColors[0].reduce(0, +) < shadowColors[1].reduce(0, +),
                   "The Stack shadow darkens the background outside the material bounds.")
        try attach("Stack atom- translucent surface in the catalog")
        try attach("Stack atom- material, clip and shadow", elementID: "stack-material")

        try r30ShowInCatalog("stack-hover")
        let sidebarStack = try r30SidebarRow("plugin-catalog-atom-Stack")
        try hover(sidebarStack)
        // The row's rendered text, which GTK keeps on the row's own Text, and its label.
        var lastShown = ""
        func shows(_ words: String, label: String) throws -> Bool {
            let text = pluginText(try query("stack-hover-text")), name = try query("stack-hover")?.name
            lastShown = "text \(text), label \(name ?? "nil")"
            return text == words && name == label
        }
        try waitUntil(timeout: .seconds(5), "The row starts idle.") { try shows("Hover this row", label: "idle") }
        try hover(waitFor("stack-hover"))
        try waitUntil(timeout: .seconds(5), "Entering the row runs its onHover handler.") { try shows("Pointer over the row", label: "hovering") }
        try attach("Stack atom- hovered row in the catalog")
        try attach("Stack atom- a hovered row", elementID: "stack-hover")
        try hover(sidebarStack)
        do {
            try waitUntil(timeout: .seconds(5), "Leaving the row turns it back to idle.") { try shows("Hover this row", label: "idle") }
        } catch {
            throw LinuxUITestFailure(message: "Leaving the row turns it back to idle; last shown: \(lastShown)")
        }
        try assert(abs((try waitFor("stack-edges")).width - 160) <= 1, "maxWidth caps the stretched row at 160 points.")

        // Text: selectable.
        try open("Text")
        _ = try waitFor("text-selectable")
        try r30ShowInCatalog("text-selectable")
        try setClipboard("")
        try click(waitFor("text-selectable"), atX: 0.07, y: 0.5, repeat: 2)
        try keys("ctrl+c")
        try waitUntil(timeout: .seconds(5), "Copy places the selected text on the clipboard.") {
            (try self.clipboard).trimmingCharacters(in: .whitespacesAndNewlines) == "selectable"
        }
        try attach("Text atom- selected text in the catalog")

        // TextField: secure, Escape, multiline, focus requests.
        try open("TextField")
        let secure = try waitFor("text-field-secure")
        try click(secure)
        try type("hunter2")
        _ = try waitFor("text-field-secure-length") { self.pluginText($0) == "Secret length: 7" }
        try assert(r30FieldText(try waitFor("text-field-secure")) != "hunter2", "The secure field hides what is typed.")
        try keys("Escape")
        _ = try waitFor("text-field-key") { self.pluginText($0) == "Key: escape" }
        try r30ShowInCatalog("text-field-multiline")
        let focusNote = try waitFor("text-field-focus")
        let singleLineNote = try waitFor("text-field-multiline")
        let singleLineHeight = singleLineNote.height
        let singleLineSpacing = focusNote.midY - singleLineNote.midY
        let wrappedNote = "A long note that wraps across several lines in the narrow field."
        try click(focusNote)
        let noteID = "text-field-multiline"
        var notePath = singleLineNote.accessibilityPath
        func waitForNoteFocus() throws {
            try waitUntil(timeout: .seconds(30), "The focus request reaches the multiline field.") {
                if let path = notePath, try self.isFocused(noteID, atPath: path) { return true }
                notePath = try self.query(noteID)?.accessibilityPath
                guard let path = notePath else { return false }
                return try self.isFocused(noteID, atPath: path)
            }
        }
        try waitForNoteFocus()
        try type(wrappedNote)
        _ = try waitFor("text-field-multiline") { self.r30FieldText($0) == wrappedNote }
        try assert(try waitFor("text-field-multiline").height > singleLineHeight, "The control expands to hold the wrapped lines.")
        try waitUntil(timeout: .seconds(5), "The following button moves down as the field grows.") {
            let note = try self.waitFor("text-field-multiline")
            return try self.waitFor("text-field-focus").midY - note.midY > singleLineSpacing
        }
        try attach("TextField atom- secure field and wrapped note")
        try click(waitFor("text-field-secure"))
        try click(waitFor("text-field-focus"))
        try waitForNoteFocus()
        try keys("ctrl+a")
        try type("focused again")
        _ = try waitFor("text-field-multiline") { self.r30FieldText($0) == "focused again" }

        // Segmented: the same choice as a pop-up menu and radio buttons.
        try open("Segmented")
        try click(waitFor("segmented-menu"))
        try click(r30PopupItem("Global", in: "segmented-menu"))
        _ = try waitFor("segmented-selected") { self.pluginText($0) == "Selected: global" }
        // The pointer leaves the spot where the closed popover was: the test display's synthetic
        // pointer never crosses back into the window from it, and GTK took the next press for that.
        try moveMouseAway()
        try click(r30Segment("Built-in", in: "segmented-radio"))
        _ = try waitFor("segmented-selected") { self.pluginText($0) == "Selected: builtin" }
        try attach("Segmented atom- segmented, menu and radio styles")

        // ResizeHandle: dragging the pane's right edge.
        try open("ResizeHandle")
        let handle = try waitFor("resize-handle-demo")
        let pane = try waitFor("resize-handle-pane")
        try assert(abs(pane.width - 200) <= 1, "The pane starts 200 points wide: \(pane.bounds)")
        try assert(abs(handle.width - 9) <= 1, "The handle is a 9-point grab strip: \(handle.bounds)")
        try assert(abs(handle.midX - pane.right) <= 2, "The handle sits on the pane's right edge.")
        try assert(pluginText(try waitFor("resize-handle-width")) == "Width: 200", "The readout starts at 200.")
        try drag(from: (handle.midX, handle.midY), to: (handle.midX + 40, handle.midY), press: 0.2, hold: 0.2)
        _ = try waitFor("resize-handle-pane") { abs($0.width - 240) <= 3 }
        _ = try waitFor("resize-handle-ended") { self.pluginText($0) == "Drags ended: 1" }
        try attach("ResizeHandle atom- a pane widened by its edge")
        let widened = try waitFor("resize-handle-demo")
        try drag(from: (widened.midX, widened.midY), to: (widened.midX + 132, widened.midY), press: 0.2, hold: 0.2)
        _ = try waitFor("resize-handle-pane") { abs($0.width - 320) <= 2 }
        _ = try waitFor("resize-handle-ended") { self.pluginText($0) == "Drags ended: 2" }
        try attach("ResizeHandle atom- pane at its maximum width")

        // DatePicker: one value in three fields; editing a field runs onChange. GTK has no
        // stepper date picker, so each field is a text field holding the value as text; the
        // date and time portions of the combined field are edited by retyping them.
        try open("DatePicker")
        let picker = try waitFor("date-picker-demo")
        let dateBefore = r30FieldText(try waitFor("date-picker-date"))
        let timeBefore = r30FieldText(try waitFor("date-picker-time"))
        try assert(pluginText(try waitFor("date-picker-value")) == "Value: 1767261600", "The picker starts at its value.")
        let combined = r30FieldText(picker)
        try assert(combined == dateBefore + " " + timeBefore, "The three fields show the same value: \(combined), \(dateBefore), \(timeBefore)")
        let nextDay = try r30Shifted(dateBefore, format: "yyyy-MM-dd", by: .day)
        try replaceText(in: picker, with: nextDay + " " + timeBefore)
        _ = try waitFor("date-picker-value") { self.pluginText($0) != "Value: 1767261600" }
        _ = try waitFor("date-picker-date") { self.r30FieldText($0) == nextDay }
        let dateValue = pluginText(try waitFor("date-picker-value"))
        let nextMinute = try r30Shifted(timeBefore, format: "HH:mm", by: .minute)
        try replaceText(in: try waitFor("date-picker-demo"), with: nextDay + " " + nextMinute)
        _ = try waitFor("date-picker-value") { self.pluginText($0) != dateValue }
        _ = try waitFor("date-picker-time") { self.r30FieldText($0) == nextMinute }
        try attach("DatePicker atom- date and time, date and time fields")
    }

    // MARK: - Helpers

    /// The catalog sidebar row `id`, scrolled into the window's visible area, as the macOS `catalogSidebarRow`.
    private func r30SidebarRow(_ id: String) throws -> AccessibleElement {
        let viewport = try waitFor("plugin-catalog-scroll")
        for scrolls in 0..<24 {
            let row = try query(id)
            if let row, row.width > 0, row.height > 0, row.top >= viewport.top, row.bottom <= viewport.bottom {
                return try waitFor(id)
            }
            let x = row?.midX ?? (viewport.left - 90)
            let up = row.map { $0.top < viewport.top } ?? (scrolls >= 12)
            _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(x), String(viewport.midY), "click", "--repeat", "2", up ? "4" : "5"])
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw LinuxUITestFailure(message: "\(id) should be on screen after scrolling the catalog sidebar.")
    }

    /// Scrolls the catalog page until `id` is inside its scroll viewport.
    private func r30ShowInCatalog(_ id: String) throws {
        let scroll = try waitFor("plugin-catalog-scroll")
        for _ in 0..<12 {
            let target = try waitFor(id)
            if scroll.top + 4 <= target.top && target.bottom <= scroll.bottom - 4 { return }
            try self.scroll(over: scroll, clicks: target.midY > scroll.midY ? 1 : -1)
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw LinuxUITestFailure(message: "Catalog example \(id) is outside the scroll viewport.")
    }

    /// A text control's contents.
    private func r30FieldText(_ element: AccessibleElement) -> String {
        element.text ?? element.value ?? ""
    }

    /// The segment or radio button `title` of the control `container`, as the macOS `radioButtons[title]`:
    /// on GTK each is a toggle button identified by the control's ID and the option's value.
    private func r30Segment(_ title: String, in container: String) throws -> AccessibleElement {
        let value = title.lowercased().replacingOccurrences(of: "-", with: "")
        return try waitFor("\(container)-\(value)", timeout: .seconds(5)) { $0.label == title || $0.name == title }
    }

    private func r30SegmentOn(_ segment: AccessibleElement) -> Bool {
        segment.selected || segment.checked == true || segment.value == "1"
    }

    /// An item of the pop-up menu `menu` opened: GTK keeps the open popover inside the menu button.
    private func r30PopupItem(_ title: String, in menu: String) throws -> AccessibleElement {
        var found: AccessibleElement?
        try waitUntil(timeout: .seconds(5), "The open menu should offer \(title).") {
            found = try self.queryInside(menu).filter { $0.name == title && $0.width > 0 }.max { $0.width * $0.height < $1.width * $1.height }
            return found != nil
        }
        return try unwrap(found, title)
    }

    private func r30Shifted(_ text: String, format: String, by component: Calendar.Component) throws -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        formatter.timeZone = TimeZone(identifier: "UTC")
        let date = try unwrap(formatter.date(from: text), "a date in \(text)")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return formatter.string(from: try unwrap(calendar.date(byAdding: component, value: 1, to: date), "the shifted date"))
    }

    /// The icons whose frames in the capture of `container` hold no pixel that stands out from the
    /// background, as the macOS case checks with `inkSize`.
    private func r30BlankIcons(_ attachment: String, in container: AccessibleElement, icons: [AccessibleElement]) throws -> [String] {
        let frames = icons.map { [$0.name, "\($0.left - container.left)", "\($0.top - container.top)", "\($0.width)", "\($0.height)"] }
        let encoded = String(decoding: try JSONEncoder().encode(frames), as: UTF8.self)
        let path = artifacts.appendingPathComponent(attachment + ".png").path
        let finding = """
            import json, sys
            from PIL import Image
            with Image.open(sys.argv[1]) as image:
                image = image.convert('RGB')
                background = image.getpixel((0, 0))
                blank = []
                for name, x, y, w, h in json.loads(sys.argv[2]):
                    x, y, w, h = int(x), int(y), int(w), int(h)
                    inked = sum(1 for i in range(max(x, 0), min(x + w, image.width)) for j in range(max(y, 0), min(y + h, image.height))
                                if max(abs(a - b) for a, b in zip(image.getpixel((i, j)), background)) > 60)
                    if inked < 4:
                        blank.append(name)
                print(json.dumps(blank))
            """
        return try JSONDecoder().decode([String].self, from: command("/usr/bin/python3", ["-c", finding, path, encoded]))
    }

    /// The width and height of what `icon` draws in the capture of `container`, as macOS's `inkSize`.
    private func r30InkSize(_ attachment: String, of icon: AccessibleElement, in container: AccessibleElement) throws -> [Double] {
        let frame = [icon.left - container.left - 4, icon.top - container.top - 4, icon.width + 8, icon.height + 8]
        let path = artifacts.appendingPathComponent(attachment + ".png").path
        let measuring = """
            import json, sys
            from PIL import Image
            with Image.open(sys.argv[1]) as image:
                image = image.convert('RGB')
                background = image.getpixel((0, 0))
                x, y, w, h = json.loads(sys.argv[2])
                inked = [(i, j) for i in range(max(x, 0), min(x + w, image.width)) for j in range(max(y, 0), min(y + h, image.height))
                         if max(abs(a - b) for a, b in zip(image.getpixel((i, j)), background)) > 60]
                xs = [i for i, _ in inked]; ys = [j for _, j in inked]
                width, height = (max(xs) + 1 - min(xs), max(ys) + 1 - min(ys)) if inked else (0, 0)
                # The ink box's width and height, and the share of it that is inked.
                print(json.dumps([width, height, len(inked) / (width * height) if inked else 0]))
            """
        let encoded = String(decoding: try JSONEncoder().encode(frame), as: UTF8.self)
        return try JSONDecoder().decode([Double].self, from: command("/usr/bin/python3", ["-c", measuring, path, encoded]))
    }

    private func r30Pixels(_ attachment: String, _ coordinates: [[Double]]) throws -> [[Int]] {
        let encoded = try JSONEncoder().encode(coordinates)
        let path = artifacts.appendingPathComponent(attachment + ".png").path
        let sampling = """
            import json, sys
            from PIL import Image
            with Image.open(sys.argv[1]) as image:
                image = image.convert('RGB')
                print(json.dumps([image.getpixel((min(int(x*image.width), image.width-1), min(int(y*image.height), image.height-1))) for x,y in json.loads(sys.argv[2])]))
            """
        return try JSONDecoder().decode([[Int]].self, from: command("/usr/bin/python3",
                                               ["-c", sampling, path, String(decoding: encoded, as: UTF8.self)]))
    }

    /// Clicks the middle of the text drawn in the link color (#007AFF) inside `id`, found in a
    /// screenshot of the element, since the harness can't read a character's position.
    private func r30ClickLink(in id: String, named attachment: String) throws {
        let element = try waitFor(id)
        try attachRegionScreenshot([element], named: attachment, padding: 0)
        let finding = """
            import json, sys
            from PIL import Image
            with Image.open(sys.argv[1]) as image:
                image = image.convert('RGB')
                points = [(x, y) for y in range(image.height) for x in range(image.width)
                          if max(abs(a - b) for a, b in zip(image.getpixel((x, y)), (0, 122, 255))) <= 40]
                print(json.dumps([sum(p[0] for p in points) / len(points), sum(p[1] for p in points) / len(points), len(points)] if points else []))
            """
        let found = try JSONDecoder().decode([Double].self, from: command("/usr/bin/python3",
                                             ["-c", finding, artifacts.appendingPathComponent(attachment + ".png").path]))
        try assert(found.count == 3 && found[2] >= 20, "\(id) draws a link in the link color: \(found)")
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(element.left + Int(found[0])), String(element.top + Int(found[1])), "click", "1"])
    }

    private func r30ColorDistance(_ a: [Int], _ b: [Int]) -> Int {
        zip(a, b).map { abs($0 - $1) }.max() ?? 0
    }

    /// The macOS `assertPluginValuesCrossWithJSONRules`: `plugin render` runs these files through the same runtime.
    private func r30AssertPluginValuesCrossWithJSONRules() throws {
        func node(_ testID: String, in tree: Any?) -> [String: Any]? {
            guard let object = tree as? [String: Any] else { return nil }
            if (object["props"] as? [String: Any])?["testID"] as? String == testID { return object }
            for child in object["children"] as? [Any] ?? [] {
                if let found = node(testID, in: child) { return found }
            }
            return nil
        }
        func text(_ node: [String: Any]?) -> String {
            (node?["children"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
        }
        func canonical(_ value: Any?) throws -> String {
            guard let value else { return "nil" }
            return String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed]), as: UTF8.self)
        }
        let source = """
        function App() {
          var picked = React.useState("none");
          return h(Stack, { testID: "values" },
            h(Text, { testID: "props-echo" }, JSON.stringify(Playhouse.props)),
            h(Text, { testID: "nan", size: NaN, label: new Date(0) }, "x"),
            h(PillPicker, { testID: "pill", selected: "a", onChange: function (value) { picked[1](typeof value + " " + value); },
              options: [{ value: "a", label: "A", help: undefined, extra: function () {}, gone: { toJSON: function () { return undefined; } }, selfish: { toJSON: function () { return this; } } }, inherits] }),
            h(Text, { testID: "picked" }, picked[0]));
        }
        var inherits = Object.create({ inherited: "x" });
        inherits.value = "b";
        inherits.label = "B";
        inherits.extraData = Playhouse.props.nested;
        Playhouse.render(h(App));
        """
        let file = dataDirectory.appendingPathComponent("plugin-values.js")
        try source.write(to: file, atomically: true, encoding: .utf8)
        let props = #"{"nested":{"list":[1,2.5,"two",true,null],"flag":false,"a\u0000b":"c\u0000d"},"title":"Hi"}"#
        let values = try cli(["plugin", "render", "--file", file.path, "--props", props, "--event", "pill:onChange:b"])
        try assert((values["errors"] as? [String]) == [], "The values plugin renders without errors: \(values["errors"] ?? "")")
        let tree = values["tree"]
        let echoed = try JSONSerialization.jsonObject(with: Data(text(node("props-echo", in: tree)).utf8))
        let expected = try JSONSerialization.jsonObject(with: Data(props.utf8))
        try assert(try canonical(echoed) == canonical(expected), "The plugin's props reach JavaScript with their types and nesting intact.")
        let nan = try unwrap(node("nan", in: tree)?["props"] as? [String: Any], "the nan node")
        try assert(nan["size"] is NSNull, "NaN crosses as null, as JSON.stringify sends it.")
        try assert(nan["label"] as? String == "1970-01-01T00:00:00.000Z", "A Date crosses as its toJSON() string.")
        let pill = try unwrap(node("pill", in: tree)?["props"] as? [String: Any], "the pill node")
        let nested = (expected as? [String: Any])?["nested"]
        let expectedOptions: [[String: Any]] = [
            ["value": "a", "label": "A", "selfish": [String: String]()],
            ["value": "b", "label": "B", "extraData": nested as Any],
        ]
        try assert(try canonical(pill["options"]) == canonical(expectedOptions),
                   "Undefined, function, undefined-toJSON and inherited fields are left out of nested values, and toJSON runs once: \(try canonical(pill["options"]))")
        try assert(pill["selected"] as? String == "a", "The selected prop crosses as a string.")
        try assert(text(node("picked", in: tree)) == "string b", "An event value arrives as a JavaScript string.")

        func renderErrors(_ name: String, _ source: String) throws -> [String] {
            let url = dataDirectory.appendingPathComponent(name)
            try source.write(to: url, atomically: true, encoding: .utf8)
            let response = try runCLI(["plugin", "render", "--file", url.path], expectedStatus: 1)
            return (response["result"] as? [String: Any])?["errors"] as? [String] ?? []
        }
        let circular = try renderErrors("plugin-circular.js",
            #"var loop = {}; loop.self = loop; Playhouse.render(h(PillPicker, { selected: "a", options: [{ value: "a", label: "A", extra: loop }] }));"#)
        try assert(circular.contains { $0.contains("circular") }, "A circular prop is reported: \(circular)")
        let outOfRange = try renderErrors("plugin-out-of-range.js", #"__native.commit([{ op: "createText", id: 1e300, text: "x" }]);"#)
        try assert(outOfRange.contains { $0.contains("Invalid commit") && $0.contains("integer") },
                   "An op whose node id is out of range is reported, not a crash: \(outOfRange)")

        // Atom props decode straight from the values; an invalid one names its path and what is wrong.
        for (index, (source, message)) in [
            (#"Playhouse.render(h(Text, { size: "large" }, "x"));"#, "<Text> has an invalid prop: size: expected a number, found a string"),
            (#"Playhouse.render(h(Text, { lineLimit: 1.5 }, "x"));"#, "<Text> has an invalid prop: lineLimit: expected a whole number, found 1.5"),
            (#"Playhouse.render(h(Label, { icon: "clock" }));"#, "<Label> has an invalid prop: text: missing"),
            (#"Playhouse.render(h(PillPicker, { selected: "a", options: [{ value: "a" }] }));"#, "<PillPicker> has an invalid prop: options.0.label: missing"),
        ].enumerated() {
            let errors = try renderErrors("plugin-invalid-\(index).js", source)
            try assert(errors.contains { $0.contains(message) }, "\(source) reports \(message): \(errors)")
        }
    }
}

extension LinuxUIFixture {
    static let cases30Renderer: [String: LinuxUICase] = [
        "test_plugin_renderer_commits_minimal_ops_and_runs_handlers": { try $0.test_plugin_renderer_commits_minimal_ops_and_runs_handlers() },
        "test_plugin_composite_props_and_new_atoms": { try $0.test_plugin_composite_props_and_new_atoms() },
    ]
}
