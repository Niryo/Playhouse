import AppKit
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import Network
import XCTest
import SQLite3
import Vision

extension PlayhouseUITests {
    // case-contract: test_debug_highlight_native_atoms_outlines_atoms | Debug ▸ Highlight Native Atoms outlines every atom view without moving it, so UI built from plugin atoms reads apart from plain SwiftUI. `plugin render` reports the container atoms (Stack, Panel, Card, Scroll, Disclosure, Overlay, Popover, Modal, Page, SidePanel), every one of them a known atom, and every other atom is a leaf. With the item off no atom carries an outline; turned on, the board's task card is outlined live, its Card as a container and its Text as a leaf, at the same frame as with it off, and the Plugin Catalog outlines each atom type it renders, including Spacer, Card and PillPicker, as a container or a leaf to match, the Card and the PillPicker keep the same frames as with it off, and hovering a Text atom shows a label naming its type that goes away when the pointer leaves. The setting persists: after a relaunch the reopened catalog is still outlined, and turning the item off removes every outline.
    func test_debug_highlight_native_atoms_outlines_atoms() throws {
        executionTimeAllowance = 360 // It opens and checks every atom's catalog page.
        launchApp(defaultParent: fixture.parent.path)
        let rendered = try XCTUnwrap(try runCLI(["plugin", "render", "--page", "Card"])["result"] as? [String: Any])
        let atoms = try XCTUnwrap(rendered["atoms"] as? [String])
        let containers = Set(try XCTUnwrap(rendered["containerAtoms"] as? [String]))
        XCTAssertEqual(containers, ["Stack", "Panel", "Card", "Scroll", "Disclosure", "Overlay", "Popover", "Modal", "Page", "SidePanel"], "Only the structural atoms are containers.")
        XCTAssertTrue(containers.isSubset(of: Set(atoms)), "Every container is a known atom.")
        let highlight = NSPredicate(format: "identifier IN %@", ["atom-highlight-container", "atom-highlight-leaf"])
        func outlines(in root: XCUIElement, _ atom: String? = nil) -> XCUIElementQuery {
            let all = root.descendants(matching: .any).matching(highlight)
            return atom.map { all.matching(NSPredicate(format: "label == %@", $0)) } ?? all
        }

        // The board's task card is the native task item, built from atoms.
        let created = try XCTUnwrap(try runCLI(["task", "create", "--title", "Highlighted card", "--prompt", "Fixture task description.", "--root", fixture.primary.path])["result"] as? [String: Any])
        let taskID = try XCTUnwrap(created["id"] as? String).uppercased()
        let boardCard = element("task-card-\(taskID)")
        XCTAssertTrue(boardCard.waitToExist(timeout: 15), "The board shows the task card.")
        XCTAssertEqual(outlines(in: app).count, 0, "With the item off no atom carries an outline.")
        let boardCardFrame = boardCard.frame
        attachScreenshot(named: "Highlight Native Atoms off: board")
        clickDebugHighlightNativeAtoms()
        XCTAssertTrue(waitUntil({ outlines(in: self.app, "Card").count > 0 }, timeout: 5), "Turning the item on outlines the board's task card live.")
        XCTAssertEqual(outlines(in: app, "Card").firstMatch.identifier, "atom-highlight-container", "The task card's Card is outlined as a container.")
        XCTAssertTrue(outlines(in: app, "Text").count > 0, "The task card's Text atoms are outlined.")
        XCTAssertEqual(outlines(in: app, "Text").firstMatch.identifier, "atom-highlight-leaf", "A Text atom is outlined as a leaf.")
        XCTAssertEqual(boardCard.frame, boardCardFrame, "The outline doesn't move or resize the task card.")
        attachScreenshot(named: "Highlight Native Atoms on: board task card")
        clickDebugHighlightNativeAtoms()
        XCTAssertTrue(waitUntil({ outlines(in: self.app).count == 0 }, timeout: 5), "Turning the item off removes the board's outlines.")

        clickPluginsMenuItem("Plugin Catalog")
        XCTAssertTrue(element("plugin-catalog-atom-Card").waitToExist(timeout: 15), "Plugins ▸ Plugin Catalog opens the catalog.")
        let catalog = app.windows.matching(NSPredicate(format: "title == 'Plugin Catalog'")).firstMatch
        XCTAssertTrue(catalog.waitToExist(timeout: 5), "The catalog has its own window.")
        catalogSidebarRow("plugin-catalog-atom-Card").click()
        let card = element("card-demo")
        XCTAssertTrue(card.waitToExist(timeout: 10))
        XCTAssertEqual(outlines(in: catalog).count, 0, "With the item off the catalog's atoms carry no outline.")
        let cardFrame = card.frame
        catalogSidebarRow("plugin-catalog-atom-PillPicker").click()
        let picker = element("pill-picker")
        XCTAssertTrue(picker.waitToExist(timeout: 10))
        XCTAssertEqual(outlines(in: catalog).count, 0)
        let pickerFrame = picker.frame
        attachScreenshot(named: "Highlight Native Atoms off: PillPicker page")

        clickDebugHighlightNativeAtoms()
        XCTAssertTrue(waitUntil({ outlines(in: catalog).count > 0 }, timeout: 5), "Turning the item on outlines the catalog's atoms live.")
        XCTAssertEqual(picker.frame, pickerFrame, "The outline doesn't move or resize the PillPicker.")
        attachScreenshot(named: "Highlight Native Atoms on: PillPicker page")

        func selectWhileOutlined(_ atom: String) {
            let row = catalogSidebarRow("plugin-catalog-atom-\(atom)", underDebugOutlines: true)
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        }
        for atom in atoms {
            selectWhileOutlined(atom)
            let title = element("plugin-catalog-title")
            XCTAssertTrue(waitUntil({ title.exists && self.pluginText(title) == atom }, timeout: 10), "Selecting \(atom) shows its page.")
            XCTAssertTrue(element("plugin-last-commit").waitToExist(timeout: 10), "The \(atom) page rendered.")
            let role = containers.contains(atom) ? "container" : "leaf"
            let oppositeRole = containers.contains(atom) ? "leaf" : "container"
            let pageOutlines = outlines(in: catalog, atom)
            let expected = pageOutlines.matching(identifier: "atom-highlight-\(role)").firstMatch
            let unexpected = pageOutlines.matching(identifier: "atom-highlight-\(oppositeRole)").firstMatch
            XCTAssertTrue(expected.waitToExist(timeout: 5), "The \(atom) page outlines \(atom) as a \(role).")
            XCTAssertFalse(unexpected.exists, "The \(atom) page never outlines \(atom) as a \(oppositeRole).")
            if atom == "Card" {
                XCTAssertTrue(card.waitToExist(timeout: 5))
                XCTAssertEqual(card.frame, cardFrame, "The outline doesn't move or resize the Card.")
                attachScreenshot(named: "Highlight Native Atoms on: Card page")
            }
            if atom == "Spacer" {
                attachScreenshot(named: "Highlight Native Atoms on: Spacer page")
            }
        }

        selectWhileOutlined("Card")
        let pressed = element("card-pressed")
        XCTAssertTrue(pressed.waitToExist(timeout: 10))
        let hoverLabels = app.descendants(matching: .any).matching(identifier: "atom-hover-label")
        let debugMenu = app.menuBars.menuBarItems["Debug"]
        XCTAssertTrue(debugMenu.waitToExist(timeout: 5), "The system menu bar provides a point outside the catalog atoms.")
        debugMenu.hover()
        XCTAssertTrue(waitUntil({ hoverLabels.count == 0 }, timeout: 5), "No type label shows while the pointer is off the atoms.")
        // The Text's outline covers it for XCUITest's hittability check (not for
        // the pointer: the outline doesn't hit-test), so hover by coordinate.
        pressed.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        XCTAssertTrue(waitUntil({ hoverLabels.allElementsBoundByIndex.contains { self.pluginText($0) == "Text" } }, timeout: 5),
                      "Hovering a Text atom shows a label naming its type.")
        attachScreenshot(named: "Highlight Native Atoms on: hovering a Text atom")
        debugMenu.hover()
        XCTAssertTrue(waitUntil({ hoverLabels.count == 0 }, timeout: 5), "The type label goes away when the pointer leaves the atom.")

        relaunchApp()
        clickPluginsMenuItem("Plugin Catalog")
        XCTAssertTrue(element("plugin-catalog-atom-Card").waitToExist(timeout: 15))
        selectWhileOutlined("Card")
        XCTAssertTrue(element("card-demo").waitToExist(timeout: 10))
        let relaunchedCatalog = app.windows.matching(NSPredicate(format: "title == 'Plugin Catalog'")).firstMatch
        XCTAssertTrue(waitUntil({ outlines(in: relaunchedCatalog).count > 0 }, timeout: 5), "After a relaunch the catalog is still outlined.")
        attachScreenshot(named: "Highlight Native Atoms still on after relaunch")
        clickDebugHighlightNativeAtoms()
        XCTAssertTrue(waitUntil({ outlines(in: self.app).count == 0 }, timeout: 5), "Turning the item off removes every outline.")
    }
    // case-contract: test_plugin_skills_page_renders_from_atoms_like_native | The Plugin Catalog's Skills Page shows the Skills modal's header and skill list composed in JavaScript from atoms above the native SwiftUI header and list the Skills modal uses, built from the same atoms and sample data, each 403 points wide like the modal and opened by the Skills button (the same plain Button atom with the sparkles icon, labelled Skills). Both show the close button (an xmark capsule labelled Close), a header of the page's sparkles icon (labelled Skills, Rules & MCP) followed by the Skills | Rules | MCP segmented tabs, then the search field and a small New Skill button, a Jump to bar of Repo, Global and Built-in anchors with their counts below them, then one scrolling list with the Repo, Global and Built-in sections in order, each headed by a button that collapses or expands it with Built-in collapsed at first and an info icon whose hover hint (a Popover with hover on, not a tooltip) explains the section, and the hint below them; a repository section's skills share one card with hairlines between them, each a single line with only its name led by one provider icon (the Claude logo for a Claude-only skill, the Codex logo for a Codex-only skill, a green check for one both can use, none for a skill no provider can use), a Conflict or Invalid icon right of a broken skill's name, a small Fix button on a broken skill and the actions menu, with no switch or Use button: the menu starts with Use (disabled for a skill that is off or that no provider can use) and Disable, or Enable for a skill that is off, which shows grayed out, while its description, issue and location sit in a hover hint (a Popover with hover on, left of the row) and the description is also the row's accessibility hint; and an empty repository's empty state, each at the same size in both, and the JavaScript tree uses only atoms (Panel, Stack, Text, Icon, Label, Button, Spacer, Divider, Scroll, Segmented, TextField, Menu, PressArea, Popover, Overlay) with the Skills modal's identifiers. Clicking the JavaScript Built-in header runs its handler (Last: expand builtin) and shows its skills. Its large render commit shows operation and node counts in the catalog, and the bridge retains the full commit. Pressing the JavaScript Global anchor runs its handler (Last: jump global) and asks the list to scroll to Global (scrollTo global, a new scrollRequest on each press) while every section stays in the list, and an anchor expands a collapsed section. The menu's Use runs its handler (Last: use release-notes) without re-rendering any row, and its Disable runs onMenu (Last: toggle release-notes off), which grays the row out, disables Use and offers Enable, while the grayed-out row still responds to clicks; Enable turns it back on (Last: toggle release-notes on). Clicking a skill's text runs onPress (Last: open release-notes); pressing and holding it runs onLongPress, which starts selecting (Last: select release-notes): its row shows a checked checkbox and the accent highlight, the rows' own controls hide, built-in skills show no checkbox, and the search's row shows 1 selected with Fix, Delete and Done; a click on another row adds it (2 selected), and Done ends selecting (Last: done selecting). The actions menu runs onMenu with the chosen item's id (Last: menu release-notes edit), typing in the search runs onChange with the text, choosing Rules hides the anchors and the search, and the close button closes the JavaScript modal (Last: back) while the native one stays open, until the Skills button opens it again (Last: open). The search field raises no onPress, so pressing it is refused as invalid_argument.
    func test_plugin_skills_page_renders_from_atoms_like_native() throws {
        executionTimeAllowance = 1080 // It walks every section, anchor and hint of both pages.
        launchApp(defaultParent: fixture.parent.path)
        clickPluginsMenuItem("Plugin Catalog")
        let example = catalogSidebarRow("plugin-catalog-skills-page")
        XCTAssertTrue(example.waitToExist(timeout: 15), "Plugins ▸ Plugin Catalog lists the Skills Page example.")
        example.click()
        let jsSide = element("plugin-catalog-js-skills-page")
        let nativeSide = element("plugin-catalog-native-skills-page")
        XCTAssertTrue(jsSide.waitToExist(timeout: 10), "The page shows the JavaScript Skills page.")
        XCTAssertTrue(nativeSide.waitToExist(timeout: 10), "The page shows the native Skills page.")
        XCTAssertFalse(element("plugin-error").exists, "The JavaScript page renders without errors.")
        XCTAssertFalse(element("plugin-node-error").exists, "Every node on the JavaScript page has a registered atom.")

        func js(_ identifier: String) -> XCUIElement {
            jsSide.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func native(_ identifier: String) -> XCUIElement {
            nativeSide.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func pair(_ identifier: String) -> (js: XCUIElement, native: XCUIElement) {
            (js(identifier), native("native-\(identifier)"))
        }
        // The pages are as wide as the modal (403 points) and 520 tall, the
        // native one below the JavaScript one, and the catalog page scrolls
        // down and across to reach either.
        let page = app.scrollViews.matching(NSPredicate(format: "identifier != %@", "plugin-catalog-skills-page-scroll"))
            .containing(.any, identifier: "plugin-catalog-js-skills-page").firstMatch
        let across = element("plugin-catalog-skills-page-scroll")
        @discardableResult func reveal(_ element: XCUIElement) -> XCUIElement {
            XCTAssertTrue(element.waitToExist(timeout: 10), "\(element) should exist before scrolling to it.")
            // Composite groups can be visible while XCTest reports no hit point
            // for the parent inside this nested scroll view; later actions target
            // their interactive child directly. Keep the center away from the
            // viewport's edges, where a control can be only partly visible.
            func hasHitTarget(_ element: XCUIElement) -> Bool {
                let frame = element.frame
                return page.frame.insetBy(dx: 12, dy: 20).contains(CGPoint(x: frame.midX, y: frame.midY))
            }
            // While a row's hint popover shows, XCTest may report no hit point
            // for the scroll views, so rest the pointer on the catalog's sidebar
            // to close it before scrolling.
            if !hasHitTarget(element), app.popovers.count > 0 {
                app.windows.matching(NSPredicate(format: "title == 'Plugin Catalog'")).firstMatch
                    .coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).hover()
                _ = waitUntil({ self.app.popovers.count == 0 }, timeout: 3)
            }
            // Scroll at a point of the view that is on screen rather than at its
            // hit point: XCTest may report no hit point for these nested scroll
            // views even while they are visible and scrollable. Scroll near the
            // view's right edge, beside the 403-point pages: at its center the
            // event lands on a page's own skills list, which takes the scroll
            // and leaves the catalog page where it was.
            func scroll(_ view: XCUIElement, deltaX: CGFloat, deltaY: CGFloat) {
                let shown = view.frame.intersection(page.frame)
                guard !shown.isNull else {
                    XCTFail("\(view) has no part on screen inside the catalog page to scroll.")
                    return
                }
                let origin = page.frame.origin
                page.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: shown.maxX - 12 - origin.x, dy: shown.midY - origin.y))
                    .scroll(byDeltaX: deltaX, deltaY: deltaY)
            }
            var scrolls = 0
            while !hasHitTarget(element), scrolls < 20 {
                let visible = page.frame, target = element.frame
                if target.midY < visible.minY + 20 || target.midY > visible.maxY - 20 {
                    scroll(page, deltaX: 0, deltaY: target.midY > visible.midY ? -250 : 250)
                } else if target.midX < visible.midX && target.minX < visible.minX + 20 {
                    scroll(across, deltaX: 250, deltaY: 0)
                } else if target.midX > visible.midX && target.maxX > visible.maxX - 20 {
                    scroll(across, deltaX: -250, deltaY: 0)
                } else if target.midX < visible.minX + 20 || target.midX > visible.maxX - 20 {
                    scroll(across, deltaX: target.midX > visible.midX ? -250 : 250, deltaY: 0)
                } else {
                    scroll(page, deltaX: 0, deltaY: target.midY > visible.midY ? -100 : 100)
                }
                scrolls += 1
            }
            XCTAssertTrue(hasHitTarget(element), "\(element) should be on screen after scrolling the catalog page.")
            return element
        }
        func clickAnchor(_ element: XCUIElement) {
            reveal(element)
            if element.isHittable {
                element.click()
                return
            }
            // The anchor is visibly inside the nested horizontal comparison
            // scroll view, but XCTest may report no hit point for it there.
            // Click the same visible screen frame directly.
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        }
        @discardableResult func revealInSkillsList(_ element: XCUIElement) -> XCUIElement {
            let list = element.identifier.hasPrefix("native-") ? native("native-skills-list") : js("skills-list")
            reveal(element)
            // A row may intersect the catalog's scroll view while clipped by its own list.
            for _ in 0..<8 {
                let pageFrame = page.frame
                let visibleList = list.frame.intersection(pageFrame)
                let frame = element.frame
                if visibleList.contains(CGPoint(x: frame.midX, y: frame.midY)) { return element }
                if visibleList.isEmpty {
                    reveal(list)
                    continue
                }
                page.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: visibleList.midX - pageFrame.minX, dy: visibleList.midY - pageFrame.minY))
                    .scroll(byDeltaX: 0, deltaY: frame.midY < visibleList.midY ? 140 : -140)
            }
            let frame = element.frame
            XCTAssertTrue(list.frame.intersection(page.frame).contains(CGPoint(x: frame.midX, y: frame.midY)),
                          "\(element) is visible in its Skills list.")
            return element
        }
        // A row's details show only in its hover hint, a popover beside the row.
        @discardableResult func hint(_ identifier: String, row: XCUIElement) -> XCUIElement {
            let detail = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
            revealInSkillsList(row)
            for _ in 0..<3 {
                guard !detail.exists else { break }
                row.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).hover()
                if detail.waitToExist(timeout: 3) { break }
                js("skills-title").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
            }
            XCTAssertTrue(detail.exists, "Resting on \(row) shows \(identifier) in its hint.")
            return detail
        }
        func assertSameSize(_ identifier: String) {
            let (js, native) = pair(identifier)
            XCTAssertTrue(js.waitToExist(timeout: 10), "The JavaScript page has \(identifier).")
            XCTAssertTrue(native.waitToExist(timeout: 10), "The native page has \(identifier).")
            let jsSize = js.frame.size
            let nativeSize = native.frame.size
            XCTAssertEqual(jsSize.width, nativeSize.width, accuracy: 1, "\(identifier) has the same width in both.")
            XCTAssertEqual(jsSize.height, nativeSize.height, accuracy: 1, "\(identifier) has the same height in both.")
        }
        let commit = jsSide.descendants(matching: .any).matching(identifier: "plugin-last-commit").firstMatch
        let lastAction = js("js-last-action")

        // Read the initial layout of both cards once, before any test action moves or changes them.
        for header in [js("skills-collapse-builtin"), native("native-skills-collapse-builtin")] {
            XCTAssertTrue(header.waitToExist(timeout: 10), "Both pages show their initial groups.")
        }
        func layout(of card: XCUIElement) throws -> [String: XCUIElementSnapshot] {
            var elements: [String: XCUIElementSnapshot] = [:]
            func collect(_ node: XCUIElementSnapshot) {
                if !node.identifier.isEmpty, elements[node.identifier] == nil {
                    elements[node.identifier] = node
                }
                for child in node.children {
                    collect(child)
                }
            }
            collect(try card.snapshot())
            return elements
        }
        let jsLayout = try layout(of: jsSide)
        let nativeLayout = try layout(of: nativeSide)
        func initialPair(_ identifier: String) throws -> (js: XCUIElementSnapshot, native: XCUIElementSnapshot) {
            (
                try XCTUnwrap(jsLayout[identifier], "The JavaScript page has \(identifier)."),
                try XCTUnwrap(nativeLayout["native-\(identifier)"], "The native page has \(identifier).")
            )
        }
        func assertSameInitialSize(_ identifier: String) throws {
            let (js, native) = try initialPair(identifier)
            XCTAssertEqual(js.frame.width, native.frame.width, accuracy: 1, "\(identifier) has the same width in both.")
            XCTAssertEqual(js.frame.height, native.frame.height, accuracy: 1, "\(identifier) has the same height in both.")
        }

        // The Skills button opens the page: the same plain Button atom.
        try assertSameInitialSize("open-skills-button")
        let openSkills = try initialPair("open-skills-button")
        XCTAssertEqual(openSkills.js.label, "Skills")
        XCTAssertEqual(openSkills.native.label, "Skills")

        for identifier in ["skills-page", "skills-back-button", "skills-title", "skills-kind-picker", "skills-tab-picker", "skills-search", "new-skill-button",
                           "skills-provider-timing", "skills-repo-section-login-app", "skill-row-release-notes", "skill-row-review-login", "skill-row-broken-skill",
                           "skill-name-release-notes", "skill-provider-release-notes-both", "skill-actions-release-notes",
                           "skill-conflict-review-login", "skill-fix-review-login", "skill-invalid-broken-skill",
                           "skill-fix-broken-skill", "skills-repo-section-docs-site", "skills-empty-docs-site", "skills-collapse-repo", "skills-collapse-builtin"] {
            try assertSameInitialSize(identifier)
        }
        XCTAssertEqual(try initialPair("skills-title").js.label, "Skills, Rules & MCP", "The header's icon names the page.")
        XCTAssertEqual(try initialPair("skills-title").native.label, "Skills, Rules & MCP")
        XCTAssertEqual(try initialPair("skills-page").js.frame.width, 403, accuracy: 1, "Each page is as wide as the modal, 403 points.")
        for anchor in ["repo", "global", "builtin"] {
            try assertSameInitialSize("skills-anchor-\(anchor)")
            try assertSameInitialSize("skills-group-\(anchor)")
        }
        XCTAssertEqual(try initialPair("skills-tab-picker").js.label, "Jump to")
        XCTAssertEqual(try initialPair("skills-anchor-global").js.label, "Global")
        let repo = try initialPair("skills-group-repo")
        let global = try initialPair("skills-group-global")
        let builtin = try initialPair("skills-group-builtin")
        for side in [(repo.js, global.js, builtin.js), (repo.native, global.native, builtin.native)] {
            XCTAssertLessThan(side.0.frame.minY, side.1.frame.minY, "Repo comes before Global in the one list.")
            XCTAssertLessThan(side.1.frame.minY, side.2.frame.minY, "Global comes before Built-in in the one list.")
        }
        XCTAssertEqual(try initialPair("skills-title").js.frame.width, 26, accuracy: 1, "The header shows the page's icon, not its title.")
        let close = try initialPair("skills-back-button")
        let title = try initialPair("skills-title")
        let kinds = try initialPair("skills-kind-picker")
        let anchors = try initialPair("skills-tab-picker")
        let initialSearch = try initialPair("skills-search")
        let newSkill = try initialPair("new-skill-button")
        for (close, title, kinds, anchors, search, newSkill) in [
            (close.js, title.js, kinds.js, anchors.js, initialSearch.js, newSkill.js),
            (close.native, title.native, kinds.native, anchors.native, initialSearch.native, newSkill.native),
        ] {
            XCTAssertEqual(kinds.frame.midY, title.frame.midY, accuracy: 4, "The Skills | Rules | MCP tabs sit in the header, in the title's place.")
            XCTAssertGreaterThanOrEqual(kinds.frame.minX, title.frame.maxX, "The tabs follow the header's icon.")
            XCTAssertLessThanOrEqual(kinds.frame.maxX, close.frame.minX, "The close button stays at the header's end.")
            XCTAssertEqual(search.frame.midY, newSkill.frame.midY, accuracy: 8, "The search and New Skill share one row.")
            XCTAssertGreaterThanOrEqual(search.frame.minY, kinds.frame.maxY, "The search row sits below the header.")
            XCTAssertGreaterThanOrEqual(anchors.frame.minY, search.frame.maxY, "The anchors sit on their own row below the search.")
        }
        let initialPage = try initialPair("skills-page")
        for (search, newSkill, page) in [
            (initialSearch.js, newSkill.js, initialPage.js),
            (initialSearch.native, newSkill.native, initialPage.native),
        ] {
            // The card is a narrow column, so the search fills what New Skill leaves of the row.
            XCTAssertLessThan(newSkill.frame.minX - search.frame.maxX, 24, "The search reaches New Skill.")
            XCTAssertGreaterThan(search.frame.width, page.frame.width * 0.4, "The search fills its row.")
            XCTAssertLessThanOrEqual(newSkill.frame.maxX, page.frame.maxX, "New Skill fits inside the card.")
        }
        XCTAssertLessThanOrEqual(initialPage.js.frame.maxY, initialPage.native.frame.minY, "The JavaScript page sits above the native one.")
        XCTAssertTrue(isOn(pair("skills-kind-picker").js.radioButtons["Skills"]), "The page opens on Skills.")
        // Built-in starts collapsed; its header expands it on each side.
        for (collapse, prefix) in [(js("skills-collapse-builtin"), ""), (native("native-skills-collapse-builtin"), "native-")] {
            XCTAssertEqual(collapse.value as? String, "Collapsed", "Built-in starts collapsed.")
            XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "\(prefix)skill-row-simplify").firstMatch.exists, "A collapsed group hides its skills.")
        }
        XCTAssertEqual(js("skills-collapse-repo").value as? String, "Expanded")
        // A section's info icon explains it in a hover hint once the pointer rests on it; the native
        // header's is checked in the Skills modal itself (test_skills_catalog_lists_repo_global_and_builtin_skills).
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "skills-intro-repo-hint").firstMatch.exists, "The intro stays hidden until the pointer rests on its icon.")
        let introHint = hint("skills-intro-repo-hint", row: js("skills-intro-repo"))
        XCTAssertTrue(accessibleLabelOrValue(of: introHint).hasPrefix("Skills in the task's repositories"), "The hint explains the Repo section.")
        XCTAssertGreaterThan(introHint.frame.minY, js("skills-intro-repo").frame.maxY - 1, "The hint opens below the icon.")
        js("skills-title").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        XCTAssertTrue(waitUntil({ !introHint.exists }, timeout: 3), "The intro closes when the pointer leaves its icon.")
        attachElementScreenshot(reveal(pair("skills-page").js), named: "The JavaScript Skills modal: tabs in the header, Built-in collapsed")
        clickAnchor(js("skills-collapse-builtin"))
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: expand builtin" && js("skill-row-simplify").exists }, timeout: 5), "Built-in's header expands it.")
        let readout = pluginText(commit)
        XCTAssertNotNil(readout.range(of: #"^Commit 2: \d+ ops, \d+ nodes$"#, options: .regularExpression),
                        "Expanding Built-in shows a compact commit summary: \(readout)")
        let shownCommit = reveal(commit)
        attachScreenshot(named: "Catalog after expanding Built-in")
        attachElementScreenshot(shownCommit, named: "Compact commit summary after expanding Built-in")
        XCTAssertEqual(js("skills-collapse-builtin").value as? String, "Expanded")
        XCTAssertFalse(native("native-skill-row-simplify").exists, "The native page keeps Built-in collapsed.")
        clickAnchor(native("native-skills-collapse-builtin"))
        XCTAssertTrue(waitUntil({ native("native-skill-row-simplify").exists }, timeout: 5), "The native header expands it too.")
        XCTAssertEqual(js("skill-provider-simplify-claude").label, "Claude only", "A Claude-only skill shows the Claude logo.")
        XCTAssertEqual(js("skill-provider-skill-creator-codex").label, "Codex only", "A Codex-only skill shows the Codex logo.")
        XCTAssertEqual(js("skill-provider-release-notes-both").label, "Claude and Codex", "A skill both agents use shows the green check.")
        for identifier in ["skill-provider-simplify-claude", "skill-provider-skill-creator-codex"] {
            assertSameSize(identifier)
        }
        attachElementScreenshot(reveal(js("skills-group-builtin")), named: "Built-in expanded: the Claude and Codex logos")
        for row in [js("skill-row-release-notes"), native("native-skill-row-release-notes")] {
            XCTAssertFalse(row.staticTexts["Draft release notes from the merged pull requests."].exists, "A row shows only the skill's name, not its description.")
        }
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "skill-description-release-notes").firstMatch.exists, "The details stay hidden until the pointer rests on the row.")
        XCTAssertEqual(pluginText(hint("skill-description-release-notes", row: js("skill-row-release-notes"))), "Draft release notes from the merged pull requests.")
        XCTAssertEqual(pluginText(hint("skill-location-release-notes", row: js("skill-row-release-notes"))), ".agents/skills")
        for (row, prefix) in [(js("skill-row-release-notes"), ""), (native("native-skill-row-release-notes"), "native-")] {
            XCTAssertTrue(row.descendants(matching: .any).matching(identifier: "\(prefix)skill-provider-release-notes-both").firstMatch.exists, "The row carries one provider icon.")
            XCTAssertFalse(row.descendants(matching: .any).matching(identifier: "\(prefix)skill-provider-release-notes-claude").firstMatch.exists, "No separate Claude badge.")
        }
        for (rowID, prefix) in [("skill-row-review-login", ""), ("native-skill-row-review-login", "native-")] {
            let row = rowID.hasPrefix("native-") ? native(rowID) : js(rowID)
            func part(_ identifier: String) -> XCUIElement { row.descendants(matching: .any).matching(identifier: "\(prefix)\(identifier)").firstMatch }
            XCTAssertLessThan(part("skill-provider-review-login-both").frame.maxX, part("skill-name-review-login").frame.minX, "\(prefix)The provider icon leads the skill's name.")
            XCTAssertGreaterThan(part("skill-conflict-review-login").frame.minX, part("skill-name-review-login").frame.maxX, "\(prefix)The warning stays right of the name.")
        }
        XCTAssertFalse(hint("skill-hint-release-notes", row: js("skill-row-release-notes")).descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'skill-provider-'")).firstMatch.exists, "The provider icon is on the row, not in the hint.")
        XCTAssertLessThan(hint("skill-hint-release-notes", row: js("skill-row-release-notes")).frame.midX, js("skill-row-release-notes").frame.midX, "The hint shows left of the row.")
        attachScreenshot(named: "Skills page: the JavaScript hover hint of release-notes")
        // A hint closes when the pointer leaves its row, so read each one's size while it shows.
        let jsHint = hint("skill-hint-release-notes", row: js("skill-row-release-notes"))
        attachElementScreenshot(jsHint, named: "The JavaScript hint of release-notes")
        let jsHintSize = jsHint.frame.size
        let nativeHintSize = hint("native-skill-hint-release-notes", row: native("native-skill-row-release-notes")).frame.size
        XCTAssertEqual(jsHintSize.width, nativeHintSize.width, accuracy: 1, "Both hints have the same width.")
        XCTAssertEqual(jsHintSize.height, nativeHintSize.height, accuracy: 1, "Both hints have the same height.")
        XCTAssertTrue(pluginText(hint("skill-issue-review-login", row: js("skill-row-review-login"))).isEmpty == false, "A conflicting skill's hint explains its issue.")
        XCTAssertTrue(waitUntil({ !js("skill-hint-release-notes").exists }, timeout: 3), "Only one JavaScript hint shows at a time.")
        XCTAssertEqual(pair("skill-text-release-notes").js.label, "release-notes", "Both skills start on.")
        XCTAssertEqual(pair("skill-text-release-notes").native.label, "release-notes")
        XCTAssertFalse(js("skill-row-release-notes").switches.firstMatch.exists, "A row has no switch; Enable and Disable are in its menu.")
        XCTAssertFalse(js("skill-row-release-notes").buttons["Use"].exists, "A row has no Use button; Use is in its menu.")
        hint("skill-hint-broken-skill", row: js("skill-row-broken-skill"))
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'skill-provider-broken-skill'")).firstMatch.exists, "No provider icon shows for an invalid skill.")
        revealInSkillsList(js("skill-actions-broken-skill")).click()
        XCTAssertTrue(app.menuItems.matching(identifier: "skill-use-broken-skill").firstMatch.waitToExist(timeout: 5), "The menu opens with Use.")
        XCTAssertFalse(app.menuItems.matching(identifier: "skill-use-broken-skill").firstMatch.isEnabled, "No provider can use an invalid skill.")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil({ !self.app.menuItems.matching(identifier: "skill-use-broken-skill").firstMatch.exists }, timeout: 5))
        XCTAssertEqual(js("skill-actions-release-notes").label, "Actions for release-notes")
        reveal(js("skills-empty-docs-site"))
        XCTAssertEqual(pluginText(js("skills-empty-docs-site")), "No skills in docs-site.")
        reveal(pair("skills-page").js)
        attachScreenshot(named: "Skills page: JavaScript above native, every section in one list")
        attachElementScreenshot(reveal(pair("skills-page").js), named: "The JavaScript Skills modal card")

        // An anchor scrolls its side's list to the section; every section stays listed.
        func offset(_ group: XCUIElement, in list: XCUIElement) -> CGFloat { group.frame.minY - list.frame.minY }
        let jsGlobal = js("skills-group-global"), nativeGlobal = native("native-skills-group-global")
        let jsList = js("skills-list"), nativeList = native("native-skills-list")
        // The sample list overflows only a little, so start the JavaScript one at
        // its top (the Repo anchor) to leave the Global anchor room to move it.
        clickAnchor(js("skills-anchor-repo"))
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: jump repo" && abs(offset(js("skills-group-repo"), in: jsList)) < 20 }, timeout: 5),
                      "The Repo anchor scrolls the JavaScript list to its top.")
        let jsBefore = offset(jsGlobal, in: jsList), nativeBefore = offset(nativeGlobal, in: nativeList)
        clickAnchor(js("skills-anchor-global"))
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: jump global" }, timeout: 5), "The Global anchor ran its handler.")
        XCTAssertTrue(waitUntil({ offset(jsGlobal, in: jsList) < jsBefore - 10 || abs(offset(jsGlobal, in: jsList)) < 40 }, timeout: 5),
                      "The Global anchor scrolled the JavaScript list toward Global (\(jsBefore) → \(offset(jsGlobal, in: jsList))).")
        XCTAssertTrue(js("skill-row-release-notes").exists && js("skill-row-shared-notes").exists && js("skill-row-simplify").exists, "Every expanded section stays in the list.")
        XCTAssertEqual(offset(nativeGlobal, in: nativeList), nativeBefore, accuracy: 2, "The native list keeps its own scroll.")
        XCTAssertTrue(hint("skill-linked-shared-notes", row: js("skill-row-shared-notes")).exists, "A linked skill's hint shows Linked.")
        XCTAssertEqual(js("skill-text-quiet-skill").label, "quiet-skill, off", "A skill that is off says so (and is grayed out).")
        attachScreenshot(named: "Skills page: the JavaScript Global anchor scrolled its list")
        clickAnchor(native("native-skills-anchor-global"))
        XCTAssertTrue(waitUntil({ self.pluginText(native("native-last-action")) == "Last: jump global" }, timeout: 5), "The native anchor runs its own handler.")
        XCTAssertTrue(waitUntil({ abs(offset(nativeGlobal, in: nativeList) - offset(jsGlobal, in: jsList)) < 2 }, timeout: 5), "Both lists scroll Global to the same place.")
        for identifier in ["skill-row-shared-notes", "skill-row-quiet-skill", "skill-actions-quiet-skill"] {
            assertSameSize(identifier)
        }
        clickAnchor(js("skills-anchor-repo"))
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: jump repo" }, timeout: 5))
        clickAnchor(native("native-skills-anchor-repo"))

        // The menu's Use runs its handler; Disable grays the row out, turns Use off and offers Enable.
        func openMenu(_ actions: XCUIElement, showing identifier: String) -> XCUIElement {
            revealInSkillsList(actions).click()
            let item = app.menuItems.matching(identifier: identifier).firstMatch
            XCTAssertTrue(item.waitToExist(timeout: 5), "\(actions) opens its menu with \(identifier).")
            return item
        }
        let jsActions = js("skill-actions-release-notes")
        let use = openMenu(jsActions, showing: "skill-use-release-notes")
        XCTAssertTrue(use.isEnabled && app.menuItems["Disable"].exists, "An enabled skill's menu offers Use and Disable.")
        use.click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: use release-notes" }, timeout: 5), "Use ran its JavaScript handler.")
        XCTAssertTrue(waitUntil({ self.pluginText(commit).contains(": text → node ") }, timeout: 5), "Use changed only the readout: \(pluginText(commit))")
        openMenu(jsActions, showing: "skill-toggle-release-notes").click()
        XCTAssertTrue(waitUntil({ js("skill-text-release-notes").label == "release-notes, off" && self.pluginText(lastAction) == "Last: toggle release-notes off" }, timeout: 5),
                      "Disable turned the skill off.")
        XCTAssertEqual(native("native-skill-text-release-notes").label, "release-notes", "The native page keeps its own state.")
        let disabledUse = openMenu(jsActions, showing: "skill-use-release-notes")
        XCTAssertFalse(disabledUse.isEnabled, "Turning a skill off disables Use.")
        XCTAssertTrue(app.menuItems["Enable"].exists, "A skill that is off offers Enable.")
        attachScreenshot(named: "Skills page: release-notes turned off, grayed out, its menu offering Enable")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil({ !disabledUse.exists }, timeout: 5))
        revealInSkillsList(js("skill-text-release-notes")).click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: open release-notes" }, timeout: 5), "A grayed-out skill still responds to a click.")
        openMenu(jsActions, showing: "skill-toggle-release-notes").click()
        XCTAssertTrue(waitUntil({ js("skill-text-release-notes").label == "release-notes" && self.pluginText(lastAction) == "Last: toggle release-notes on" }, timeout: 5),
                      "Enable turned it back on.")

        // A click on a skill's text opens it; a press and hold starts selecting.
        revealInSkillsList(js("skill-text-release-notes")).click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: open release-notes" }, timeout: 5), "A click on the skill ran onPress.")
        revealInSkillsList(js("skill-row-release-notes")).press(forDuration: 1.0)
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: select release-notes" }, timeout: 5), "A press and hold ran onLongPress.")
        XCTAssertTrue(js("skills-selection-count").waitToExist(timeout: 5), "Selecting shows the selection's actions.")
        XCTAssertEqual(pluginText(js("skills-selection-count")), "1 selected")
        XCTAssertEqual(js("skill-select-release-notes").label, "Selected", "The pressed skill's checkbox is checked.")
        XCTAssertEqual(js("skill-select-review-login").label, "Not selected")
        XCTAssertFalse(js("skill-actions-release-notes").exists, "Selecting hides a row's own controls.")
        XCTAssertFalse(js("skills-search").exists, "Selecting replaces the search with the selection's actions.")
        XCTAssertTrue(js("skills-fix-selected").exists && js("skills-delete-selected").exists && js("skills-selection-done").exists)
        XCTAssertGreaterThanOrEqual(js("skills-selection-done").frame.minY, js("skills-kind-picker").frame.maxY, "While selecting, the actions replace the search on its row below the header.")
        XCTAssertEqual(js("skills-selection-done").frame.midY, js("skills-selection-count").frame.midY, accuracy: 4, "The selection's count and actions share one row.")
        XCTAssertLessThanOrEqual(js("skills-selection-done").frame.maxY, js("skills-tab-picker").frame.minY, "The anchors stay on their own row below the selection's actions.")
        XCTAssertGreaterThanOrEqual(js("skills-selection-count").frame.minX, pair("skills-page").js.frame.minX, "The selection's row fits the narrow card.")
        XCTAssertLessThanOrEqual(js("skills-selection-done").frame.maxX, pair("skills-page").js.frame.maxX, "The selection's row fits the narrow card.")
        XCTAssertFalse(js("skills-fix-selected").isEnabled, "Nothing selected is broken, so nothing can be fixed.")
        // The button's label is its Label atom's text, or the text inside it.
        func readsFix(_ button: XCUIElement) -> Bool { self.accessibleLabelOrValue(of: button) == "Fix" || button.staticTexts["Fix"].exists }
        XCTAssertTrue(readsFix(js("skills-fix-selected")), "The selection's fix button reads Fix, short enough for the narrow modal.")
        XCTAssertFalse(pair("skills-kind-picker").js.isEnabled, "The kind picker is locked while selecting.")
        XCTAssertTrue(native("native-skill-actions-release-notes").exists, "The native page isn't selecting.")
        attachScreenshot(named: "Skills page: selecting in JavaScript")
        // While selecting, the row's text area is part of the row, so a click on the row's middle lands on it.
        revealInSkillsList(js("skill-row-review-login")).click()
        XCTAssertTrue(waitUntil({ self.pluginText(js("skills-selection-count")) == "2 selected" }, timeout: 5), "A click on another row adds it.")
        XCTAssertTrue(waitUntil({ js("skills-fix-selected").isEnabled }, timeout: 5), "A selected conflict can be fixed.")
        clickAnchor(js("skills-anchor-builtin"))
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: jump builtin" }, timeout: 5))
        XCTAssertTrue(js("skill-row-simplify").waitToExist(timeout: 5))
        XCTAssertFalse(js("skill-select-simplify").exists, "A built-in skill shows no checkbox.")
        // Reveal the row in its own list and let its hover popover open before holding the text.
        hint("native-skill-hint-release-notes", row: native("native-skill-row-release-notes"))
        let nativeSkillText = native("native-skill-text-release-notes")
        nativeSkillText.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.5)
        XCTAssertTrue(native("native-skills-selection-count").waitToExist(timeout: 5), "The native row starts selecting too.")
        XCTAssertTrue(readsFix(native("native-skills-fix-selected")), "The native selection's fix button reads Fix too.")
        for identifier in ["skills-selection-count", "skills-fix-selected", "skills-delete-selected", "skills-selection-done"] {
            assertSameSize(identifier)
        }
        clickAnchor(js("skills-anchor-repo"))
        XCTAssertTrue(js("skill-select-release-notes").waitToExist(timeout: 5))
        assertSameSize("skill-row-release-notes")
        assertSameSize("skill-select-release-notes")
        reveal(js("skills-selection-done")).click()
        XCTAssertTrue(waitUntil({ !js("skills-selection-count").exists && self.pluginText(lastAction) == "Last: done selecting" }, timeout: 5), "Done ends selecting.")
        XCTAssertTrue(js("skill-actions-release-notes").waitToExist(timeout: 5), "Rows show their controls again.")
        let nativeDone = reveal(native("native-skills-selection-done"))
        nativeDone.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

        // The actions menu runs onMenu with the chosen item's id.
        revealInSkillsList(js("skill-actions-release-notes")).click()
        let edit = app.menuItems.matching(identifier: "skill-edit-release-notes").firstMatch
        XCTAssertTrue(edit.waitToExist(timeout: 5), "The actions menu opens.")
        XCTAssertTrue(app.menuItems["Move to docs-site"].exists && app.menuItems["Delete…"].exists, "It lists the skill's moves and Delete.")
        attachScreenshot(named: "Skills page: the JavaScript actions menu open")
        edit.click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: menu release-notes edit" }, timeout: 5), "onMenu received the item's id.")

        // Search runs onChange with the text; Rules hides the anchors and search.
        let search = reveal(js("skills-search"))
        search.click()
        search.typeText("rel")
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: search rel" }, timeout: 5), "Typing in the search ran onChange with the text.")
        reveal(pair("skills-kind-picker").js).radioButtons["Rules"].click()
        XCTAssertTrue(waitUntil({ !js("skills-tab-picker").exists && !js("skills-search").exists }, timeout: 5), "Rules hides the anchors and the search.")
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: kind rules" }, timeout: 5))
        XCTAssertTrue(native("native-skills-tab-picker").exists, "The native page stays on Skills.")
        attachScreenshot(named: "Skills page: JavaScript on Rules, native on Skills")
        reveal(pair("skills-kind-picker").js).radioButtons["Skills"].click()
        XCTAssertTrue(js("skills-tab-picker").waitToExist(timeout: 5))

        // Back closes the JavaScript page; the Skills button opens it again.
        reveal(js("skills-back-button")).click()
        XCTAssertTrue(waitUntil({ !pair("skills-page").js.exists }, timeout: 5), "Back closed the JavaScript page.")
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: back" }, timeout: 5))
        XCTAssertTrue(pair("skills-page").native.exists, "The native page stays open.")
        reveal(js("open-skills-button")).click()
        XCTAssertTrue(pair("skills-page").js.waitToExist(timeout: 5), "The Skills button opened the page again.")
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: open" }, timeout: 5))
        XCTAssertEqual(pluginText(native("native-last-action")), "Last: done selecting", "The native page keeps its own state.")
        attachScreenshot(named: "Skills page: the Skills button reopened the JavaScript page")
    }
    // case-contract: test_plugin_repository_chips_renders_from_atoms_like_native | The Plugin Catalog's Repository Chips page shows the task header's repository chips and the Add repository picker their GitHub button opens, composed in JavaScript from atoms beside the native SwiftUI chips and picker the task header uses, built from the same atoms and sample models. Both show a capsule chip per repository however many worktrees it has (the branch icon and its name, never a branch, then right of the name a link per pull request of all its worktrees: its number colored by state, #425 open on backend) carrying a 20-point circular remove badge on its top trailing corner, the first two chips (the sample's maxVisible) then a +2 capsule button labelled 2 more repositories whose popover lists the other chips (mre and packer), the 28-point circular GitHub button labelled Add repository with a 12-point plus badge at its bottom trailing corner, and the picker: Suggestions from the suggestion folder with its Change… button, the search with the saved repositories' placeholder, the Recent header and one row per recent repository (its name and path) with the first highlighted, in a 280-point list that stops growing at 180 points and scrolls, each at the same size in both, and the JavaScript tree uses only atoms (Overlay, Panel, Stack, Text, Icon, Button, Link, Spacer, Popover, TextField, Scroll) with the task header's identifiers. Typing in the JavaScript search runs onChange (Last: search pla); Down and Up run onArrow (Last: down, then Last: up) and move the highlight while the native picker's highlight stays put; Return runs onSubmit with the highlighted row (Last: submit mobile-app) and closes the picker; the GitHub button shows it again (Last: open picker) and hides it (Last: close picker); clicking a row runs its onPress (Last: select Website); Change… runs its handler (Last: choose folder); clicking a chip runs its onPress (Last: edit backend) without re-rendering the other chip; and its remove badge removes it (Last: remove backend) while the native chips keep theirs. The chip of a repository with two worktrees (Playhouse) shows only its name, at the same size in both, and its actions name the repository: clicking it runs Last: edit Playhouse, and its remove badge, whose help says it removes Playhouse and its 2 worktrees, removes the chip (Last: remove Playhouse). The +2 button opens its list (Last: open more), and pressing it again or Escape closes it (Last: close more); a listed chip acts like the others, clicking it runs Last: edit mre and closes the list, and removing a chip in the row brings the next one out of the list. A chip raises no onChange, so sending it one is refused as invalid_argument.
    func test_plugin_repository_chips_renders_from_atoms_like_native() throws {
        launchApp(defaultParent: fixture.parent.path)
        clickPluginsMenuItem("Plugin Catalog")
        let example = catalogSidebarRow("plugin-catalog-repository-chips")
        XCTAssertTrue(example.waitToExist(timeout: 15), "Plugins ▸ Plugin Catalog lists the Repository Chips example.")
        example.click()
        let jsSide = element("plugin-catalog-js-repository-chips")
        let nativeSide = element("plugin-catalog-native-repository-chips")
        XCTAssertTrue(jsSide.waitToExist(timeout: 10), "The page shows the JavaScript chips and picker.")
        XCTAssertTrue(nativeSide.waitToExist(timeout: 10), "The page shows the native chips and picker.")
        XCTAssertFalse(element("plugin-error").exists, "The JavaScript page renders without errors.")
        XCTAssertFalse(element("plugin-node-error").exists, "Every node on the JavaScript page has a registered atom.")

        func js(_ identifier: String) -> XCUIElement {
            jsSide.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func native(_ identifier: String) -> XCUIElement {
            nativeSide.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func pair(_ identifier: String) -> (js: XCUIElement, native: XCUIElement) {
            (js(identifier), native("native-\(identifier)"))
        }
        func assertSameSize(_ identifier: String) {
            let (js, native) = pair(identifier)
            XCTAssertTrue(js.waitToExist(timeout: 10), "The JavaScript side has \(identifier).")
            XCTAssertTrue(native.waitToExist(timeout: 10), "The native side has \(identifier).")
            XCTAssertEqual(js.frame.width, native.frame.width, accuracy: 1, "\(identifier) has the same width in both.")
            XCTAssertEqual(js.frame.height, native.frame.height, accuracy: 1, "\(identifier) has the same height in both.")
        }
        let commit = jsSide.descendants(matching: .any).matching(identifier: "plugin-last-commit").firstMatch
        let lastAction = js("js-last-action")
        let nativeLastAction = native("native-last-action")

        for identifier in ["conversation-repository-badge-backend", "remove-conversation-repository-backend", "conversation-repository-badge-Playhouse",
                           "remove-conversation-repository-Playhouse", "conversation-repository-chip-Playhouse",
                           "conversation-repository-overflow-button", "add-conversation-repository-button",
                           "conversation-repository-suggestion-parent", "choose-repository-suggestion-parent-button", "conversation-repository-search",
                           "conversation-repository-recent-header", "conversation-repository-list", "conversation-repository-recent-mre",
                           "conversation-repository-recent-mobile-app", "conversation-repository-recent-Website",
                           "conversation-repository-chip-backend", "task-header-pr-link-425"] {
            assertSameSize(identifier)
        }
        // The chip links its worktree's pull request right of the repository name, inside the capsule.
        for (capsule, badge, link) in [(js("conversation-repository-chip-backend"), js("conversation-repository-badge-backend"), js("task-header-pr-link-425")),
                                       (native("native-conversation-repository-chip-backend"), native("native-conversation-repository-badge-backend"), native("native-task-header-pr-link-425"))] {
            XCTAssertEqual(link.label, "Pull request #425", "The link names its pull request.")
            XCTAssertEqual(link.value as? String, "open", "The link reads its state.")
            XCTAssertGreaterThanOrEqual(link.frame.minX, badge.frame.maxX - 1, "The pull request sits right of the repository name.")
            XCTAssertTrue(capsule.frame.insetBy(dx: -1, dy: -1).contains(link.frame), "The pull request sits inside the chip.")
            XCTAssertTrue(capsule.frame.insetBy(dx: -1, dy: -1).contains(badge.frame), "The chip holds the name too.")
            assertPullRequestNumberColor(link, state: "open")
        }
        XCTAssertLessThan(colorDistance(inkColor(of: js("task-header-pr-link-425")), inkColor(of: native("native-task-header-pr-link-425"))), 0.08,
                          "Both chips color the number alike.")
        attachElementScreenshot(js("conversation-repository-chip-backend"), named: "Repository chips: the JavaScript chip with its pull request link")
        attachElementScreenshot(native("native-conversation-repository-chip-backend"), named: "Repository chips: the native chip with its pull request link")
        // The picker is the panel's only child, so the two share one accessibility element: the panel's.
        let jsPicker = js("js-repository-picker-panel")
        let nativePicker = native("native-repository-picker-panel")
        XCTAssertEqual(jsPicker.frame.size, nativePicker.frame.size, "The picker is the same size in both.")
        XCTAssertEqual(jsPicker.frame.width, 304, accuracy: 1, "The picker is 304 points wide: a 280-point column inside 12 points of padding.")
        // The chip and its remove badge, as the header's own chips are checked.
        let chip = js("conversation-repository-badge-backend")
        let remove = js("remove-conversation-repository-backend")
        XCTAssertGreaterThanOrEqual(chip.frame.height, 28, "A chip is prominent.")
        XCTAssertEqual(remove.frame.width, 20, accuracy: 1, "The remove badge is a 20-point circle.")
        XCTAssertEqual(remove.frame.height, 20, accuracy: 1)
        XCTAssertGreaterThan(remove.frame.midX, chip.frame.midX, "The remove badge sits on the chip's trailing corner.")
        XCTAssertLessThan(remove.frame.midY, chip.frame.midY, "The remove badge sits on the chip's top corner.")
        XCTAssertEqual(remove.label, "Remove backend")
        let add = pair("add-conversation-repository-button")
        XCTAssertEqual(add.js.frame.width, 28, accuracy: 1, "The GitHub button is a 28-point circle.")
        XCTAssertEqual(add.js.frame.height, 28, accuracy: 1)
        XCTAssertEqual(add.js.label, "Add repository")
        XCTAssertLessThanOrEqual(add.js.frame.maxX, jsSide.frame.maxX + 1, "The chips, +2 and + fit the column untruncated: \(add.js.frame) in \(jsSide.frame)")
        XCTAssertEqual(add.native.label, "Add repository")
        for button in [add.js, add.native] {
            let width = try XCTUnwrap(inkWidth(of: button.screenshot().image, pointWidth: button.frame.width, threshold: 0.9))
            XCTAssertGreaterThan(width, 17, "The GitHub mark and trailing plus together span more than the 16-point icon.")
        }
        attachAppWindowScreenshot(named: "GitHub Add repository buttons in the catalog")
        attachElementScreenshot(add.native, named: "GitHub Add repository button with plus badge")
        XCTAssertEqual(pluginText(js("conversation-repository-suggestion-parent")), "Suggestions from /Users/demo/git")
        XCTAssertEqual(js("conversation-repository-search").placeholderValue, "backend, Playhouse ↵", "The search shows the saved repositories.")
        XCTAssertEqual(pair("conversation-repository-list").js.frame.height, 180, accuracy: 1, "Five rows would be 210 points; the list stops at 180.")
        XCTAssertEqual(pair("conversation-repository-list").js.frame.width, 280, accuracy: 1)
        // A row is one button whose label joins its name and the path under it.
        for row in [js("conversation-repository-recent-mobile-app"), native("native-conversation-repository-recent-mobile-app")] {
            XCTAssertEqual(row.label, "mobile-app, /Users/demo/git/mobile-app", "A row shows its path under its name.")
        }
        attachScreenshot(named: "Repository chips: JavaScript beside native, the picker on Recent")
        // Five rows don't fit in 180 points: the last is below the fold until the list scrolls.
        // Every row and its buttons carry a help tooltip. One that opens while a wheel scroll is
        // under way swallows the rest of it (seen in the screen recording: the list stopped with
        // its last row half shown), and the scrolls move the pointer onto the rows, where a slow
        // run leaves it long enough for one to open. So each scroll starts with the pointer
        // hovered off the rows, which closes any tooltip.
        let hoverOffRows = { self.app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).hover() }
        func reached(_ last: XCUIElement, in list: XCUIElement) -> Bool { last.frame.maxY <= list.frame.maxY + 1 && last.isHittable }
        for (list, last) in [(js("conversation-repository-list"), js("conversation-repository-recent-dotfiles")),
                             (native("native-conversation-repository-list"), native("native-conversation-repository-recent-dotfiles"))] {
            XCTAssertTrue(last.waitToExist(timeout: 5))
            XCTAssertGreaterThan(last.frame.maxY, list.frame.maxY + 1, "The last row starts below the list's bottom edge.")
            let restingMaxY = last.frame.maxY
            hoverOffRows()
            list.scroll(byDeltaX: 0, deltaY: -200)
            XCTAssertTrue(waitUntil({ last.frame.maxY < restingMaxY - 1 }, timeout: 5), "The wheel scroll over the list moves it.")
            // A tooltip that opened anyway cut that scroll short: scroll on from where it stopped.
            for _ in 0..<2 {
                guard !waitUntil({ reached(last, in: list) }, timeout: 2) else { break }
                hoverOffRows()
                list.scroll(byDeltaX: 0, deltaY: -200)
            }
            XCTAssertTrue(waitUntil({ reached(last, in: list) }, timeout: 5), "Scrolling the list reaches its last row.")
            XCTAssertEqual(list.frame.height, 180, accuracy: 1, "Scrolling leaves the list 180 points tall.")
            hoverOffRows()
            list.scroll(byDeltaX: 0, deltaY: 200)
            // The next list's wheel scroll starts only once this one has come to rest at the top.
            XCTAssertTrue(waitUntil({ last.frame.maxY > list.frame.maxY + 1 }, timeout: 5), "Scrolling back up hides the last row again.")
            XCTAssertTrue(waitForStableFrame(last), "The list comes to rest after scrolling back up.")
        }
        attachScreenshot(named: "Repository chips: the picker lists scrolled back to the top")

        // The search: typing runs onChange, the arrows run onArrow, Return runs onSubmit.
        let search = js("conversation-repository-search")
        search.click()
        search.typeText("pla")
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: search pla" }, timeout: 5), "Typing in the search ran onChange with the text.")
        search.typeKey("a", modifierFlags: .command)
        search.typeKey(XCUIKeyboardKey.delete.rawValue, modifierFlags: [])
        XCTAssertTrue(waitUntil({ (search.value as? String ?? "") == "" }, timeout: 5), "The search is empty again, so the recent rows show.")
        search.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: down" }, timeout: 5), "Down ran onArrow.")
        search.typeKey(.downArrow, modifierFlags: [])
        search.typeKey(.upArrow, modifierFlags: [])
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: up" }, timeout: 5), "Up ran onArrow.")
        XCTAssertTrue(waitUntil({ self.pluginText(commit).contains("update") }, timeout: 5), "Moving the highlight updated the rows' panels: \(pluginText(commit))")
        attachScreenshot(named: "Repository chips: the JavaScript highlight moved to mobile-app")
        search.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: submit mobile-app" }, timeout: 5), "Return added the highlighted row.")
        XCTAssertTrue(waitUntil({ !jsPicker.exists }, timeout: 5), "Adding closed the JavaScript picker.")
        XCTAssertTrue(nativePicker.exists, "The native picker stays open.")
        // The native highlight never moved: its Return adds the first row.
        let nativeSearch = native("native-conversation-repository-search")
        nativeSearch.click()
        nativeSearch.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitUntil({ self.pluginText(nativeLastAction) == "Last: submit mre" }, timeout: 5), "The native picker keeps its own highlight.")
        XCTAssertTrue(waitUntil({ !nativePicker.exists }, timeout: 5))

        // The + button shows and hides the picker.
        js("add-conversation-repository-button").click()
        XCTAssertTrue(jsPicker.waitToExist(timeout: 5), "The + button showed the picker again.")
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: open picker" }, timeout: 5))
        js("add-conversation-repository-button").click()
        XCTAssertTrue(waitUntil({ !jsPicker.exists && self.pluginText(lastAction) == "Last: close picker" }, timeout: 5),
                      "The + button hid the picker.")
        js("add-conversation-repository-button").click()
        XCTAssertTrue(js("conversation-repository-recent-Website").waitToExist(timeout: 5))
        js("conversation-repository-recent-Website").click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: select Website" }, timeout: 5), "Clicking a row ran its onPress.")
        js("add-conversation-repository-button").click()
        XCTAssertTrue(js("choose-repository-suggestion-parent-button").waitToExist(timeout: 5))
        js("choose-repository-suggestion-parent-button").click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: choose folder" }, timeout: 5), "Change… ran its handler.")

        // The +2 button lists the other chips in a popover; a listed chip acts like the others.
        let jsOverflow = js("conversation-repository-overflow-button")
        XCTAssertEqual(jsOverflow.label, "2 more repositories")
        XCTAssertEqual(jsOverflow.frame.height, 28, accuracy: 1, "The +2 capsule is as tall as a chip: \(jsOverflow.frame)")
        XCTAssertLessThan(jsOverflow.frame.width, 60, "The +2 capsule hugs its count: \(jsOverflow.frame)")
        jsOverflow.click()
        let jsListed = element("conversation-repository-badge-mre")
        XCTAssertTrue(jsListed.waitToExist(timeout: 5), "The JavaScript +2 lists mre.")
        XCTAssertTrue(element("conversation-repository-badge-packer").exists)
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: open more" }, timeout: 5))
        attachElementScreenshot(app.popovers.firstMatch, named: "Repository chips: the JavaScript +2 button's list")
        jsListed.click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: edit mre" && !jsListed.exists }, timeout: 5),
                      "A listed chip runs its onPress and closes the list.")
        jsOverflow.click()
        XCTAssertTrue(jsListed.waitToExist(timeout: 5))
        jsOverflow.click()
        XCTAssertTrue(waitUntil({ !jsListed.exists && self.pluginText(lastAction) == "Last: close more" }, timeout: 5), "Pressing +2 again closes the list.")
        jsOverflow.click()
        XCTAssertTrue(jsListed.waitToExist(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil({ !jsListed.exists && self.pluginText(lastAction) == "Last: close more" }, timeout: 5), "Escape runs onDismiss and closes the list.")

        // A chip opens its settings; its remove badge removes it.
        chip.click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: edit backend" }, timeout: 5), "Clicking a chip ran its onPress.")
        XCTAssertTrue(waitUntil({ self.pluginText(commit).contains(": text → node ") }, timeout: 5), "Clicking a chip re-rendered no chip: \(pluginText(commit))")
        remove.click()
        XCTAssertTrue(waitUntil({ !js("conversation-repository-badge-backend").exists }, timeout: 5), "The remove badge removed its chip.")
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: remove backend" }, timeout: 5))
        XCTAssertTrue(js("conversation-repository-badge-Playhouse").exists)
        XCTAssertTrue(js("conversation-repository-badge-mre").waitToExist(timeout: 5), "Removing a chip in the row brings the next one out of the list.")
        XCTAssertTrue(waitUntil({ js("conversation-repository-overflow-button").label == "1 more repository" }, timeout: 5))
        XCTAssertTrue(native("native-conversation-repository-badge-backend").exists, "The native chips keep theirs.")
        XCTAssertFalse(native("native-conversation-repository-badge-mre").exists, "The native mre chip stays behind +2.")
        attachScreenshot(named: "Repository chips: the JavaScript backend chip removed, native kept")

        // A repository with two worktrees: one chip with only its name, its actions naming the repository.
        let worktreeChip = pair("conversation-repository-badge-Playhouse")
        for side in [worktreeChip.js, worktreeChip.native] {
            XCTAssertEqual(side.label, "Playhouse", "The chip names no branch.")
        }
        XCTAssertEqual(worktreeChip.js.frame.height, worktreeChip.native.frame.height, accuracy: 1)
        XCTAssertEqual(worktreeChip.js.frame.width, worktreeChip.native.frame.width, accuracy: 1)
        attachElementScreenshot(native("native-conversation-repository-chip-Playhouse"), named: "Repository chips: one native chip for Playhouse's two worktrees")
        worktreeChip.js.click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastAction) == "Last: edit Playhouse" }, timeout: 5), "The repository's chip ran its onPress.")

        // The +N button lists the other chips in a popover; a listed chip acts like the others.
        let nativeOverflow = native("native-conversation-repository-overflow-button")
        XCTAssertEqual(nativeOverflow.label, "2 more repositories")
        nativeOverflow.click()
        let nativeListed = element("native-conversation-repository-badge-packer")
        XCTAssertTrue(nativeListed.waitToExist(timeout: 5), "The native +2 lists the other chips.")
        XCTAssertTrue(element("native-conversation-repository-badge-mre").exists)
        XCTAssertTrue(waitUntil({ self.pluginText(nativeLastAction) == "Last: open more" }, timeout: 5))
        attachScreenshot(named: "Repository chips: the native +2 button's list of the other chips")
        attachElementScreenshot(app.popovers.firstMatch, named: "Repository chips: the chips past maxVisible, listed by +2")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil({ !nativeListed.exists && self.pluginText(nativeLastAction) == "Last: close more" }, timeout: 5), "Escape closes the list.")
        js("remove-conversation-repository-Playhouse").click()
        XCTAssertTrue(waitUntil({ !worktreeChip.js.exists && self.pluginText(lastAction) == "Last: remove Playhouse" }, timeout: 5),
                      "The remove badge removed the repository's chip.")
        XCTAssertTrue(js("conversation-repository-badge-packer").waitToExist(timeout: 5), "With two chips left the list empties into the row.")
        XCTAssertFalse(js("conversation-repository-overflow-button").exists)
        XCTAssertTrue(worktreeChip.native.exists, "The native chips keep theirs.")
    }
    // case-contract: test_plugin_composer_renders_from_atoms_like_native | The Plugin Catalog's Composer page shows the conversation composer's box composed in JavaScript from atoms above the native SwiftUI box the conversation uses, built from the same atoms and sample data, each as wide as the page's 764-point column and with the composer's identifiers (the native side prefixed native-), and the JavaScript tree uses only atoms (Panel, Stack, Editor, Button, Icon, Menu, Spacer, Popover, Text, Divider, StepSlider). Both show the editor with its message placeholder, the attach button (a Button labelled Attach files with the paperclip icon), the Skills button (the plain Button atom with the sparkles icon, labelled Skills), the Plan button (labelled Plan mode, the lightbulb.max icon), the Optimized context button right after it (labelled Optimized context, the gauge with a curved arrow icon) and the Goal button (labelled Goal, the GoalIcon asset), all Off with no highlight, the Claude provider menu, the Sonnet 5.5 model button with its Medium effort, the schedule button and a send button that is disabled while the draft is empty, each at the same size in both. Typing in the JavaScript editor runs onChange (Last: edit) and enables Send, Send runs its handler (Last: send followed by the draft) and clears the editor, and the native editor keeps its own text. The attach button runs onPress (Last: attach). The Optimized context button runs onPress (Last: optimized context on), reads On with an orange highlight and icon while Plan and Goal stay off, and pressing it again turns it off (Last: optimized context off). The Plan button runs onPress (Last: plan on), reads On with an orange highlight and icon and shows the Start Implementing button, and pressing it again turns Plan off (Last: plan off) and hides Start Implementing; the Goal button (Last: goal on) reads On with an orange highlight and shows the goal placeholder, and turning Plan on turns Goal off and turning Goal on turns Plan off, so the two are never on together; choosing Codex in the provider menu runs onMenu (Last: provider codex) and shows its title. The model button runs onPress and opens its popover (Last: model picker open) listing the models with the current one checked and the effort slider; choosing a model runs onPress (Last: model claude-opus-5-5), checks it instead and changes the button's model name, moving the effort slider to its last step runs onChange with that effort's value (Last: effort xhigh) and changes the button's effort to Extra High, and Escape runs onDismiss (Last: model picker closed). The schedule button opens its popover (Last: schedule open), whose content stays native. The conversation's own composer is this box: with Debug ▸ Highlight Native Atoms on, a task's composer shows its editor as an Editor atom, its model button in a Popover atom and its provider menu as a Menu atom, with its attach, Skills, Plan, provider, model and send identifiers, and turning the highlight on or off keeps the task open. A Popover shows the children after its first (its anchor) in the popover, so one with only an anchor is valid.
    func test_plugin_composer_renders_from_atoms_like_native() throws {
        executionTimeAllowance = 300 // It checks every control of two composers side by side, then toggles and sends in both.
        launchApp(defaultParent: fixture.parent.path)
        // A task's conversation composes its composer box from atoms: with Highlight
        // Native Atoms on, its editor is an Editor atom and its model button sits in a Popover atom.
        _ = try runCLI(["task", "create", "--title", "Atom composer", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        openTask(named: "Atom composer")
        let conversationEditor = element("message-composer")
        XCTAssertTrue(conversationEditor.waitToExist(timeout: 15), "The conversation shows its composer.")
        clickDebugHighlightNativeAtoms()
        let highlight = NSPredicate(format: "identifier IN %@", ["atom-highlight-container", "atom-highlight-leaf"])
        func outlines(_ atom: String) -> XCUIElementQuery {
            element("chat-composer").descendants(matching: .any).matching(highlight).matching(NSPredicate(format: "label == %@", atom))
        }
        XCTAssertTrue(app.descendants(matching: .any).matching(highlight).firstMatch.waitToExist(timeout: 5), "The highlight outlines the window's atoms.")
        XCTAssertTrue(element("task-view-title").exists && conversationEditor.exists, "Turning the highlight on keeps the task open.")
        XCTAssertTrue(waitUntil({ outlines("Editor").count == 1 }, timeout: 5), "The conversation's editor is the Editor atom.")
        XCTAssertEqual(outlines("Editor").firstMatch.identifier, "atom-highlight-leaf")
        XCTAssertGreaterThanOrEqual(outlines("Popover").count, 1, "The model button sits in a Popover atom.")
        XCTAssertEqual(outlines("Popover").firstMatch.identifier, "atom-highlight-container")
        XCTAssertTrue(outlines("Menu").count >= 1, "The provider menu is a Menu atom.")
        for identifier in ["message-composer-scroll-view", "composer-attach-button", "open-skills-button", "conversation-plan-button", "conversation-provider-menu", "model-picker-menu", "send-message-button"] {
            XCTAssertTrue(element(identifier).exists, "The conversation's composer keeps \(identifier).")
        }
        attachScreenshot(named: "Composer: the conversation's composer outlined as atoms")
        clickDebugHighlightNativeAtoms()
        XCTAssertTrue(waitUntil({ outlines("Editor").count == 0 }, timeout: 5))
        XCTAssertTrue(element("task-view-title").exists && conversationEditor.exists, "Turning the highlight off keeps the task open.")

        // A Popover shows the children after its anchor; one with only an anchor is valid.
        let loneAnchor = dataDirectory.appendingPathComponent("plugin-lone-popover.js")
        try #"Playhouse.render(h(Popover, { isPresented: false }, h(Text, null, "Anchor")));"#.write(to: loneAnchor, atomically: true, encoding: .utf8)
        let lone = try XCTUnwrap(try runCLI(["plugin", "render", "--file", loneAnchor.path])["result"] as? [String: Any])
        XCTAssertEqual((lone["errors"] as? [String])?.count, 0, "A Popover with only an anchor renders without errors: \(lone)")

        clickPluginsMenuItem("Plugin Catalog")
        let example = catalogSidebarRow("plugin-catalog-composer")
        XCTAssertTrue(example.waitToExist(timeout: 15), "Plugins ▸ Plugin Catalog lists the Composer example.")
        example.click()
        let jsSide = element("plugin-catalog-js-composer")
        let nativeSide = element("plugin-catalog-native-composer")
        XCTAssertTrue(jsSide.waitToExist(timeout: 10), "The page shows the JavaScript composer.")
        XCTAssertTrue(nativeSide.waitToExist(timeout: 10), "The page shows the native composer.")
        XCTAssertFalse(element("plugin-error").exists, "The JavaScript composer renders without errors.")
        XCTAssertFalse(element("plugin-node-error").exists, "Every node of the JavaScript composer has a registered atom.")

        func js(_ identifier: String) -> XCUIElement {
            jsSide.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func native(_ identifier: String) -> XCUIElement {
            nativeSide.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func pair(_ identifier: String) -> (js: XCUIElement, native: XCUIElement) {
            (js(identifier), native("native-\(identifier)"))
        }
        func assertSameSize(_ identifier: String) {
            let (js, native) = pair(identifier)
            XCTAssertTrue(js.waitToExist(timeout: 10), "The JavaScript composer has \(identifier).")
            XCTAssertTrue(native.waitToExist(timeout: 10), "The native composer has \(identifier).")
            // A control that just appeared may still be settling into its layout.
            _ = waitUntil({ abs(js.frame.width - native.frame.width) <= 1 && abs(js.frame.height - native.frame.height) <= 1 }, timeout: 5)
            XCTAssertEqual(js.frame.width, native.frame.width, accuracy: 1, "\(identifier) has the same width in both.")
            XCTAssertEqual(js.frame.height, native.frame.height, accuracy: 1, "\(identifier) has the same height in both.")
        }
        let lastJS = js("js-last-action")
        let lastNative = native("native-last-action")

        for identifier in ["message-composer-scroll-view", "composer-attach-button", "open-skills-button", "conversation-plan-button",
                           "conversation-optimized-context-button", "conversation-goal-button",
                           "conversation-provider-menu", "model-picker-menu",
                           "schedule-task-button", "send-message-button"] {
            assertSameSize(identifier)
        }
        XCTAssertEqual(js("open-skills-button").label, "Skills")
        XCTAssertEqual(native("native-open-skills-button").label, "Skills")
        XCTAssertEqual(js("model-picker-menu").label, "Model: Sonnet 5.5, effort: Medium")
        XCTAssertEqual(native("native-model-picker-menu").label, "Model: Sonnet 5.5, effort: Medium")
        XCTAssertEqual(js("conversation-provider-menu").label, "Provider: Claude")
        XCTAssertFalse(js("send-message-button").isEnabled, "Send is disabled while the draft is empty.")
        XCTAssertFalse(native("native-send-message-button").isEnabled)
        XCTAssertLessThanOrEqual(jsSide.frame.maxY, nativeSide.frame.minY + 1, "The JavaScript composer sits above the native one.")
        XCTAssertTrue(jsSide.staticTexts["Message…"].exists && nativeSide.staticTexts["Message…"].exists, "Both editors show their placeholder.")
        // The box fills the 764-point column: its editor is the column less the box's 13-point padding.
        XCTAssertEqual(pair("message-composer-scroll-view").js.frame.width, 738, accuracy: 1, "The JavaScript composer is 764 points wide.")
        XCTAssertEqual(pair("message-composer-scroll-view").native.frame.width, 738, accuracy: 1, "The native composer is 764 points wide.")
        attachScreenshot(named: "Composer: JavaScript above native, both empty")

        // Typing runs onChange and enables Send; Send runs its handler and clears the editor. Each side keeps its own text.
        let jsEditor = jsSide.descendants(matching: .textView).matching(identifier: "message-composer").firstMatch
        XCTAssertTrue(jsEditor.waitToExist(timeout: 10), "The JavaScript editor is a text view.")
        jsEditor.click()
        jsEditor.typeText("hello")
        XCTAssertTrue(waitUntil({ self.pluginText(lastJS) == "Last: edit" }, timeout: 5), "Typing ran onChange.")
        XCTAssertTrue(waitUntil({ js("send-message-button").isEnabled }, timeout: 5), "A draft enables Send.")
        XCTAssertFalse(native("native-send-message-button").isEnabled, "The native composer keeps its own draft.")
        XCTAssertFalse(jsSide.staticTexts["Message…"].exists, "A draft hides the placeholder.")
        attachScreenshot(named: "Composer: text typed into the JavaScript editor")
        js("send-message-button").click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastJS) == "Last: send hello" }, timeout: 5), "Send ran its handler with the draft.")
        XCTAssertTrue(waitUntil({ jsSide.staticTexts["Message…"].exists && !js("send-message-button").isEnabled }, timeout: 5), "Send cleared the editor.")

        let nativeEditor = nativeSide.descendants(matching: .textView).matching(identifier: "native-message-composer").firstMatch
        nativeEditor.click()
        nativeEditor.typeText("hi")
        XCTAssertTrue(waitUntil({ self.pluginText(lastNative) == "Last: edit" && native("native-send-message-button").isEnabled }, timeout: 5), "The native editor ran its action too.")
        native("native-send-message-button").click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastNative) == "Last: send hi" }, timeout: 5))

        XCTAssertEqual(js("composer-attach-button").label, "Attach files")
        js("composer-attach-button").click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastJS) == "Last: attach" }, timeout: 5), "The attach button ran onPress.")

        // The Plan and Goal buttons toggle, and turning one on turns the other off.
        for (side, prefix, last) in [(jsSide, "", lastJS), (nativeSide, "native-", lastNative)] {
            func control(_ identifier: String) -> XCUIElement {
                side.descendants(matching: .any).matching(identifier: prefix + identifier).firstMatch
            }
            XCTAssertLessThanOrEqual(control("composer-attach-button").frame.maxX, control("open-skills-button").frame.minX, "\(prefix)The attach button leads the toolbar.")
            XCTAssertLessThanOrEqual(control("open-skills-button").frame.maxX, control("conversation-plan-button").frame.minX, "\(prefix)Plan follows the Skills button.")
            XCTAssertLessThanOrEqual(control("conversation-plan-button").frame.maxX, control("conversation-goal-button").frame.minX, "\(prefix)Goal follows Plan.")
            let optimized = control("conversation-optimized-context-button")
            XCTAssertLessThanOrEqual(control("conversation-plan-button").frame.maxX, optimized.frame.minX + 1, "\(prefix)Optimized context follows Plan.")
            XCTAssertLessThanOrEqual(optimized.frame.maxX, control("conversation-goal-button").frame.minX + 1, "\(prefix)Goal follows Optimized context.")
            XCTAssertEqual(optimized.label, "Optimized context")
            XCTAssertEqual(optimized.value as? String, "Off", "\(prefix)Optimized context starts off.")
            XCTAssertLessThan(orangePixelCount(in: optimized.screenshot()), 5, "\(prefix)Optimized context has no orange highlight while off.")
            optimized.click()
            XCTAssertTrue(waitUntil({ self.pluginText(last) == "Last: optimized context on" && optimized.value as? String == "On" }, timeout: 5),
                          "\(prefix)The Optimized context button turns on.")
            XCTAssertTrue(waitUntil({ self.orangePixelCount(in: optimized.screenshot()) > 20 }, timeout: 3), "\(prefix)Optimized context is highlighted orange while on.")
            XCTAssertEqual(control("conversation-plan-button").value as? String, "Off", "\(prefix)Optimized context leaves Plan off.")
            XCTAssertEqual(control("conversation-goal-button").value as? String, "Off", "\(prefix)Optimized context leaves Goal off.")
            optimized.click()
            XCTAssertTrue(waitUntil({ self.pluginText(last) == "Last: optimized context off" && optimized.value as? String == "Off" }, timeout: 5),
                          "\(prefix)Pressing Optimized context again turns it off.")
            XCTAssertEqual(control("conversation-plan-button").label, "Plan mode")
            XCTAssertEqual(control("conversation-plan-button").value as? String, "Off", "Plan starts off.")
            XCTAssertLessThan(orangePixelCount(in: control("conversation-plan-button").screenshot()), 5, "\(prefix)Plan has no orange highlight while off.")
            control("conversation-plan-button").click()
            XCTAssertTrue(waitUntil({ self.pluginText(last) == "Last: plan on" && control("conversation-plan-button").value as? String == "On" }, timeout: 5),
                          "The Plan button turns Plan mode on.")
            XCTAssertTrue(waitUntil({ self.orangePixelCount(in: control("conversation-plan-button").screenshot()) > 20 }, timeout: 3), "\(prefix)Plan is highlighted orange while on.")
            XCTAssertGreaterThan(modeBackgroundTintFraction(control("conversation-plan-button")), 0.25, "\(prefix)Plan's background is tinted orange while on.")
            XCTAssertLessThan(modeBackgroundTintFraction(control("conversation-goal-button")), 0.05, "\(prefix)Goal's background has no orange tint while off.")
            XCTAssertTrue(control("start-implementing-button").waitToExist(timeout: 5), "Plan mode shows Start Implementing.")
            control("conversation-plan-button").click()
            XCTAssertTrue(waitUntil({ self.pluginText(last) == "Last: plan off" && control("conversation-plan-button").value as? String == "Off" }, timeout: 5),
                          "Pressing Plan again turns it off.")
            XCTAssertTrue(waitUntil({ !control("start-implementing-button").exists }, timeout: 5), "Leaving Plan mode hides Start Implementing.")
            control("conversation-plan-button").click()
            XCTAssertTrue(waitUntil({ control("conversation-plan-button").value as? String == "On" }, timeout: 5))
        }
        assertSameSize("start-implementing-button")
        assertSameSize("conversation-plan-button")
        attachScreenshot(named: "Composer: Plan on in both, highlighted orange, with Start Implementing")
        attachRegionScreenshot([js("composer-attach-button"), js("conversation-goal-button")], named: "Composer: attach, Skills, Plan (on) and Goal, close up")
        js("conversation-goal-button").click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastJS) == "Last: goal on" && js("conversation-goal-button").value as? String == "On" }, timeout: 5),
                      "The Goal button turns goal entry on.")
        XCTAssertEqual(js("conversation-plan-button").value as? String, "Off", "Turning Goal on turns Plan off.")
        XCTAssertTrue(waitUntil({ self.orangePixelCount(in: js("conversation-goal-button").screenshot()) > 20 }, timeout: 3), "Goal is highlighted orange while on.")
        XCTAssertLessThan(orangePixelCount(in: js("conversation-plan-button").screenshot()), 5, "Plan loses its highlight when Goal turns on.")
        XCTAssertFalse(js("start-implementing-button").exists, "Leaving Plan mode hides Start Implementing.")
        XCTAssertTrue(jsSide.staticTexts["Set a goal to keep pursuing"].exists, "Goal shows its placeholder.")
        attachScreenshot(named: "Composer: Goal on, highlighted orange, Plan off")
        attachRegionScreenshot([js("composer-attach-button"), js("conversation-goal-button")], named: "Composer: Goal on and Plan off, close up")
        js("conversation-plan-button").click()
        XCTAssertTrue(waitUntil({ js("conversation-plan-button").value as? String == "On" && js("conversation-goal-button").value as? String == "Off" }, timeout: 5),
                      "Turning Plan on turns Goal off.")
        js("conversation-goal-button").click()
        XCTAssertTrue(waitUntil({ js("conversation-goal-button").value as? String == "On" }, timeout: 5))
        js("conversation-goal-button").click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastJS) == "Last: goal off" && js("conversation-goal-button").value as? String == "Off" }, timeout: 5),
                      "Pressing Goal again turns it off.")
        XCTAssertEqual(js("conversation-plan-button").value as? String, "Off")
        XCTAssertTrue(jsSide.staticTexts["Message…"].exists, "Leaving goal entry restores the message placeholder.")
        js("conversation-provider-menu").click()
        app.menuItems["Codex"].click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastJS) == "Last: provider codex" && js("conversation-provider-menu").label == "Provider: Codex" }, timeout: 5),
                      "Choosing Codex ran onMenu and changed the provider's title.")

        // The model popover.
        js("model-picker-menu").click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastJS) == "Last: model picker open" }, timeout: 5), "The model button ran onPress.")
        let option = app.buttons["model-option-claude-opus-5-5"]
        XCTAssertTrue(option.waitToExist(timeout: 5), "The popover lists the models.")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "model-effort-slider").firstMatch.exists, "The popover shows the effort slider.")
        // A checked model's button reads Selected; its checkmark is part of the button.
        XCTAssertEqual(app.buttons["model-option-claude-sonnet-5-5"].value as? String, "Selected", "The current model is checked.")
        XCTAssertEqual(option.value as? String, "Not selected")
        attachScreenshot(named: "Composer: the JavaScript model popover")
        chooseModelOption(option)
        XCTAssertTrue(waitUntil({ self.pluginText(lastJS) == "Last: model claude-opus-5-5" && js("model-picker-menu").label.hasPrefix("Model: Opus 5.5") }, timeout: 5),
                      "Choosing a model ran onPress and changed the model button.")
        XCTAssertTrue(waitUntil({ option.value as? String == "Selected" && self.app.buttons["model-option-claude-sonnet-5-5"].value as? String == "Not selected" }, timeout: 5),
                      "The chosen model is checked instead.")
        let slider = app.descendants(matching: .any).matching(identifier: "model-effort-slider").firstMatch
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastJS) == "Last: effort xhigh" && js("model-picker-menu").label == "Model: Opus 5.5, effort: Extra High" }, timeout: 5),
                      "Moving the slider ran onChange with the effort's value.")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil({ self.pluginText(lastJS) == "Last: model picker closed" }, timeout: 5), "Escape ran onDismiss.")
        XCTAssertFalse(option.exists, "The popover closed.")
        XCTAssertTrue(native("native-model-picker-menu").label.hasPrefix("Model: Sonnet 5.5"), "The native composer keeps its own model.")

        js("schedule-task-button").click()
        XCTAssertTrue(waitUntil({ self.pluginText(lastJS) == "Last: schedule open" }, timeout: 5), "The schedule button ran onPress.")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "schedule-hint").firstMatch.waitToExist(timeout: 5), "Its popover shows the native hint's stand-in.")
        attachScreenshot(named: "Composer: the schedule popover")
    }

    // case-contract: test_conversation_history_defers_earlier_images | A reader that asks history to defer images (--defer-images, as the app does) gets image data only for the newest turn the user started: earlier messages with images come back marked imagesDeferred with no image data, on the newest page, on an earlier --before page, where every image waits, and in the history a send returns, while plain history stays complete and never carries the mark, and the mark is never stored. conversation images returns the exact stored images of the named messages and nothing for a message without images; in a Codex conversation, whose user images Playhouse stores the same way, an earlier image is deferred the same way and read back from the store. Naming no message fails with invalid_argument and an unknown task fails with not_found. Reopening the conversation in the visible UI reads no image data until the reader scrolls up: each earlier image then loads when its message comes into view and is shown, and a turn sent afterwards from the composer keeps the loaded images without reading them again.
    func test_conversation_history_defers_earlier_images() throws {
        let claude = dataDirectory.appendingPathComponent("claude-fixture-deferred-images")
        try copyFixtureFile(at: WorkspaceFixture.root.appendingPathComponent("claude-fixture-ui"), to: claude)
        let codex = dataDirectory.appendingPathComponent("codex-fixture-image-serial-success")
        try copyFixtureFile(at: WorkspaceFixture.root.appendingPathComponent("codex-fixture-ui"), to: codex)
        for (executable, owner, contents) in [
            (claude, ".playhouse-claude-fixture-owner", "Playhouse test owns this Claude Code protocol fixture (v1).\n"),
            (codex, ".playhouse-codex-fixture-owner", "Playhouse test owns this Codex protocol fixture (v1).\n"),
        ] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            try Data(contents.utf8).write(to: dataDirectory.appendingPathComponent(owner))
        }
        claudeFixtureExecutable = claude.path
        codexFixtureExecutable = codex.path
        launchApp(defaultParent: fixture.parent.path)

        func writeImage(_ name: String, red: CGFloat, green: CGFloat, blue: CGFloat) throws -> String {
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let color = NSColor(deviceRed: red, green: green, blue: blue, alpha: 1)
            for x in 0..<48 { for y in 0..<48 { bitmap.setColor(color, atX: x, y: y) } }
            let url = dataDirectory.appendingPathComponent(name)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
            return url.path
        }
        let firstImage = try writeImage("first-turn.png", red: 0.1, green: 0.6, blue: 0.7)
        let secondImage = try writeImage("second-turn.png", red: 0.9, green: 0.5, blue: 0.1)
        func result(_ arguments: [String]) throws -> [String: Any] {
            try XCTUnwrap(try runCLI(arguments)["result"] as? [String: Any])
        }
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

        let taskID = try XCTUnwrap(try result([
            "task", "create", "--title", "Claude deferred images", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        _ = try runCLI(["conversation", "send", taskID, "--message", "Say hello.", "--image", firstImage])
        let second = try result(["conversation", "send", taskID, "--message", "Long history turn 2.", "--image", secondImage, "--defer-images"])
        let full = try result(["conversation", "history", taskID])
        let fullImageMessages = imageMessages(full)
        XCTAssertEqual(fullImageMessages.map { $0["text"] as? String }, ["Say hello.", "Long history turn 2."])
        let firstMessage = fullImageMessages[0], secondMessage = fullImageMessages[1]
        let firstID = try XCTUnwrap(firstMessage["id"] as? String), secondID = try XCTUnwrap(secondMessage["id"] as? String)
        XCTAssertTrue(fullImageMessages.allSatisfy { imageURLs($0).count == 1 && imageURLs($0)[0].hasPrefix("data:image/png;base64,") })
        XCTAssertNotEqual(imageURLs(firstMessage), imageURLs(secondMessage))
        XCTAssertTrue(messages(full).allSatisfy { $0["imagesDeferred"] == nil }, "Plain history is complete and unmarked.")

        func assertFirstDeferred(_ history: [String: Any], _ context: String) {
            XCTAssertEqual(imageStates(history), ["\(firstID):0:true", "\(secondID):1:false"], context)
            XCTAssertEqual(imageMessages(history).last.map { $0 as NSDictionary }, secondMessage as NSDictionary,
                           "\(context): the newest turn keeps its image and is not marked.")
        }
        assertFirstDeferred(second, "The history a send returns defers the earlier turn's image")
        let deferred = try result(["conversation", "history", taskID, "--defer-images"])
        assertFirstDeferred(deferred, "Complete history defers the earlier turn's image")
        func withoutImages(_ history: [String: Any]) -> NSArray {
            messages(history).map { message -> [String: Any] in
                var message = message
                message["imageDataURLs"] = [String]()
                message["imagesDeferred"] = nil
                return message
            } as NSArray
        }
        XCTAssertEqual(withoutImages(deferred), withoutImages(full), "Deferring changes nothing but the image data.")
        let page = try result(["conversation", "history", taskID, "--limit", "80", "--defer-images"])
        assertFirstDeferred(page, "The newest page defers the earlier turn's image")
        XCTAssertEqual(page["earlierMessageCount"] as? Int, 0)
        let newestRead = try XCTUnwrap(try reads("conversation.history.read", taskID: taskID).last)
        XCTAssertEqual(["source", "deferredImageMessageCount", "hydratedImageMessageCount"].map { newestRead[$0] as? String }, ["stored-page", "1", "1"])
        let earlier = try result(["conversation", "history", taskID, "--limit", "80", "--before", secondID, "--defer-images"])
        XCTAssertEqual(imageStates(earlier), ["\(firstID):0:true"], "An earlier page defers every image it holds.")
        let earlierRead = try XCTUnwrap(try reads("conversation.history.read", taskID: taskID).last)
        XCTAssertEqual(["deferredImageMessageCount", "hydratedImageMessageCount"].map { earlierRead[$0] as? String }, ["1", "0"])
        let plainReadCount = try reads("conversation.history.read", taskID: taskID).count
        _ = try result(["conversation", "history", taskID, "--limit", "80"])
        let plainRead = try reads("conversation.history.read", taskID: taskID)[plainReadCount]
        XCTAssertEqual(["deferredImageMessageCount", "hydratedImageMessageCount"].map { plainRead[$0] as? String }, ["0", "2"])

        let imageless = try XCTUnwrap(messages(full).first { $0["role"] as? String == "assistant" }?["id"] as? String)
        func images(_ arguments: [String]) throws -> [[String: Any]] {
            try XCTUnwrap(try runCLI(["conversation", "images"] + arguments)["result"] as? [[String: Any]])
        }
        let read = try images([taskID, "--message", secondID, "--message", imageless, "--message", firstID])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: read.map { ($0["id"] as? String ?? "", imageURLs($0)) }),
                       [firstID: imageURLs(firstMessage), secondID: imageURLs(secondMessage)],
                       "The named messages' exact images are returned, and nothing for a message without images.")
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: read.map { ($0["id"] as? String ?? "", $0["turnID"] as? String) }),
                       [firstID: firstMessage["turnID"] as? String, secondID: secondMessage["turnID"] as? String])
        let imagesRead = try XCTUnwrap(try reads("conversation.images.read", taskID: taskID).last)
        XCTAssertEqual(["requestedMessageCount", "returnedMessageCount"].map { imagesRead[$0] as? String }, ["3", "2"])
        XCTAssertEqual(try images([taskID, "--message", imageless, "--message", "no-such-message"]).count, 0)
        assertCLIError(try runCLI(["conversation", "images", taskID], expectedStatus: 2), code: "invalid_argument")
        assertCLIError(try runCLI(["conversation", "images", UUID().uuidString, "--message", firstID], expectedStatus: 3), code: "not_found")

        let third = try result(["conversation", "send", taskID, "--message", "Say hello.", "--defer-images"])
        XCTAssertEqual(imageStates(third), ["\(firstID):0:true", "\(secondID):0:true"], "Once a later turn starts, both earlier images are deferred.")
        XCTAssertEqual(try reads("conversation.history.read", taskID: taskID).last?["deferredImageMessageCount"] as? String, "2")
        let payloads = try conversationRows("SELECT payload FROM conversation_messages WHERE task_id = '\(taskID.uppercased())'").compactMap { $0[0] }
        XCTAssertFalse(payloads.isEmpty)
        XCTAssertFalse(payloads.contains { $0.contains("imagesDeferred") }, "The mark describes one read and is never stored.")
        let resumed = try result(["conversation", "history", taskID])
        XCTAssertEqual(imageMessages(resumed) as NSArray, [firstMessage, secondMessage] as NSArray, "Plain history still carries every image after deferred reads.")

        // A Codex user's images are stored by Playhouse too, so a deferred one is read back from the store.
        let codexTask = try XCTUnwrap(try result([
            "task", "create", "--title", "Codex deferred images", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "codex",
        ])["id"] as? String)
        _ = try runCLI(["conversation", "send", codexTask, "--image", firstImage])
        _ = try runCLI(["conversation", "send", codexTask, "--message", "Continue using the earlier image as context."])
        let codexImageMessages = imageMessages(try result(["conversation", "history", codexTask]))
        XCTAssertEqual(codexImageMessages.map { $0["role"] as? String }, ["user"])
        let codexImageID = try XCTUnwrap(codexImageMessages.first?["id"] as? String)
        func codexImageRead() throws -> [String?] {
            let codexImages = try images([codexTask, "--message", codexImageID])
            XCTAssertEqual(codexImages.map { $0["id"] as? String }, [codexImageID])
            XCTAssertEqual(codexImages.first.map(imageURLs), codexImageMessages.first.map(imageURLs))
            let read = try XCTUnwrap(try reads("conversation.images.read", taskID: codexTask).last)
            return ["returnedMessageCount"].map { read[$0] as? String }
        }
        XCTAssertEqual(imageStates(try result(["conversation", "history", codexTask, "--defer-images"])), ["\(codexImageID):0:true"],
                       "A Codex thread's earlier image is deferred too.")
        XCTAssertEqual(try codexImageRead(), ["1"], "A Codex image is read from Playhouse's store.")
        let storedCodexImages = try conversationRows("SELECT image_data_urls FROM conversation_messages WHERE task_id = '\(codexTask.uppercased())' AND id = '\(codexImageID)'")
        XCTAssertEqual(storedCodexImages.count, 1, "A Codex user image is stored with its message.")
        XCTAssertNotNil(storedCodexImages.first?[0])

        // The app defers images itself: opening the conversation reads none of the earlier ones.
        let latestQuestionID = try XCTUnwrap(messages(third).last {
            $0["role"] as? String == "user" && $0["text"] as? String == "Say hello."
        }?["id"] as? String)
        let historyReadsBeforeOpen = try reads("conversation.history.read", taskID: taskID).count
        let imageReadsBeforeOpen = try reads("conversation.images.read", taskID: taskID).count
        func imageReadsSinceOpen() -> [[String: Any]] {
            Array(((try? reads("conversation.images.read", taskID: taskID)) ?? []).dropFirst(imageReadsBeforeOpen))
        }
        openTask(named: "Claude deferred images")
        let scrollView = element("conversation-scroll-view")
        let latestQuestion = element("user-message-\(latestQuestionID)")
        XCTAssertTrue(waitUntil({ latestQuestion.exists && latestQuestion.isHittable }, timeout: 20), "The latest question is visible on open.")
        XCTAssertTrue(waitUntil({
            ((try? reads("conversation.history.read", taskID: taskID)) ?? []).dropFirst(historyReadsBeforeOpen).contains {
                $0["deferredImageMessageCount"] as? String == "2" && $0["hydratedImageMessageCount"] as? String == "0"
            }
        }, timeout: 10), "Opening reads the newest page with both earlier images deferred.")
        let firstChatImage = element("chat-image-\(firstID)-0")
        let secondChatImage = element("chat-image-\(secondID)-0")
        XCTAssertFalse(firstChatImage.exists || secondChatImage.exists, "No earlier image is shown before the reader scrolls up.")
        XCTAssertEqual(imageReadsSinceOpen().count, 0, "Opening the conversation reads no deferred image data.")
        attachScreenshot(named: "Deferred images: conversation opens on the latest turn without reading earlier images")

        func isVisible(_ candidate: XCUIElement) -> Bool {
            renderedFrame(candidate).map { scrollView.frame.intersects($0) } ?? false
        }
        func scrollUp(until condition: () -> Bool) {
            for _ in 0..<60 {
                guard !condition() else { break }
                scrollView.scroll(byDeltaX: 0, deltaY: 400)
                _ = waitUntil(condition, timeout: 1)
            }
        }
        XCTAssertEqual(imageReadsSinceOpen().count, 0, "No image data is read while the reader stays on the latest turn.")
        scrollUp(until: { isVisible(secondChatImage) })
        XCTAssertTrue(waitUntil({ isVisible(secondChatImage) }, timeout: 10), "The second turn's image loads once its message scrolls into view.")
        XCTAssertFalse(element("deferred-chat-image-\(secondID)").exists, "The loaded image replaces its placeholder.")
        attachScreenshot(named: "Deferred images: the second turn's image loaded on scroll")
        scrollUp(until: { isVisible(firstChatImage) })
        XCTAssertTrue(waitUntil({ isVisible(firstChatImage) }, timeout: 10), "The first turn's image loads once its message scrolls into view.")
        attachScreenshot(named: "Deferred images: the first turn's image loaded on scroll")
        let loaded = imageReadsSinceOpen()
        XCTAssertEqual(loaded.compactMap { Int($0["returnedMessageCount"] as? String ?? "") }.reduce(0, +), 2,
                       "Each earlier image is read once, when its message comes into view.")

        // A turn sent from the composer brings back history with the images deferred again; the loaded ones stay.
        let historyReadsBeforeSend = try reads("conversation.history.read", taskID: taskID).count
        let composer = element("message-composer")
        XCTAssertTrue(waitUntil({ composer.exists && composer.isHittable }, timeout: 10))
        composer.click()
        composer.typeText("Say hello again.")
        element("send-message-button").click()
        func sentTurnAnswered() -> Bool {
            guard let history = try? result(["conversation", "history", taskID]) else { return false }
            let ordinary = ordinaryMessages(messages(history))
            return ordinary.dropLast().last?["text"] as? String == "Say hello again." && ordinary.last?["role"] as? String == "assistant"
        }
        XCTAssertTrue(waitUntil({ sentTurnAnswered() && self.noTurnIsRunning() }, timeout: 60), "The new turn and its status nudges should finish.")
        // The test's own polls read complete history without a limit; only the window reads the newest 80.
        XCTAssertTrue(waitUntil({
            ((try? reads("conversation.history.read", taskID: taskID)) ?? []).dropFirst(historyReadsBeforeSend).contains {
                $0["messageLimit"] as? String == "80" && $0["deferredImageMessageCount"] as? String == "2"
                    && $0["hydratedImageMessageCount"] as? String == "0"
            }
        }, timeout: 10), "The history the window receives for the completed turn defers the earlier images again.")
        XCTAssertFalse(try reads("conversation.history.read", taskID: taskID).dropFirst(historyReadsBeforeSend).contains {
            $0["messageLimit"] as? String == "80" && $0["hydratedImageMessageCount"] as? String != "0"
        }, "No history the window receives after the send carries earlier image data.")
        scrollUp(until: { isVisible(secondChatImage) })
        XCTAssertTrue(waitUntil({ isVisible(secondChatImage) }, timeout: 10), "The second turn's image stays loaded after a later turn.")
        scrollUp(until: { isVisible(firstChatImage) })
        XCTAssertTrue(waitUntil({ isVisible(firstChatImage) }, timeout: 10), "The first turn's image stays loaded after a later turn.")
        XCTAssertEqual(imageReadsSinceOpen().count, loaded.count, "Images already loaded are not read again after a later turn.")
        attachScreenshot(named: "Deferred images: loaded images kept after a later turn")
    }

    // case-contract: test_codex_stop_during_turn_launch_stops_before_agent_starts | A Stop that arrives while Codex is still starting the thread moves the task out of In Progress at once, before Codex answers. Nothing of the message is sent: the send ends with turn_stopped, no turn starts, the prompt returns to the draft with no failure reason, and the task returns to the status it had before the send. A steer sent for that message before the Stop is stopped with it: it ends with turn_stopped, is not queued and never runs as a turn of its own. A follow-up queued during that launch stays in the queue, marked as needing the user's action, and does not run. A Stop that arrives after turn/start was sent but before Codex acknowledged the turn also leaves In Progress at once, and Codex's turn/interrupt follows as soon as the turn has its ID, leaving the task in Waiting Response. Reading history before dispatch and during launch leaves the task free of a restart notice. A stale empty draft save does not erase the restored draft. The window can read history and Stop before dispatching a follow-up with a response comment; after the Stop catches the launch, the text and comment return to the composer. In the window double-clicking Send leaves one launch active. A later Stop replaces Stop at once while the provider is still held; the stopped steer's bubble leaves the transcript and its text returns to the composer with the stopped message, without an error. Before the prompt is recorded, bridge history reports it as unrecorded and opening the task during that hold shows exactly one pending bubble.
    func test_codex_stop_during_turn_launch_stops_before_agent_starts() throws {
        let title = "Codex stop during launch"
        let prompt = "Hold until stopped."
        let steerText = "Steer the message that is about to be stopped."
        let followUpText = "Run this follow-up after the stopped message."
        let executable = try prepareLaunchFixture(provider: "codex", name: "codex-fixture-hold-interrupt")
        let taskID = try createLaunchTask(title: title, provider: "codex")
        let priorStatus = try XCTUnwrap(try taskRecord(id: taskID)?["status"] as? String)

        // Stopped while the thread is starting: nothing was sent yet.
        try writeLaunchMarker(executable, "thread-start-pause")
        launchApp(defaultParent: fixture.parent.path)
        openTask(named: title)
        let composer = element("message-composer")
        XCTAssertTrue(composer.waitToExist(timeout: 10))
        composer.click()
        composer.typeText(prompt)
        let sentText = try XCTUnwrap(composer.value as? String)
        element("send-message-button").doubleClick()
        XCTAssertTrue(waitUntil({ self.launchMarkerExists(executable, "thread-start-ready") }, timeout: 15), "Codex should be held while starting the thread.")
        let stop = element("pause-response-button")
        XCTAssertTrue(stop.waitToExist(timeout: 5), "Send should turn into Stop as soon as the message is sent.")
        XCTAssertTrue(stop.isEnabled, "Double-clicking Send must leave the launch active.")
        XCTAssertEqual(try taskRecord(id: taskID)?["status"] as? String, "In Progress")
        _ = try runCLI(["conversation", "history", taskID])
        XCTAssertNil(try taskRecord(id: taskID)?["statusMessage"] as? String)
        XCTAssertEqual(app.groups.matching(NSPredicate(format: "identifier BEGINSWITH %@", "user-message-")).count, 1)
        composer.click()
        composer.typeText(steerText)
        composer.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(transcriptMessage(steerText).waitToExist(timeout: 2), "The steer should join the transcript at once.")
        composer.click()
        composer.typeText(followUpText)
        element("composer-queue-message-button").click()
        var followUpID = ""
        XCTAssertTrue(waitUntil({
            let rows = (try? self.runCLI(["conversation", "queue-list", taskID])["result"] as? [[String: Any]]) ?? []
            followUpID = rows.first(where: { $0["text"] as? String == followUpText })?["id"] as? String ?? ""
            return !followUpID.isEmpty
        }, timeout: 5), "Queue should save a follow-up while Codex is still starting the conversation.")
        XCTAssertTrue(element("queued-message-text-\(followUpID)").waitToExist(timeout: 2))
        attachScreenshot(named: "Codex launch: Stop is available while the thread starts")
        attachElementScreenshot(stop, named: "Codex launch: the Stop button while the thread starts")
        stop.click()
        XCTAssertTrue(waitUntil({ !self.element("pause-response-button").exists }, timeout: 2), "Stop should be replaced as soon as it is clicked, while Codex is still held.")
        XCTAssertTrue(element("send-message-button").exists, "Stop gives way to Send.")
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["status"] as? String) != "In Progress" }, timeout: 5), "Stop should move the task out of In Progress while Codex is still starting.")
        attachScreenshot(named: "Codex launch: stopped at once while the thread starts")
        try? FileManager.default.removeItem(atPath: executable + ".thread-start-pause")
        try writeLaunchMarker(executable, "thread-start-release")
        XCTAssertTrue(waitUntil({
            let value = composer.value as? String ?? ""
            return value.contains(sentText) && value.contains(steerText)
        }, timeout: 15), "The stopped message and its stopped steer should return to the composer.")
        let returnedText = try XCTUnwrap(composer.value as? String)
        XCTAssertEqual(returnedText.count, sentText.count + steerText.count + 1, "Each stopped text returns once.")
        XCTAssertTrue(element("send-message-button").waitToExist(timeout: 5), "A message stopped before it was sent leaves nothing to continue.")
        let keptRows = try XCTUnwrap(try runCLI(["conversation", "queue-list", taskID])["result"] as? [[String: Any]])
        XCTAssertEqual(keptRows.compactMap { $0["id"] as? String }, [followUpID], "The stopped steer must not be queued; only the queued follow-up stays.")
        XCTAssertEqual(keptRows.first?["state"] as? String, "needsAction", "A follow-up queued for a stopped message waits for the user instead of running.")
        XCTAssertTrue(element("queued-message-needs-action-\(followUpID)").waitToExist(timeout: 5), "The kept follow-up should show that it needs the user's action.")
        XCTAssertEqual(app.groups.matching(NSPredicate(format: "identifier BEGINSWITH %@", "user-message-")).count, 0, "A message stopped before it was sent should leave the transcript.")
        attachScreenshot(named: "Codex launch: the queued follow-up waits for the user after the stop")
        element("remove-queued-message-\(followUpID)").click()
        XCTAssertTrue(waitUntil({ ((try? self.runCLI(["conversation", "queue-list", taskID])["result"] as? [[String: Any]])?.count ?? 1) == 0 }, timeout: 5), "The kept follow-up can be removed.")
        XCTAssertFalse(element("codex-chat-error").exists, "A user's stop is not an error.")
        XCTAssertEqual(try taskRecord(id: taskID)?["status"] as? String, priorStatus, "A message stopped before it was sent leaves the task where it was.")
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["savedPrompt"] as? String) == returnedText }, timeout: 5), "The returned text is saved as the draft.")
        XCTAssertNil(try taskRecord(id: taskID)?["statusMessage"] as? String, "A user's stop leaves no failure reason.")
        XCTAssertFalse(launchMarkerExists(executable, "interrupt-ready"), "No Codex turn may start for a message stopped before it was sent.")
        attachScreenshot(named: "Codex launch: the stopped message is back in the composer")

        // Stopped after turn/start was sent, before Codex acknowledged the turn.
        try writeLaunchMarker(executable, "turn-start-pause")
        element("send-message-button").click()
        XCTAssertTrue(waitUntil({ self.launchMarkerExists(executable, "turn-start-ready") }, timeout: 15), "Codex should hold its turn/start answer.")
        XCTAssertTrue(stop.waitToExist(timeout: 5))
        XCTAssertTrue(stop.isEnabled, "Stop should work before Codex acknowledges the turn.")
        stop.click()
        XCTAssertTrue(element("send-message-button").waitToExist(timeout: 2), "Send should replace Stop at once, before Codex acknowledges the turn.")
        XCTAssertFalse(element("pause-response-button").exists)
        attachScreenshot(named: "Codex launch: Send before Codex acknowledged the turn")
        attachElementScreenshot(element("send-message-button"), named: "Codex launch: the Send button before the turn is acknowledged")
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["status"] as? String) == "Waiting Response" }, timeout: 5))
        XCTAssertFalse(launchMarkerExists(executable, "interrupt-received"), "Codex cannot be interrupted before the turn has an ID.")
        try writeLaunchMarker(executable, "turn-start-release")
        XCTAssertTrue(waitUntil({ self.launchMarkerExists(executable, "interrupt-received") }, timeout: 15), "The interrupt should follow as soon as the turn has its ID.")
        XCTAssertFalse(element("pause-response-button").exists, "The stopped turn starting late must not bring Stop back.")
        try writeLaunchMarker(executable, "interrupt-release")
        XCTAssertTrue(waitUntil({ (try? self.runCLI(["conversation", "runtime"])["result"] as? [String: Any])?["activeThreadIDs"] as? [String] == [] }, timeout: 15), "The stopped turn should settle.")
        XCTAssertTrue(element("send-message-button").exists, "The stopped turn stays resumable.")
        XCTAssertEqual(try taskRecord(id: taskID)?["status"] as? String, "Waiting Response")
        XCTAssertNil(try taskRecord(id: taskID)?["statusMessage"] as? String)

        // The interrupted turn already has a real user message to comment on. Force the
        // follow-up onto a new provider thread so Stop can catch it before it starts.
        let history = try XCTUnwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any])
        let historyMessages = try XCTUnwrap(history["messages"] as? [[String: Any]])
        let source = try XCTUnwrap(historyMessages.last { $0["role"] as? String == "user" })
        let sourceID = try XCTUnwrap(source["id"] as? String)
        let sourceText = try XCTUnwrap(source["text"] as? String)
        let comment: [[String: Any]] = [[
            "id": UUID().uuidString, "messageID": sourceID, "blockID": 0,
            "startOffset": 0, "endBlockID": 0, "endOffset": 4, "text": String(sourceText.prefix(4)),
            "comment": "Clarify this response.", "pending": true
        ]]
        let commentJSON = String(decoding: try JSONSerialization.data(withJSONObject: comment), as: UTF8.self)
        _ = try runCLI(["task", "comments", taskID, "--json", commentJSON])
        _ = try runCLI(["conversation", "context-mode", taskID, "set", "optimized"])
        element("back-to-board-button").click()
        openTask(named: title)
        XCTAssertTrue(element("pending-comment-count").waitToExist(timeout: 10))
        let followUp = "Keep this stopped follow-up."
        composer.click()
        composer.typeText(followUp)
        try writeLaunchMarker(executable, "thread-start-pause")
        for marker in ["thread-start-ready", "thread-start-release"] {
            try? FileManager.default.removeItem(atPath: executable + "." + marker)
        }
        // Hold the real task lock while the window attempts to save its predispatch draft.
        let barrier = try TaskStoreWriteLockBarrier(
            lockURL: dataDirectory.appendingPathComponent("task-operation-locks/\(taskID).lock")
        )
        defer { try? barrier.release() }
        let diagnosticCount = try diagnosticEvents().count
        composer.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(stop.waitToExist(timeout: 2))
        XCTAssertTrue(element("pending-comment-count").waitForNonExistence(timeout: 2))
        let historyRead = try startCLIProcess(["conversation", "history", taskID])
        XCTAssertTrue(waitUntil({
            (try? self.diagnosticEvents())?.dropFirst(diagnosticCount).contains { row in
                row["event"] as? String == "bridge.request.started"
                    && row["command"] as? String == "conversation.history"
                    && row["argument.taskID"] as? String == taskID
            } == true
        }, timeout: 3), "History reaches the daemon during preflight.")
        XCTAssertEqual(try taskRecord(id: taskID)?["status"] as? String, "Waiting Response", "The daemon has yet to receive the send.")
        XCTAssertNil(try taskRecord(id: taskID)?["statusMessage"] as? String)
        Thread.sleep(forTimeInterval: 0.25)
        stop.click()
        XCTAssertTrue(waitUntil({
            (try? self.diagnosticEvents())?.dropFirst(diagnosticCount).contains { row in
                row["event"] as? String == "conversation.interrupt.skipped"
                    && row["reason"] as? String == "no_active_turn" && row["taskID"] as? String == taskID
            } == true
        }, timeout: 5), "The first Stop reaches the daemon before dispatch.")
        try barrier.release()
        XCTAssertEqual(try finishCLIProcess(historyRead)["ok"] as? Bool, true)
        XCTAssertTrue(waitUntil({
            self.launchMarkerExists(executable, "thread-start-ready") || (composer.value as? String) == followUp
        }, timeout: 15))
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["status"]) as? String == "Waiting Response" }, timeout: 5))
        try? FileManager.default.removeItem(atPath: executable + ".thread-start-pause")
        try writeLaunchMarker(executable, "thread-start-release")
        XCTAssertTrue(waitUntil({ (composer.value as? String) == followUp }, timeout: 15))
        XCTAssertTrue(element("pending-comment-count").waitToExist(timeout: 5))
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["pendingCommentCount"]) as? Int == 1 }, timeout: 5))
        XCTAssertNil(try taskRecord(id: taskID)?["statusMessage"] as? String)
        XCTAssertFalse(element("codex-chat-error").exists)
        attachScreenshot(named: "Stopped before dispatch: follow-up draft and comment restored")

        clearLaunchMarkers(executable)
        let pendingTitle = "Reopen before recording the prompt"
        let pendingTask = try createLaunchTask(title: pendingTitle, provider: "codex")
        try writeLaunchMarker(executable, "thread-start-pause")
        defer { try? writeLaunchMarker(executable, "thread-start-release") }
        let pendingSend = try startCLIProcess(["conversation", "send", pendingTask, "--message", prompt])
        XCTAssertTrue(waitUntil({ self.launchMarkerExists(executable, "thread-start-ready") }, timeout: 15))
        openTask(named: pendingTitle)
        XCTAssertTrue(transcriptMessage(prompt).exists)
        XCTAssertEqual(app.groups.matching(NSPredicate(format: "identifier BEGINSWITH %@", "user-message-")).count, 1)
        attachAppWindowScreenshot(named: "launch-pending-prompt-on-open")
        let pendingStop = try startCLIProcess(["conversation", "stop", pendingTask])
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: pendingTask)?["status"] as? String) != "In Progress" }, timeout: 10))
        try writeLaunchMarker(executable, "thread-start-release")
        XCTAssertEqual(try finishCLIProcess(pendingStop)["ok"] as? Bool, true)
        XCTAssertEqual(try finishCLIProcess(pendingSend, expectedStatus: 1)["ok"] as? Bool, false)
    }

    // case-contract: test_claude_stop_during_turn_launch_interrupts_once_started | A Stop that arrives while Claude Code is still starting the session moves the task to Waiting Response at once, before the session answers. The control interrupt follows as soon as the turn has started, the send settles as stopped without a failure reason, and the task stays in Waiting Response. In the window Stop is enabled as soon as the message is sent, and clicking it replaces Stop with Send at once while the session is still starting.
    func test_claude_stop_during_turn_launch_interrupts_once_started() throws {
        let title = "Claude stop during launch"
        let executable = try prepareLaunchFixture(provider: "claude", name: "claude-fixture-ui")
        let taskID = try createLaunchTask(title: title, provider: "claude")
        try writeLaunchMarker(executable, "launch-pause")
        launchApp(defaultParent: fixture.parent.path)
        openTask(named: title)
        let composer = element("message-composer")
        XCTAssertTrue(composer.waitToExist(timeout: 10))
        composer.click()
        composer.typeText("Hold until stopped.")
        element("send-message-button").click()
        XCTAssertTrue(waitUntil({ self.launchMarkerExists(executable, "launch-ready") }, timeout: 15), "Claude Code should be held while starting the session.")
        let stop = element("pause-response-button")
        XCTAssertTrue(stop.waitToExist(timeout: 5), "Send should turn into Stop as soon as the message is sent.")
        XCTAssertTrue(stop.isEnabled, "Stop should work while Claude Code is still starting the session.")
        attachScreenshot(named: "Claude launch: Stop is available while the session starts")
        attachElementScreenshot(stop, named: "Claude launch: the Stop button while the session starts")
        stop.click()
        XCTAssertTrue(element("send-message-button").waitToExist(timeout: 2), "Send should replace Stop at once, while the session is still starting.")
        attachElementScreenshot(element("send-message-button"), named: "Claude launch: the Send button while the session starts")
        XCTAssertFalse(element("pause-response-button").exists)
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["status"] as? String) == "Waiting Response" }, timeout: 5), "Stop should move the task to Waiting Response while the session is still starting.")
        XCTAssertFalse(launchMarkerExists(executable, "interrupt-received"), "A session that has not started cannot be interrupted yet.")
        attachScreenshot(named: "Claude launch: stopped at once while the session starts")
        try? FileManager.default.removeItem(atPath: executable + ".launch-pause")
        try writeLaunchMarker(executable, "launch-release")
        XCTAssertTrue(waitUntil({ self.launchMarkerExists(executable, "interrupt-received") }, timeout: 15), "The interrupt should follow as soon as the turn has started.")
        XCTAssertFalse(element("pause-response-button").exists, "The stopped turn starting late must not bring Stop back.")
        try writeLaunchMarker(executable, "interrupt-release")
        XCTAssertTrue(waitUntil({ (try? self.runCLI(["conversation", "runtime"])["result"] as? [String: Any])?["activeThreadIDs"] as? [String] == [] }, timeout: 15), "The stopped turn should settle.")
        XCTAssertTrue(element("send-message-button").exists, "The stopped turn stays resumable.")
        XCTAssertFalse(element("codex-chat-error").exists, "A user's stop is not an error.")
        XCTAssertEqual(try taskRecord(id: taskID)?["status"] as? String, "Waiting Response")
        XCTAssertNil(try taskRecord(id: taskID)?["statusMessage"] as? String, "A user's stop leaves no failure reason.")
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
        launchApp(defaultParent: fixture.parent.path)
        openTask(named: title)
        let composer = element("message-composer")
        XCTAssertTrue(composer.waitToExist(timeout: 10))
        composer.click()
        composer.typeText("Start a turn slowly.")
        element("send-message-button").click()
        XCTAssertTrue(waitUntil({ self.launchMarkerExists(executable, "thread-start-ready") }, timeout: 15), "Codex should be held while starting the thread.")
        composer.click()
        composer.typeText(steerText)
        composer.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(transcriptMessage(steerText).waitToExist(timeout: 2), "The steer should join the transcript at once, while Codex is still held.")
        XCTAssertEqual(composer.value as? String, "", "The composer should clear as soon as the steer is sent.")
        XCTAssertFalse(launchMarkerExists(executable, "resolve-ready"), "Codex has not started the turn, so it cannot have the steer yet.")
        attachScreenshot(named: "Codex launch: the steer shows before Codex has it")
        attachElementScreenshot(transcriptMessage(steerText), named: "Codex launch: the steer's bubble")

        // A queued follow-up steered during the same launch.
        composer.click()
        composer.typeText(rowText)
        element("composer-queue-message-button").click()
        var rowID = ""
        XCTAssertTrue(waitUntil({
            let rows = (try? self.runCLI(["conversation", "queue-list", taskID])["result"] as? [[String: Any]]) ?? []
            rowID = rows.first(where: { $0["text"] as? String == rowText })?["id"] as? String ?? ""
            return !rowID.isEmpty
        }, timeout: 5), "Queue should save a follow-up while Codex is still starting the conversation.")
        XCTAssertTrue(element("queued-message-text-\(rowID)").waitToExist(timeout: 2), "The queued follow-up's row should show at once.")
        XCTAssertEqual(composer.value as? String, "", "The composer should clear as soon as the follow-up is queued.")
        XCTAssertFalse(element("codex-chat-error").exists, "Queueing during the launch is not an error.")
        XCTAssertFalse(launchMarkerExists(executable, "resolve-ready"))
        attachScreenshot(named: "Codex launch: a follow-up is queued while the thread starts")
        let rowSteer = element("steer-queued-message-\(rowID)")
        XCTAssertTrue(rowSteer.waitToExist(timeout: 5), "The queued follow-up should offer Steer while Codex is still starting.")
        rowSteer.click()
        XCTAssertTrue(transcriptMessage(rowText).waitToExist(timeout: 2), "The steered follow-up's bubble should join the transcript at once.")
        XCTAssertTrue(waitUntil({ !self.element("queued-message-text-\(rowID)").exists }, timeout: 2), "The steered follow-up's row should give way to its bubble at once.")
        XCTAssertFalse(launchMarkerExists(executable, "resolve-ready"), "Codex has not started the turn, so it cannot have the follow-up yet.")
        attachScreenshot(named: "Codex launch: the steered follow-up shows before Codex has it")

        // A follow-up queued during the launch and left in the queue.
        composer.click()
        composer.typeText(laterText)
        element("composer-queue-message-button").click()
        var laterID = ""
        XCTAssertTrue(waitUntil({
            let rows = (try? self.runCLI(["conversation", "queue-list", taskID])["result"] as? [[String: Any]]) ?? []
            laterID = rows.first(where: { $0["text"] as? String == laterText })?["id"] as? String ?? ""
            return !laterID.isEmpty
        }, timeout: 5), "Queue should save a second follow-up while Codex is still starting the conversation.")
        XCTAssertTrue(element("queued-message-text-\(laterID)").waitToExist(timeout: 2))

        try? FileManager.default.removeItem(atPath: executable + ".thread-start-pause")
        try writeLaunchMarker(executable, "thread-start-release")
        XCTAssertTrue(waitUntil({ self.launchMarkerExists(executable, "resolve-ready") }, timeout: 15), "The steered turn should be active.")
        XCTAssertTrue(waitUntil({ (try? String(contentsOfFile: executable + ".steers-received", encoding: .utf8)) == "2" }, timeout: 15), "Codex should take both steers in the turn that was starting.")
        XCTAssertTrue(waitUntil({
            (try? self.runCLI(["conversation", "queue-list", taskID])["result"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == [laterID]
        }, timeout: 10), "Only the follow-up that was not steered stays queued.")
        XCTAssertTrue(element("queued-message-text-\(laterID)").exists)
        // Both steers were sent before the window saw anything of the turn, so what Codex wrote
        // ahead of its turn/start answer renders below them, though Codex took them after it:
        // as streamed, and as recorded once the task is reopened while the turn still runs.
        assertSteersPrecede(commentary, steers: [steerText, rowText], state: "as the turn streams")
        attachScreenshot(named: "Codex launch: the turn's first commentary renders below both steers")
        returnToBoard()
        openTask(named: title)
        assertSteersPrecede(commentary, steers: [steerText, rowText], state: "after reopening the running task")
        attachScreenshot(named: "Codex launch: reopened, the recorded commentary stays below both steers")
        let running = try XCTUnwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any])
        let runningTexts = (running["messages"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        XCTAssertEqual(runningTexts.filter { $0 == commentary }.count, 1, "The commentary is recorded once.")
        if let commentaryIndex = runningTexts.firstIndex(of: commentary),
           let steerIndex = runningTexts.firstIndex(of: steerText), let rowIndex = runningTexts.firstIndex(of: rowText) {
            XCTAssertLessThan(max(steerIndex, rowIndex), commentaryIndex, "Both steers are recorded above the commentary: \(runningTexts)")
        } else {
            XCTFail("History should hold both steers and the commentary: \(runningTexts)")
        }
        try writeLaunchMarker(executable, "resolve-continue")
        XCTAssertTrue(waitUntil({ ((try? self.runCLI(["conversation", "queue-list", taskID])["result"] as? [[String: Any]])?.count ?? 1) == 0 }, timeout: 30), "The follow-up left in the queue should be delivered after the steered turn.")
        XCTAssertTrue(transcriptMessage(laterText).waitToExist(timeout: 10), "The delivered follow-up should join the transcript.")
        XCTAssertTrue(waitUntil({ !self.element("pause-response-button").exists }, timeout: 30), "Both turns should finish.")
        let protocolHistory = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: executable + ".history"))) as? [String: Any])
        let steerRequests = try XCTUnwrap(protocolHistory["steerRequests"] as? [[String: Any]], "Codex should have received the steers through turn/steer.")
        XCTAssertEqual(Set(steerRequests.compactMap { ($0["input"] as? [[String: String]])?.first?["text"] }), [steerText, rowText])
        XCTAssertEqual(steerRequests.count, 2)
        let turnPrompts = (protocolHistory["messages"] as? [[String: Any]] ?? []).compactMap { $0["userMessage"] as? String }
        XCTAssertFalse(turnPrompts.contains(steerText), "The steer must not have started a turn of its own.")
        XCTAssertFalse(turnPrompts.contains(rowText), "The steered follow-up must not have started a turn of its own.")
        XCTAssertEqual(turnPrompts.filter { $0 == laterText }.count, 1, "The follow-up left in the queue runs once as a turn of its own.")
        XCTAssertEqual(turnPrompts.firstIndex(of: laterText), 1, "It runs right after the turn that was starting.")
        XCTAssertFalse(element("queued-message-text-\(laterID)").exists)
        for text in [steerText, rowText, laterText] {
            let bubbles = app.groups.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "user-message-", text))
            XCTAssertEqual(bubbles.count, 1, "The delivered steer should stay in the transcript exactly once.")
        }
        XCTAssertFalse(element("queued-message-text-\(rowID)").exists)
        attachScreenshot(named: "Codex launch: both steers stayed in the finished turn")
    }

    /// Each steer's bubble renders above `commentary`'s.
    private func assertSteersPrecede(_ commentary: String, steers: [String], state: String,
                                     file: StaticString = #filePath, line: UInt = #line) {
        let written = transcriptMessage(commentary)
        XCTAssertTrue(written.waitToExist(timeout: 10), "The turn's commentary is shown \(state).", file: file, line: line)
        for steer in steers {
            let bubble = transcriptMessage(steer)
            XCTAssertTrue(bubble.waitToExist(timeout: 10), "The steer \(steer.debugDescription) is shown \(state).", file: file, line: line)
            XCTAssertLessThanOrEqual(bubble.frame.maxY, written.frame.minY,
                                     "The steer \(steer.debugDescription) renders above the commentary \(state).", file: file, line: line)
        }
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
        launchApp(defaultParent: fixture.parent.path)
        openTask(named: title)
        let composer = element("message-composer")
        XCTAssertTrue(composer.waitToExist(timeout: 10))
        composer.click()
        composer.typeText("Hold until stopped.")
        element("send-message-button").click()
        XCTAssertTrue(waitUntil({ self.launchMarkerExists(executable, "interrupt-ready") }, timeout: 15), "The first turn should be running.")
        let stop = element("pause-response-button")
        XCTAssertTrue(stop.waitToExist(timeout: 5))
        stop.click()
        XCTAssertTrue(waitUntil({ self.launchMarkerExists(executable, "interrupt-received") }, timeout: 10), "Codex should hold its answer to the first Stop.")
        let followUpSend = element("send-message-button")
        XCTAssertTrue(followUpSend.waitToExist(timeout: 2))
        XCTAssertFalse(element("continue-response-button").exists)
        composer.click()
        composer.typeText(followUpText)
        XCTAssertTrue(waitUntil({ followUpSend.isEnabled }, timeout: 5))
        attachScreenshot(named: "Typed follow-up after Stop")
        attachElementScreenshot(followUpSend, named: "Send the typed follow-up")
        XCTAssertTrue(followUpSend.isEnabled, "follow-up should work while Codex is still stopping the turn.")
        followUpSend.click()
        XCTAssertTrue(waitUntil({ events("conversation.send.accepted") == 2 }, timeout: 10), "The follow-up should be accepted while the first turn is still being stopped.")
        XCTAssertTrue(transcriptMessage(followUpText).waitToExist(timeout: 5), "The follow-up should show while it waits.")
        XCTAssertTrue(stop.waitToExist(timeout: 5), "A message that waits for its turn can be stopped.")
        XCTAssertTrue(stop.isEnabled)
        attachScreenshot(named: "Codex waiting message: Stop is available while the earlier turn is still stopping")
        attachElementScreenshot(stop, named: "Codex waiting message: the Stop button")
        stop.click()
        XCTAssertTrue(followUpSend.waitToExist(timeout: 2), "Send should replace Stop at once, while Codex still holds the first Stop.")
        XCTAssertFalse(element("pause-response-button").exists)
        XCTAssertFalse(launchMarkerExists(executable, "interrupt-release"))
        attachScreenshot(named: "Codex waiting message: stopped at once")
        attachElementScreenshot(followUpSend, named: "Codex waiting message: the Send button")
        try writeLaunchMarker(executable, "interrupt-release")
        XCTAssertTrue(waitUntil({ (try? self.runCLI(["conversation", "runtime"])["result"] as? [String: Any])?["activeThreadIDs"] as? [String] == [] }, timeout: 15), "The stopped turn should settle.")
        XCTAssertTrue(waitUntil({ !self.transcriptMessage(followUpText).exists }, timeout: 10), "The stopped follow-up should leave the transcript.")
        XCTAssertTrue(followUpSend.waitToExist(timeout: 5), "Send stays available for the turn that was stopped first.")
        XCTAssertFalse(element("pause-response-button").exists)
        XCTAssertFalse(element("codex-chat-error").exists, "A user's stop is not an error.")
        XCTAssertTrue(waitUntil({ composer.value as? String == followUpText }, timeout: 10))
        XCTAssertEqual(try taskRecord(id: taskID)?["status"] as? String, "Waiting Response")
        XCTAssertNil(try taskRecord(id: taskID)?["statusMessage"] as? String, "A user's stop leaves no failure reason.")
        XCTAssertTrue(waitUntil({
            guard let record = try? self.taskRecord(id: taskID) else { return false }
            return record["hasUnsentDraft"] as? Bool == true && record["pendingSubmittedPrompt"] as? String == nil && record["savedPrompt"] as? String == followUpText
        }, timeout: 10), "The stopped follow-up returns as a draft.")
        XCTAssertEqual(try String(contentsOfFile: executable + ".held-turns", encoding: .utf8).split(whereSeparator: \.isNewline).count, 1, "Codex should have received one turn only.")
        XCTAssertFalse(launchMarkerExists(executable, "interrupt-ready"), "Codex must not be running a second turn.")
        attachScreenshot(named: "Codex waiting message: Send remains for the first stopped turn")
    }

    // case-contract: test_claude_steer_during_turn_launch_reaches_started_turn | A steer sent while Claude Code is still starting the session waits for the turn instead of missing it: once the turn has started the steer reaches it as a next-priority message, the turn answers it, and it is not queued for a turn of its own. The steer is recorded inside the turn it steered, before any reply in it. In the window the steer's bubble joins the transcript and the composer clears at once, while the session is still starting and has not received it, and the turn's work stays above the bubble while it waits, while Claude Code holds it unanswered, and after its answer renders below it.
    func test_claude_steer_during_turn_launch_reaches_started_turn() throws {
        let title = "Claude steer during launch"
        let steerText = "Steer the session that is still starting."
        let executable = try prepareLaunchFixture(provider: "claude", name: "claude-fixture-ui")
        let taskID = try createLaunchTask(title: title, provider: "claude")
        try writeLaunchMarker(executable, "launch-pause")
        launchApp(defaultParent: fixture.parent.path)
        openTask(named: title)
        let composer = element("message-composer")
        XCTAssertTrue(composer.waitToExist(timeout: 10))
        composer.click()
        composer.typeText("Hold for a steer.")
        element("send-message-button").click()
        XCTAssertTrue(waitUntil({ self.launchMarkerExists(executable, "launch-ready") }, timeout: 15), "Claude Code should be held while starting the session.")
        composer.click()
        composer.typeText(steerText)
        composer.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(transcriptMessage(steerText).waitToExist(timeout: 2), "The steer should join the transcript at once, while the session is still starting.")
        XCTAssertEqual(composer.value as? String, "", "The composer should clear as soon as the steer is sent.")
        XCTAssertFalse(launchMarkerExists(executable, "steer-ready"), "The session has not started the turn, so it cannot have the steer yet.")
        attachScreenshot(named: "Claude launch: the steer shows before Claude Code has it")
        attachElementScreenshot(transcriptMessage(steerText), named: "Claude launch: the steer's bubble")
        assertWorkStaysAboveSteer(steerText, state: "while the steer waits for the session")
        // Claude Code takes the steer but holds its answer, so the steer is the turn's newest message.
        try writeLaunchMarker(executable, "steer-answer-pause")
        try? FileManager.default.removeItem(atPath: executable + ".launch-pause")
        try writeLaunchMarker(executable, "launch-release")
        XCTAssertTrue(waitUntil({ self.launchMarkerExists(executable, "steer-answer-ready") }, timeout: 20), "Claude Code should take the steer before answering it.")
        assertWorkStaysAboveSteer(steerText, state: "while Claude Code holds the steer unanswered")
        attachScreenshot(named: "Claude launch: the turn's work stays above the unanswered steer")
        try writeLaunchMarker(executable, "steer-answer-release")
        let answer = transcriptMessage("STEERED: \(steerText)")
        XCTAssertTrue(answer.waitToExist(timeout: 20), "Claude Code should answer the steer inside the launched turn.")
        XCTAssertTrue(waitUntil({ !self.element("pause-response-button").exists }, timeout: 20), "The steered turn should finish.")
        // The outcome nudge that follows the turn scrolls the transcript; the order is read once
        // that private turn has settled the task, so both frames come from the same layout.
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["status"] as? String).map { $0 != "In Progress" } ?? false }, timeout: 15),
                      "The outcome nudge after the steered turn settles the task.")
        XCTAssertTrue(waitForStableFrame(transcriptMessage(steerText)), "The transcript stops moving once the nudge turn is shown.")
        assertWorkStaysAboveSteer(steerText, state: "after the turn ends")
        XCTAssertLessThanOrEqual(transcriptMessage(steerText).frame.maxY, answer.frame.minY, "The steer's answer renders below it.")
        XCTAssertEqual((try runCLI(["conversation", "queue-list", taskID])["result"] as? [[String: Any]])?.count, 0, "The steer should not be queued for a turn of its own.")
        let steerBubbles = app.groups.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "user-message-", steerText))
        XCTAssertEqual(steerBubbles.count, 1, "The delivered steer should stay in the transcript exactly once.")
        attachScreenshot(named: "Claude launch: the steer was answered in the launched turn")
    }

    /// The work a turn did before a steer stays above the steer, even when no reply came before it.
    /// A running turn with no work yet shows its Thinking row in the same place as the work list.
    func assertWorkStaysAboveSteer(_ steer: String, state: String, file: StaticString = #filePath, line: UInt = #line) {
        let bubble = transcriptMessage(steer)
        let work = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier IN %@", ["codex-activity-disclosure", "codex-activity-thinking"])
        ).firstMatch
        XCTAssertTrue(bubble.waitToExist(timeout: 10) && work.waitToExist(timeout: 10),
                      "The steer and the turn's work are both shown \(state).", file: file, line: line)
        XCTAssertLessThanOrEqual(work.frame.maxY, bubble.frame.minY,
                                 "The turn's work stays above the steered message \(state).", file: file, line: line)
    }

    /// Points the provider at a shared fixture and clears the launch markers earlier cases left.
    func prepareLaunchFixture(provider: String, name: String) throws -> String {
        let executable = WorkspaceFixture.root.appendingPathComponent(name).path
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executable), "The UI runner should have prepared \(name).")
        clearLaunchMarkers(executable)
        try? FileManager.default.removeItem(atPath: executable + ".history")
        if provider == "codex" { codexFixtureExecutable = executable } else { claudeFixtureExecutable = executable }
        return executable
    }

    /// Removes the hold markers a launch case leaves beside a shared fixture when it fails midway,
    /// so a later case on the same fixture isn't held at a point it never asked for.
    func clearLaunchMarkers(_ executable: String) {
        for suffix in ["thread-start-pause", "thread-start-ready", "thread-start-release", "turn-start-pause", "turn-start-ready", "turn-start-release",
                       "launch-pause", "launch-ready", "launch-release", "interrupt-ready", "interrupt-received", "interrupt-release",
                       "steer-ready", "steer-answer-pause", "steer-answer-ready", "steer-answer-release", "resolve-ready", "resolve-continue", "reject-next-steer", "steers-received", "held-turns",
                       "serial-first-turn", "serial-second-turn-started"] {
            try? FileManager.default.removeItem(atPath: executable + ".\(suffix)")
        }
    }

    func createLaunchTask(title: String, provider: String) throws -> String {
        let task = try XCTUnwrap(try runCLI([
            "task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", provider,
        ])["result"] as? [String: Any])
        return try XCTUnwrap(task["id"] as? String)
    }

    func writeLaunchMarker(_ executable: String, _ suffix: String) throws {
        try Data("\(suffix)\n".utf8).write(to: URL(fileURLWithPath: executable + ".\(suffix)"))
    }

    func launchMarkerExists(_ executable: String, _ suffix: String) -> Bool {
        FileManager.default.fileExists(atPath: executable + ".\(suffix)")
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
        launchApp(defaultParent: fixture.parent.path)
        let refreshed = try XCTUnwrap((try runCLI(["plugin", "refresh"])["result"] as? [String: Any])?["plugins"] as? [[String: Any]])
        let byID = Dictionary(uniqueKeysWithValues: refreshed.compactMap { plugin in (plugin["id"] as? String).map { ($0, plugin) } })
        XCTAssertEqual(byID["section-a"]?["valid"] as? Bool, true, "\(byID["section-a"] ?? [:])")
        XCTAssertEqual(byID["section-b"]?["presentation"] as? String, "section")
        XCTAssertEqual(byID["bottom-popover"]?["valid"] as? Bool, false)
        XCTAssertTrue((byID["bottom-popover"]?["errors"] as? [String] ?? []).contains { $0.contains("always a collapsible section; its presentation must be \"section\"") })
        XCTAssertEqual(byID["sidebar-section"]?["valid"] as? Bool, false)
        XCTAssertTrue((byID["sidebar-section"]?["errors"] as? [String] ?? []).contains { $0.contains("only at the Main sidebar bottom") })
        for (placement, presentation) in [("mainSidebarBottom", "popover"), ("mainSidebar", "section")] {
            assertCLIError(try runCLI(["plugin", "author", "--placement", placement, "--name", "Bottom", "--presentation", presentation], expectedStatus: 2), code: "invalid_argument")
        }

        // Both sections are open by default, stacked at the sidebar's bottom.
        let headerA = element("plugin-section-section-a-toggle")
        let headerB = element("plugin-section-section-b-toggle")
        XCTAssertTrue(headerA.waitToExist(timeout: 15), "Section A's header shows at the sidebar's bottom.")
        XCTAssertTrue(headerB.waitToExist(timeout: 5))
        XCTAssertTrue(element("section-a-running").waitToExist(timeout: 10), "A section is open by default.")
        XCTAssertTrue(element("section-b-running").waitToExist(timeout: 5))
        XCTAssertLessThan(headerA.frame.minY, headerB.frame.minY, "Section A sits above Section B.")
        XCTAssertLessThan(headerB.frame.maxY, element("section-b-running").frame.minY + 1, "A section's content is below its header.")
        XCTAssertLessThan(element("section-a-running").frame.maxY, headerB.frame.minY + 1, "The upper section's content sits above the lower header.")
        XCTAssertFalse(element("plugin-section-bottom-popover").exists, "An invalid plugin has no section.")
        XCTAssertFalse(element("plugin-section-agents-info").exists, "Agents info is not shown when no agent CLI is installed.")

        // The plugin's context: launches, running agents, and the usage report.
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("section-a-launches")) == "launches 1, late 0" }, timeout: 10), "The section hears app.launched once.")
        XCTAssertEqual(pluginText(element("section-b-launches")), "launches 1, late 0")
        XCTAssertEqual(pluginText(element("section-a-running")), "claude 0, codex 0", "Both providers' running counts are listed.")
        let usage = try XCTUnwrap(try runCLI(["usage", "get"])["result"] as? [String: Any])
        let expectedUsage = (usage["providers"] as? [[String: Any]] ?? []).map { "\($0["provider"] as? String ?? "") \($0["installed"] as? Bool == true ? "installed" : "missing")" }.joined(separator: ", ")
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("section-a-usage")) == expectedUsage }, timeout: 15), "props.agents.usage is the usage report: \(self.pluginText(self.element("section-a-usage")))")
        element("section-a-listen").click()
        XCTAssertFalse(waitUntil({ self.pluginText(self.element("section-a-launches")) != "launches 1, late 0" }, timeout: 2), "A launch that was heard is not heard again.")
        attachScreenshot(named: "Sidebar bottom: two open sections stacked above each other")
        attachElementScreenshot(element("plugin-section-section-a"), named: "Sidebar bottom: Section A open")

        // ui.confirm asks with the board's dialog; ui.openURL opens only web pages.
        element("section-a-confirm").click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitToExist(timeout: 10), "ui.confirm asks with a dialog.")
        XCTAssertTrue(sheet.staticTexts["Run section-a?"].exists, "The dialog shows the title.")
        XCTAssertTrue(sheet.staticTexts["Asked from the sidebar bottom."].exists, "The dialog shows the message.")
        XCTAssertTrue(sheet.buttons["Run It"].exists, "The dialog shows the confirm button.")
        attachScreenshot(named: "Sidebar bottom: a section's ui.confirm dialog")
        sheet.buttons["Run It"].click()
        XCTAssertTrue(waitForDisappearance(sheet))
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("section-a-result")) == "confirm: true" }, timeout: 5), "Confirming answers true.")
        element("section-a-confirm").click()
        XCTAssertTrue(sheet.waitToExist(timeout: 10))
        sheet.buttons["Cancel"].click()
        XCTAssertTrue(waitForDisappearance(sheet))
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("section-a-result")) == "confirm: false" }, timeout: 5), "Cancelling answers false.")
        element("section-a-open").click()
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("section-a-result")) == "open: null" }, timeout: 5), "An https URL opens.")
        element("section-a-open-file").click()
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("section-a-result")) == "open-file: invalid_argument" }, timeout: 5), "A file URL is refused.")

        // Collapsed, they sit one above the other at the bottom.
        headerA.click()
        XCTAssertTrue(waitForDisappearance(element("section-a-running")), "Collapsing hides Section A's content.")
        headerB.click()
        XCTAssertTrue(waitForDisappearance(element("section-b-running")))
        XCTAssertTrue(waitUntil({ self.waitForStableFrame(headerB) && abs(headerA.frame.maxY - headerB.frame.minY) < 24 }, timeout: 5),
                      "Collapsed, Section A's header sits right above Section B's: \(headerA.frame) \(headerB.frame)")
        XCTAssertLessThan(visibleSidebarBottom() - headerB.frame.maxY, 60, "The collapsed sections sit at the sidebar's bottom: \(headerB.frame) above \(visibleSidebarBottom())")
        let collapsedA = headerA.frame
        let collapsedB = headerB.frame
        attachScreenshot(named: "Sidebar bottom: both sections collapsed at the bottom")
        XCTAssertTrue(waitUntil({
            let states = ((try? self.runCLI(["plugin", "list"]))?["result"] as? [String: Any])?["plugins"] as? [[String: Any]] ?? []
            return states.filter { ["section-a", "section-b"].contains($0["id"] as? String ?? "") }.allSatisfy { ($0["state"] as? [String: Any])?["collapsed"] as? Bool == true }
        }, timeout: 10), "Each section's collapsed state is its plugin state.")

        // Expanding the lower one grows it upward and pushes the upper one up.
        headerB.click()
        XCTAssertTrue(element("section-b-running").waitToExist(timeout: 5), "Expanding shows Section B's content.")
        XCTAssertTrue(waitUntil({ self.waitForStableFrame(headerB) && headerB.frame.minY < collapsedB.minY - 40 }, timeout: 5), "Section B's header moves up as it grows: \(headerB.frame)")
        XCTAssertLessThan(headerA.frame.minY, collapsedA.minY - 40, "Section A is pushed up: \(headerA.frame) from \(collapsedA)")
        XCTAssertGreaterThan(element("section-b-running").frame.minY, headerB.frame.maxY - 1, "The lower section's content is below its header.")
        XCTAssertFalse(element("section-a-running").exists, "Section A stays collapsed.")
        attachScreenshot(named: "Sidebar bottom: the lower section expanded pushes the upper one up")

        // The collapsed state survives a relaunch, and the next launch is heard again.
        XCTAssertTrue(waitUntil({
            let states = ((try? self.runCLI(["plugin", "list"]))?["result"] as? [String: Any])?["plugins"] as? [[String: Any]] ?? []
            return (states.first { $0["id"] as? String == "section-b" }?["state"] as? [String: Any])?["collapsed"] as? Bool == false
        }, timeout: 10))
        XCTAssertTrue(terminateAppAndWait(app))
        launchAppWithOpen()
        waitForBoardOrAbortSuite()
        XCTAssertTrue(element("section-b-running").waitToExist(timeout: 15), "Section B is still open after a relaunch.")
        XCTAssertTrue(headerA.waitToExist(timeout: 5))
        XCTAssertFalse(element("section-a-running").exists, "Section A is still collapsed after a relaunch.")
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("section-b-launches")) == "launches 1, late 0" }, timeout: 10), "The new launch is heard once.")
        attachScreenshot(named: "Sidebar bottom: sections keep their collapsed state after a relaunch")

        // Authoring there goes from the name straight to the editor: a section never asks how it opens.
        _ = try runCLI(["plugin", "mode", "--on"])
        let placeholder = element("plugin-add-here-mainSidebarBottom")
        XCTAssertTrue(placeholder.waitToExist(timeout: 10), "Add Plugin mode shows the sidebar bottom's placeholder.")
        XCTAssertGreaterThanOrEqual(placeholder.frame.minY, headerB.frame.maxY - 1, "The placeholder sits below the sections.")
        attachScreenshot(named: "Sidebar bottom: Add here below the sections")
        placeholder.click()
        XCTAssertTrue(element("plugin-creation-name").waitToExist(timeout: 10))
        element("plugin-creation-name").click()
        element("plugin-creation-name").typeText("Usage")
        element("plugin-creation-continue").click()
        XCTAssertTrue(element("plugin-creation-preview").waitToExist(timeout: 15), "Continue opens the editor at once.")
        XCTAssertFalse(element("plugin-creation-presentation").exists, "A section never asks how it opens.")
        XCTAssertTrue(element("plugin-detail-placement").waitToExist(timeout: 15), "The editor's empty state lists the new plugin's details.")
        XCTAssertEqual(accessibleLabelOrValue(of: element("plugin-detail-placement")), "Placement: Main sidebar bottom")
        XCTAssertEqual(accessibleLabelOrValue(of: element("plugin-detail-presentation")), "Opens as: Collapsible section")
        let sessions = try XCTUnwrap((try runCLI(["plugin", "sessions"])["result"] as? [String: Any])?["sessions"] as? [[String: Any]])
        let usageSession = try XCTUnwrap(sessions.first { $0["title"] as? String == "Usage" })
        XCTAssertEqual(usageSession["pluginPlacement"] as? String, "mainSidebarBottom")
        XCTAssertEqual(usageSession["pluginAuthoringPresentation"] as? String, "section")
        attachElementScreenshot(element("plugin-details"), named: "Sidebar bottom: a new plugin there opens as a collapsible section")
    }

    // Each test ID is prefixed with the plugin's id; it reads props.schedules when it has them.
    static let schedulesPageSource = """
        function Page() {
          var props = Playhouse.useProps();
          var id = props.plugin.id;
          var result = React.useState("idle");
          var schedules = props.schedules;
          var tasks = schedules ? schedules.tasks : [];
          function act(name, call) {
            return h(Button, { testID: id + "-" + name, style: "bordered", onPress: function () {
              call().then(function (value) { result[1](name + ": " + JSON.stringify(value)); }, function (error) { result[1](name + ": " + error.code); });
            } }, h(Text, { size: 11 }, name));
          }
          return h(Stack, { spacing: 4, align: "leading" },
            h(Text, { size: 11, testID: id + "-count" }, schedules ? tasks.length + " scheduled" : "no schedules"),
            h(Text, { size: 11, testID: id + "-ids" }, tasks.map(function (task) { return task.id; }).join(",")),
            h(Text, { size: 11, testID: id + "-kinds" }, tasks.map(function (task) { return task.schedule.kind + (task.schedule.paused ? " paused" : ""); }).join(",")),
            h(Text, { size: 11, testID: id + "-approval" }, schedules ? "approval " + schedules.needsLoginItemsApproval : "no approval"),
            h(Text, { size: 11, testID: id + "-result" }, result[0]),
            h(Stack, { axis: "h", spacing: 4 },
              act("new-recurring", function () { return Playhouse.ui.newTask({ schedule: "recurring" }); }),
              act("new-once", function () { return Playhouse.ui.newTask({ schedule: "once" }); }),
              act("new-plain", function () { return Playhouse.ui.newTask(); }),
              act("new-weekly", function () { return Playhouse.ui.newTask({ schedule: "weekly" }); }),
              act("login-items", function () { return Playhouse.ui.openLoginItems(); })));
        }
        Playhouse.render(h(Page));
        """
    // case-contract: test_plugin_main_sidebar_schedules_context_and_new_task | A plugin at the board's mainSidebar placement gets `props.schedules`: `tasks`, the scheduled tasks exactly as `schedule list` returns them (soonest first, each with its schedule's kind and paused state), and `needsLoginItemsApproval`; with no schedules the list is empty, and a conversation sidebar plugin gets no schedules. ui.newTask (with schedule "recurring", "once" or none) and ui.openLoginItems are host calls only the board answers: a conversation sidebar plugin is refused as unavailable, and any other schedule is invalid_argument. The board's Scheduled Tasks button and popover are the built-in scheduled-tasks popover plugin, which can't be rendered headlessly (invalid_argument). In the window, a mainSidebar page plugin lists the schedules and follows them live as one is paused, and its ui.newTask opens a new task with the schedule picker up; disabling the built-in Scheduled Tasks removes its sidebar button, and enabling it brings back the button, which opens the Scheduled Tasks popover.
    func test_plugin_main_sidebar_schedules_context_and_new_task() throws {
        try writeInstalledPlugin("schedules-probe", source: Self.schedulesPageSource, placement: "mainSidebar", presentation: "page", name: "Schedules Probe", icon: "calendar")
        launchApp(defaultParent: fixture.parent.path)
        _ = try runCLI(["plugin", "refresh"])

        // With no schedules, the page plugin's list is there and empty.
        let entry = element("plugin-entry-schedules-probe")
        XCTAssertTrue(entry.waitToExist(timeout: 15), "The page plugin's button is in the board's sidebar.")
        entry.click()
        let page = element("plugin-surface-schedules-probe")
        XCTAssertTrue(page.waitToExist(timeout: 10), "The page plugin opens.")
        XCTAssertTrue(waitForStableFrame(page), "The page finishes sliding in.")
        func probe(_ name: String) -> XCUIElement { page.descendants(matching: .any)["schedules-probe-\(name)"] }
        XCTAssertTrue(waitUntil({ self.pluginText(probe("count")) == "0 scheduled" }, timeout: 10), "No schedules yet: \(pluginText(probe("count")))")
        XCTAssertTrue(["approval true", "approval false"].contains(pluginText(probe("approval"))), "props.schedules says whether Login Items approval is needed.")

        // Schedules made elsewhere reach the open page live, in `schedule list`'s order.
        func createTask(_ title: String) throws -> String {
            try XCTUnwrap((try runCLI([
                "task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
            ])["result"] as? [String: Any])?["id"] as? String)
        }
        let onceID = try createTask("Plugin one-time schedule")
        _ = try runCLI(["schedule", "set", onceID, "--prompt", "Tell me a story.", "--once", scheduleISO(Date().addingTimeInterval(3 * 86_400))])
        let dailyID = try createTask("Plugin daily schedule")
        _ = try runCLI(["schedule", "set", dailyID, "--prompt", "Summarize the day.", "--repeat", "daily", "--time", "09:00", "--title", "Daily summary"])
        let listed = ((try runCLI(["schedule", "list"])["result"] as? [String: Any])?["tasks"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        XCTAssertEqual(Set(listed), [onceID, dailyID])
        XCTAssertTrue(waitUntil({ self.pluginText(probe("count")) == "2 scheduled" }, timeout: 10), "The open page follows new schedules: \(pluginText(probe("count")))")
        XCTAssertEqual(pluginText(probe("ids")), listed.joined(separator: ","), "props.schedules.tasks is `schedule list` in its order.")
        let kinds = Dictionary(uniqueKeysWithValues: zip(listed, pluginText(probe("kinds")).components(separatedBy: ",")))
        XCTAssertEqual(kinds, [onceID: "once", dailyID: "recurring"])
        _ = try runCLI(["schedule", "pause", dailyID])
        XCTAssertTrue(waitUntil({ self.pluginText(probe("kinds")).components(separatedBy: ",").contains("recurring paused") }, timeout: 10),
                      "Pausing a schedule reaches the open page: \(pluginText(probe("kinds")))")
        attachScreenshot(named: "A mainSidebar page plugin lists the schedules, one paused")
        attachElementScreenshot(page, named: "The page plugin's schedules from props.schedules")

        // ui.newTask opens a new task with the schedule picker up; going back shows the page again.
        probe("new-weekly").click()
        XCTAssertTrue(waitUntil({ self.pluginText(probe("result")) == "new-weekly: invalid_argument" }, timeout: 5), "Only once, recurring or no schedule.")
        probe("new-recurring").click()
        XCTAssertTrue(element("schedule-hint").waitToExist(timeout: 10), "ui.newTask opens the new task with the schedule hint up.")
        XCTAssertTrue(element("schedule-title-field").waitToExist(timeout: 5), "It starts on Recurring.")
        attachScreenshot(named: "ui.newTask from a page plugin opens the schedule hint")
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(element("schedule-hint"), timeout: 5), "Escape dismisses the schedule hint.")
        element("back-to-board-button").click()
        XCTAssertTrue(waitForDisappearance(element("back-to-board-button"), timeout: 10), "Going back leaves the new task.")
        XCTAssertTrue(page.waitToExist(timeout: 10), "Going back shows the page plugin again.")
        XCTAssertTrue(waitForStableFrame(page), "The page finishes sliding back in.")
        XCTAssertTrue(waitUntil({ self.pluginText(probe("count")) == "2 scheduled" }, timeout: 10), "The page plugin still lists the schedules.")
        page.descendants(matching: .any)["plugin-surface-close"].click()
        XCTAssertTrue(waitForDisappearance(page, timeout: 10), "The page closes.")

        // The board's Scheduled Tasks is the built-in plugin: disabling it removes its button.
        let scheduledEntry = element("plugin-entry-scheduled-tasks")
        XCTAssertTrue(scheduledEntry.waitToExist(timeout: 5), "The built-in Scheduled Tasks has its sidebar button.")
        _ = try runCLI(["plugin", "disable", "--id", "scheduled-tasks"])
        XCTAssertTrue(waitForDisappearance(scheduledEntry, timeout: 10), "Disabling Scheduled Tasks removes its button.")
        attachElementScreenshot(element(withAccessibilityLabel: "Kanban sidebar"), named: "The board's sidebar with Scheduled Tasks disabled")
        _ = try runCLI(["plugin", "enable", "--id", "scheduled-tasks"])
        XCTAssertTrue(scheduledEntry.waitToExist(timeout: 10), "Enabling it brings the button back.")
        openScheduledTasksPopover()
        XCTAssertTrue(element("scheduled-task-row-\(onceID)").waitToExist(timeout: 10), "The popover lists the one-time schedule.")
        XCTAssertTrue(element("scheduled-task-row-\(dailyID)").exists, "The popover lists the recurring schedule.")
        attachScreenshot(named: "The built-in Scheduled Tasks popover, enabled again")
    }
}

extension PlayhouseUITests {
    // case-contract: test_slash_commands_menu_lists_commands_and_items | The composer's / commands come from the built-in Built-in Commands headless plugin, which reads everything it shows through bridge commands and acts through ui calls. Typing / where a word starts anywhere in the composer opens a command menu listing /mcp, /plan, /goal, /skill, /login and /plugin in that order, narrowed to the commands whose name starts with what follows the /. On an OpenCode task /goal can't be chosen and says goal mode isn't supported by OpenCode, while on Claude and Codex tasks it can. Choosing /plan turns plan mode on and choosing /goal on a Claude or Codex task opens the goal entry, each removing the typed command from the draft. The command menu shares the mention menu's look: the same floating panel, as wide as the mention menu, with the same section headers and highlighted-row surface. Typing a command with its own list in full lists its items, narrowed by text after a space: /mcp lists the MCP servers the composer can mention, and asked with sign-in status marks each server with the agents that need a sign-in to it (shown as a Sign in button per agent on its row); /skill lists the mentionable skills, editable ones with a working gear and built-in ones with a disabled gear; choosing either mentions it as @handle in place of the command. /login lists both agents, the task's own first, and choosing one starts that agent's sign-in, opening the link Codex's sign-in returns. /plugin lists Create Plugin first, which turns on Add Plugin mode, then the user's own plugins (never built-in ones), disabled ones marked so, each with edit, which opens the plugin's editor conversation, delete, which asks first, and a settings gear that stays disabled until plugins have settings. In the window an MCP server's gear opens the MCP page with that server's editor, its Sign in button opens the MCP page filtered to it and starts that agent's sign-in, and every choice removes the typed command. slash-commands run runs a command, chooses one of its items or presses an item's button the same way the window does and reports the plugin's host calls. Disabling the Built-in Commands plugin removes its commands from the menu and from slash-commands, and enabling it restores them. Listing without a task is a usage error and for an unknown task is not_found; running without a command, with an item for a command without a list, without an item for a command with a list, or with a button but no item is a usage error, and an unknown command, item or button is not_found.
    func test_slash_commands_menu_lists_commands_and_items() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let codexPath = try XCTUnwrap(codexFixtureExecutable)
        let codexAccount = URL(fileURLWithPath: codexPath + ".account")
        let codexSidecars = [".mcp-status", ".mcp-login", ".account"].map { URL(fileURLWithPath: codexPath + $0) }
        codexSidecars.forEach { try? FileManager.default.removeItem(at: $0) }
        addTeardownBlock { codexSidecars.forEach { try? FileManager.default.removeItem(at: $0) } }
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
        launchApp(defaultParent: fixture.parent.path)
        _ = try runCLI(["plugin", "disable", "--id", "slash-off"])
        let task = try createSkillsTask("Slash task", repositories: [repository], provider: "claude")
        let taskID = try XCTUnwrap(task["id"] as? String)
        _ = try createSkillsTask("Slash Codex task", repositories: [repository], provider: "codex")
        let openCodeTaskID = try XCTUnwrap(try createSkillsTask("Slash OpenCode task", repositories: [repository], provider: "opencode")["id"] as? String)

        let menu = element("slash-menu")
        let composer = element("message-composer")
        func clearComposer() {
            composer.click()
            composer.typeKey("a", modifierFlags: .command)
            composer.typeKey(.delete, modifierFlags: [])
            XCTAssertTrue(waitUntil({ (composer.value as? String ?? "").isEmpty }, timeout: 5))
        }
        func slashRows() -> [String] {
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "slash-command-")).allElementsBoundByIndex
                .filter { $0.exists }.sorted { $0.frame.minY < $1.frame.minY }
                .map { String($0.identifier.dropFirst("slash-command-".count)) }
        }
        /// A real click at the row's center: XCUITest reports rows of the floating menu as not hittable.
        func clickRow(_ row: XCUIElement) {
            XCTAssertTrue(row.waitToExist(timeout: 10), "\(row) shows.")
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        }

        openTask(named: "Slash task")
        XCTAssertTrue(composer.waitToExist(timeout: 10))
        let planButton = element("conversation-plan-button")
        XCTAssertTrue(planButton.waitToExist(timeout: 10))
        XCTAssertFalse(isModeOn("conversation-plan-button"), "The task starts outside plan mode.")
        composer.click()
        composer.typeText("Draft first, then /")
        XCTAssertTrue(menu.waitToExist(timeout: 10), "Typing / where a word starts, anywhere in the draft, opens the command menu.")
        XCTAssertLessThanOrEqual(menu.frame.maxY, composer.frame.minY + 1, "The menu opens above the composer.")
        // Measured from the rows, which fill the panel's inner width: the mention menu's identifier
        // lands on its scroll view, inside the panel's inset, so its frame isn't the panel's.
        let slashRowWidth = element("slash-command-plan").frame.width
        let slashTitleInset = element("slash-menu-title").frame.minX - element("slash-command-plan").frame.minX
        let slashRowHeight = element("slash-command-plan").frame.height
        let highlighted = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND selected == true", "slash-command-"))
        XCTAssertEqual(highlighted.count, 1, "Only one command row is highlighted.")
        XCTAssertEqual(highlighted.firstMatch.identifier, "slash-command-mcp", "The first row starts highlighted.")
        XCTAssertEqual(slashRows(), ["mcp", "plan", "goal", "skill", "login", "plugin"], "Every command is listed, in order.")
        let goal = element("slash-command-goal")
        XCTAssertTrue(goal.isEnabled, "Claude runs goal mode, so /goal can be chosen.")
        // The button carries the row's text as its accessibility value: the description, not a reason.
        XCTAssertEqual(goal.value as? String, "Turn on goal mode", "An enabled /goal shows its description.")
        attachScreenshot(named: "Typing / lists the commands; /goal is available on Claude")
        attachElementScreenshot(menu, named: "Command menu with /goal enabled on Claude")
        clickRow(goal)
        XCTAssertTrue(waitUntil({ (composer.value as? String) == "Draft first, then " }, timeout: 5), "Choosing /goal on Claude removes the typed command.")
        XCTAssertTrue(waitUntil({ self.isModeOn("conversation-goal-button") }, timeout: 5), "Choosing /goal on Claude opens the goal entry.")
        XCTAssertTrue(waitForDisappearance(menu))
        attachScreenshot(named: "Choosing /goal on a Claude task opens the goal entry")
        element("conversation-goal-button").click()
        XCTAssertTrue(waitUntil({ !self.isModeOn("conversation-goal-button") }, timeout: 5), "The Goal button turns goal entry off again.")
        composer.click()
        composer.typeKey(.downArrow, modifierFlags: .command)
        composer.typeText("/")
        XCTAssertTrue(menu.waitToExist(timeout: 10), "Typing / again reopens the command menu.")

        composer.typeText("pl")
        XCTAssertTrue(waitUntil({ slashRows() == ["plan", "plugin"] }, timeout: 5), "Typing after the / narrows the commands by prefix.")
        composer.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitUntil({ (composer.value as? String) == "Draft first, then " }, timeout: 5), "Choosing /plan removes the typed command and keeps the rest.")
        XCTAssertTrue(waitUntil({ self.isModeOn("conversation-plan-button") }, timeout: 5), "Choosing /plan turns plan mode on.")
        XCTAssertTrue(waitForDisappearance(menu))
        attachScreenshot(named: "Choosing /plan turns plan mode on and removes the command")
        clearComposer()
        composer.typeText("@")
        let mentionMenu = element("mention-menu")
        XCTAssertTrue(mentionMenu.waitToExist(timeout: 10), "Typing @ opens the mention menu.")
        let mentionHeader = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@ OR identifier == %@", "mention-section-", "mention-menu-title")).firstMatch
        let mentionRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "mention-item-")).firstMatch
        XCTAssertTrue(mentionHeader.waitToExist(timeout: 10) && mentionRow.waitToExist(timeout: 10), "The mention menu lists a section with rows.")
        XCTAssertEqual(slashTitleInset, mentionHeader.frame.minX - mentionRow.frame.minX, accuracy: 1, "Both menus' headers sit at the same inset from their rows.")
        XCTAssertEqual(slashRowHeight, mentionRow.frame.height, accuracy: 1, "Both menus' rows are the same height.")
        XCTAssertEqual(slashRowWidth, mentionRow.frame.width, accuracy: 1, "The command menu sits in the mention menu's panel, as wide as it.")
        attachScreenshot(named: "The mention menu, the design the command menu shares")
        clearComposer()
        XCTAssertTrue(waitForDisappearance(mentionMenu))

        // /mcp: choosing a server mentions it.
        composer.typeText("/mcp")
        XCTAssertTrue(element("slash-item-mcp-slash-docs").waitToExist(timeout: 10), "Typing /mcp lists the MCP servers.")
        XCTAssertTrue(element("slash-item-mcp-slash-remote").exists)
        XCTAssertEqual(accessibleLabelOrValue(of: element("slash-menu-title")), "MCP servers")
        let claudeSignIn = element("slash-signin-claude-mcp-slash-remote")
        XCTAssertTrue(claudeSignIn.waitToExist(timeout: 30), "A server Claude needs a sign-in to shows a Sign in button for Claude.")
        XCTAssertTrue(element("slash-signin-codex-mcp-slash-remote").exists, "and one for Codex, on the same row.")
        XCTAssertFalse(element("slash-signin-claude-mcp-slash-docs").exists, "A server that needs no sign-in has no button.")
        XCTAssertTrue(element("slash-gear-mcp-slash-docs").isEnabled, "Every server has a gear.")
        attachScreenshot(named: "/mcp lists servers, with Sign in buttons and gears")
        attachElementScreenshot(menu, named: "/mcp list with sign-in buttons")
        composer.typeText(" doc")
        XCTAssertTrue(waitForDisappearance(element("slash-item-mcp-slash-remote")), "Text after a space narrows the servers.")
        clickRow(element("slash-item-mcp-slash-docs"))
        XCTAssertTrue(waitUntil({ (composer.value as? String) == "@slash-docs " }, timeout: 5), "Choosing a server mentions it in place of the command.")
        XCTAssertTrue(waitForDisappearance(menu))

        // The gear opens the server's editor on the MCP page.
        composer.typeText("/mcp")
        clickRow(element("slash-gear-mcp-slash-remote"))
        XCTAssertTrue(element("mcp-page").waitToExist(timeout: 10), "The gear opens the MCP page.")
        XCTAssertTrue(element("mcp-editor-panel").waitToExist(timeout: 10), "with the server's editor open.")
        XCTAssertEqual(accessibleLabelOrValue(of: element("mcp-editor-title")), "slash-remote", "The editor is the server's own.")
        attachScreenshot(named: "The /mcp gear opens the server's editor")
        element("mcp-editor-cancel").click()
        XCTAssertTrue(waitForDisappearance(element("mcp-editor-panel")))
        element("skills-back-button").click()
        XCTAssertTrue(waitForDisappearance(element("skills-page"), timeout: 10))
        XCTAssertEqual(composer.value as? String, "@slash-docs ", "The gear removes the typed command.")

        // Sign in opens the MCP page on that server and starts that agent's sign-in.
        composer.click()
        composer.typeText("/mcp")
        let signIn = element("slash-signin-claude-mcp-slash-remote")
        XCTAssertTrue(signIn.waitToExist(timeout: 30))
        clickRow(signIn)
        XCTAssertTrue(element("mcp-page").waitToExist(timeout: 10), "Sign in opens the MCP page.")
        // The page narrows the list once its server catalog has loaded, a moment after it shows.
        XCTAssertTrue(waitUntil({ (self.element("mcp-search").value as? String) == "slash-remote" }, timeout: 10),
                      "The page is narrowed to the server: \(String(describing: element("mcp-search").value))")
        let pageBadge = element("mcp-signin-slash-remote-claude")
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: pageBadge).contains("Waiting for sign-in") }, timeout: 20),
                      "Claude's sign-in to the server has started.")
        func logged(_ path: String) -> [[String: String]] {
            ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: String]
            }
        }
        XCTAssertTrue(waitUntil({ logged(claude.path + ".mcp-authenticate") == [["serverName": "slash-remote"]] }, timeout: 20),
                      "Claude Code is asked to sign in to that server only.")
        XCTAssertTrue(logged(codexPath + ".mcp-login").isEmpty, "Codex is not asked.")
        attachScreenshot(named: "/mcp Sign in starts Claude's sign-in on the MCP page")
        element("skills-back-button").click()
        XCTAssertTrue(waitForDisappearance(element("skills-page"), timeout: 10))
        XCTAssertEqual(composer.value as? String, "@slash-docs ", "Sign in removes the typed command.")

        // /skill: choosing a skill mentions it; its gear opens its editor.
        composer.click()
        composer.typeText("/skill slash")
        let skillRow = element("slash-item-skill-slash-skill")
        XCTAssertTrue(skillRow.waitToExist(timeout: 10), "Typing /skill lists the skills.")
        XCTAssertTrue(element("slash-gear-skill-slash-skill").isEnabled, "A repository skill's gear can open its editor.")
        attachElementScreenshot(menu, named: "/skill list narrowed by its filter")
        composer.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitUntil({ (composer.value as? String) == "@slash-docs @slash-skill " }, timeout: 5), "Return mentions the highlighted skill in place of the command.")
        composer.typeText("/skill")
        clickRow(element("slash-gear-skill-slash-skill"))
        XCTAssertTrue(element("skill-editor-panel").waitToExist(timeout: 10), "The skill's gear opens its editor on the Skills page.")
        XCTAssertEqual(accessibleLabelOrValue(of: element("skill-editor-name")), "slash-skill", "The editor is that skill's.")
        attachScreenshot(named: "The /skill gear opens the skill's editor")
        element("skill-editor-cancel").click()
        XCTAssertTrue(waitForDisappearance(element("skill-editor-panel")))
        element("skills-back-button").click()
        XCTAssertTrue(waitForDisappearance(element("skills-page"), timeout: 10))
        XCTAssertEqual(composer.value as? String, "@slash-docs @slash-skill ")
        clearComposer()

        // /login lists both agents, the task's own first; choosing one starts its sign-in.
        composer.typeText("/login")
        XCTAssertTrue(element("slash-item-login-claude").waitToExist(timeout: 10))
        XCTAssertTrue(element("slash-item-login-codex").exists)
        XCTAssertLessThan(element("slash-item-login-claude").frame.minY, element("slash-item-login-codex").frame.minY, "The task's own agent comes first.")
        attachElementScreenshot(menu, named: "/login lists both agents, the task's own first")
        composer.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(menu), "Escape closes the menu.")
        XCTAssertEqual(composer.value as? String, "/login", "Escape keeps the typed text.")
        clearComposer()
        try JSONSerialization.data(withJSONObject: ["loggedIn": false]).write(to: claudeAuth)
        composer.typeText("Before /login")
        clickRow(element("slash-item-login-claude"))
        XCTAssertTrue(waitUntil({ (composer.value as? String) == "Before " }, timeout: 5), "Choosing an agent removes the typed command.")
        XCTAssertTrue(waitUntil({ ((try? String(contentsOf: claudeAuth, encoding: .utf8)) ?? "").contains("claude-second@example.com") }, timeout: 20),
                      "Choosing Claude runs Claude Code's sign-in.")
        clearComposer()

        // /plugin: Create Plugin, then the user's plugins with edit, delete and a settings gear.
        composer.typeText("/plugin")
        let create = element("slash-item-create-plugin")
        XCTAssertTrue(create.waitToExist(timeout: 10), "Typing /plugin offers Create Plugin.")
        XCTAssertTrue(element("slash-item-plugin-slash-panel").exists, "and lists the user's plugins.")
        XCTAssertTrue(element("slash-item-plugin-slash-doomed").exists)
        XCTAssertFalse(element("slash-item-plugin-scheduled-tasks").exists, "Built-in plugins are not listed.")
        XCTAssertLessThan(create.frame.minY, element("slash-item-plugin-slash-panel").frame.minY, "Create Plugin comes first.")
        XCTAssertTrue(element("slash-edit-plugin-slash-panel").isEnabled, "Each plugin has an edit button.")
        XCTAssertTrue(element("slash-delete-plugin-slash-panel").isEnabled, "and a delete button.")
        let pluginGear = element("slash-gear-plugin-slash-panel")
        XCTAssertTrue(pluginGear.exists, "and a settings gear,")
        XCTAssertFalse(pluginGear.isEnabled, "disabled until plugins have settings.")
        XCTAssertTrue(element("slash-item-plugin-slash-off").exists, "A disabled plugin is listed too,")
        XCTAssertEqual(element("slash-item-plugin-slash-off").value as? String, "Conversation sidebar toolbar (Disabled)", "marked as disabled.")
        XCTAssertEqual(element("slash-item-plugin-slash-panel").value as? String, "Conversation sidebar toolbar", "An enabled plugin isn't marked.")
        attachScreenshot(named: "/plugin offers Create Plugin and the user's plugins")
        attachElementScreenshot(menu, named: "/plugin list with edit, delete and settings")
        clickRow(element("slash-delete-plugin-slash-doomed"))
        let confirm = app.dialogs.buttons["Delete"].firstMatch
        XCTAssertTrue(confirm.waitToExist(timeout: 5), "Deleting asks for confirmation.")
        XCTAssertTrue(app.dialogs.staticTexts["Delete the plugin Slash Doomed?"].exists, "The confirmation names the plugin.")
        confirm.click()
        XCTAssertTrue(waitUntil({ (try? self.installedPluginIDs())?.contains("slash-doomed") == false }, timeout: 10), "Confirming deletes the plugin.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: pluginsFolder.appendingPathComponent("slash-doomed").path))
        XCTAssertTrue(waitUntil({ (composer.value as? String ?? "").isEmpty }, timeout: 5), "Delete removes the typed command.")
        composer.click()
        composer.typeText("/plugin")
        XCTAssertTrue(create.waitToExist(timeout: 10))
        XCTAssertFalse(element("slash-item-plugin-slash-doomed").exists, "A deleted plugin is no longer listed.")
        clickRow(element("slash-edit-plugin-slash-panel"))
        XCTAssertTrue(app.staticTexts["Plugin editor"].waitToExist(timeout: 15), "Edit opens the plugin's editor conversation.")
        let editors = try XCTUnwrap((try runCLI(["plugin", "sessions"])["result"] as? [String: Any])?["sessions"] as? [[String: Any]])
        XCTAssertTrue(editors.contains { $0["authoredPluginID"] as? String == "slash-panel" }, "The editor is that plugin's.")
        attachScreenshot(named: "Edit in /plugin opens the plugin's editor")
        element("back-to-board-button").click()
        openTask(named: "Slash task")
        XCTAssertTrue(composer.waitToExist(timeout: 10))
        XCTAssertTrue(waitUntil({ (composer.value as? String ?? "").isEmpty }, timeout: 5), "Edit removes the typed command.")
        composer.click()
        composer.typeText("/plugin")
        XCTAssertTrue(create.waitToExist(timeout: 10))
        composer.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element("plugin-mode-banner").waitToExist(timeout: 10), "Create Plugin turns on Add Plugin mode.")
        XCTAssertTrue(try pluginMode())
        XCTAssertTrue(waitUntil({ (composer.value as? String ?? "").isEmpty }, timeout: 5), "Create Plugin removes the typed command.")
        attachScreenshot(named: "Create Plugin turns on Add Plugin mode")
        element("plugin-mode-close").click()
        XCTAssertTrue(waitForDisappearance(element("plugin-mode-banner")))

        // On a Codex task, /goal can be chosen and opens the goal entry.
        openTask(named: "Slash Codex task")
        let codexComposer = element("message-composer")
        XCTAssertTrue(codexComposer.waitToExist(timeout: 10))
        codexComposer.click()
        codexComposer.typeText("/skill slash")
        let systemGear = element("slash-gear-skill-slash-system-skill")
        XCTAssertTrue(systemGear.waitToExist(timeout: 10), "Codex's built-in skills are listed on a Codex task.")
        XCTAssertFalse(systemGear.isEnabled, "A built-in skill's gear is disabled.")
        XCTAssertTrue(element("slash-gear-skill-slash-skill").isEnabled)
        attachElementScreenshot(menu, named: "/skill on a Codex task: a built-in skill's gear is disabled")
        codexComposer.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(menu))
        codexComposer.typeKey("a", modifierFlags: .command)
        codexComposer.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(waitUntil({ (codexComposer.value as? String ?? "").isEmpty }, timeout: 5))

        // On a Codex task, /login lists Codex first; choosing it runs Codex's sign-in, which returns a link to open.
        try JSONSerialization.data(withJSONObject: ["loggedIn": false, "email": NSNull(), "used": [0, 0]]).write(to: codexAccount)
        codexComposer.typeText("/login")
        let codexLogin = element("slash-item-login-codex")
        XCTAssertTrue(codexLogin.waitToExist(timeout: 10))
        XCTAssertLessThan(codexLogin.frame.minY, element("slash-item-login-claude").frame.minY, "The Codex task's own agent comes first.")
        attachElementScreenshot(menu, named: "/login on a Codex task lists Codex first")
        clickRow(codexLogin)
        XCTAssertTrue(waitUntil({ (codexComposer.value as? String ?? "").isEmpty }, timeout: 5), "Choosing Codex removes the typed command.")
        XCTAssertTrue(waitUntil({ ((try? String(contentsOf: codexAccount, encoding: .utf8)) ?? "").contains("codex-second@example.com") }, timeout: 20),
                      "Choosing Codex runs Codex's sign-in.")
        XCTAssertFalse(element("codex-chat-error").exists, "Opening the sign-in link succeeds.")

        codexComposer.typeText("/go")
        let codexGoal = element("slash-command-goal")
        XCTAssertTrue(codexGoal.waitToExist(timeout: 10))
        XCTAssertTrue(codexGoal.isEnabled, "Codex runs goal mode.")
        XCTAssertEqual(codexGoal.value as? String, "Turn on goal mode", "An enabled /goal shows its description, not an unsupported reason.")
        codexComposer.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitUntil({ (codexComposer.value as? String ?? "").isEmpty }, timeout: 5), "Choosing /goal removes the typed command.")
        XCTAssertTrue(waitUntil({ self.isModeOn("conversation-goal-button") }, timeout: 5), "Choosing /goal opens the goal entry.")
        attachScreenshot(named: "Choosing /goal on a Codex task opens the goal entry")

        // OpenCode has no goal mode: its /goal row is disabled, says why and does nothing.
        element("back-to-board-button").click()
        openTask(named: "Slash OpenCode task")
        let openCodeComposer = element("message-composer")
        XCTAssertTrue(waitUntil({ openCodeComposer.exists && openCodeComposer.isHittable }, timeout: 15))
        XCTAssertTrue(waitUntil({ self.element("conversation-provider-menu").label.contains("OpenCode") }, timeout: 10), "The window shows the task's OpenCode provider.")
        openCodeComposer.click()
        openCodeComposer.typeKey("a", modifierFlags: .command)
        openCodeComposer.typeKey(.delete, modifierFlags: [])
        openCodeComposer.typeText("/go")
        let openCodeGoal = element("slash-command-goal")
        XCTAssertTrue(openCodeGoal.waitToExist(timeout: 10))
        XCTAssertFalse(openCodeGoal.isEnabled, "OpenCode can't run goal mode, so /goal can't be chosen.")
        let openCodeReason = openCodeGoal.value as? String ?? ""
        XCTAssertTrue(openCodeReason.contains("isn't supported by OpenCode"), "The row says why: \(openCodeReason)")
        attachElementScreenshot(menu, named: "Command menu with /goal disabled on OpenCode")
        clickRow(openCodeGoal)
        XCTAssertFalse(waitUntil({ (openCodeComposer.value as? String) != "/go" }, timeout: 2), "A disabled command does nothing when clicked.")
        XCTAssertTrue(menu.exists, "and the menu stays open.")
        openCodeComposer.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(menu))
        openCodeComposer.typeKey("a", modifierFlags: .command)
        openCodeComposer.typeKey(.delete, modifierFlags: [])

        let listed = try XCTUnwrap(try runCLI(["slash-commands", "list", "--task", taskID])["result"] as? [String: Any])
        let commands = try XCTUnwrap(listed["commands"] as? [[String: Any]])
        XCTAssertEqual(commands.compactMap { $0["name"] as? String }, ["mcp", "plan", "goal", "skill", "login", "plugin"])
        XCTAssertEqual(Set(commands.compactMap { $0["pluginID"] as? String }), ["built-in-commands"], "Every command is the Built-in Commands plugin's.")
        XCTAssertEqual(commands.first { $0["name"] as? String == "goal" }?["enabled"] as? Bool, true, "Claude runs goal mode.")
        let openCodeListed = try XCTUnwrap(try runCLI(["slash-commands", "list", "--task", openCodeTaskID])["result"] as? [String: Any])
        let openCodeListedGoal = try XCTUnwrap((openCodeListed["commands"] as? [[String: Any]])?.first { $0["name"] as? String == "goal" })
        XCTAssertEqual(openCodeListedGoal["enabled"] as? Bool, false, "OpenCode can't run goal mode.")
        XCTAssertTrue((openCodeListedGoal["disabledReason"] as? String ?? "").contains("isn't supported by OpenCode"))
        let planRun = try XCTUnwrap(try runCLI(["slash-commands", "run", "--task", taskID, "--command", "plan"])["result"] as? [String: Any])
        let planCalls = try XCTUnwrap(planRun["hostCalls"] as? [[String: Any]])
        XCTAssertEqual(planCalls.compactMap { $0["name"] as? String }, ["composer.setMode"], "/plan is one host call that turns plan mode on.")
        let goalRun = try XCTUnwrap(try runCLI(["slash-commands", "run", "--task", taskID, "--command", "goal"])["result"] as? [String: Any])
        XCTAssertEqual((goalRun["hostCalls"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["composer.setMode"], "/goal on Claude turns goal mode on.")
        assertCLIError(try runCLI(["slash-commands", "run", "--task", openCodeTaskID, "--command", "goal"], expectedStatus: 1), code: "unavailable")

        // Disabling the Built-in Commands plugin takes its commands out of the composer.
        _ = try runCLI(["plugin", "disable", "--id", "built-in-commands"])
        openTask(named: "Slash task")
        XCTAssertTrue(composer.waitToExist(timeout: 10))
        clearComposer()
        composer.typeText("/")
        XCTAssertFalse(menu.waitToExist(timeout: 3), "With no plugin's commands, / opens no menu.")
        clearComposer()
        _ = try runCLI(["plugin", "enable", "--id", "built-in-commands"])
        composer.typeText("/")
        XCTAssertTrue(menu.waitToExist(timeout: 10), "Enabled again, its commands are back.")
        XCTAssertEqual(slashRows(), ["mcp", "plan", "goal", "skill", "login", "plugin"])
        assertCLIError(try runCLI(["slash-commands", "list"], expectedStatus: 2), code: "invalid_argument")
        assertCLIError(try runCLI(["slash-commands", "list", "--task", UUID().uuidString], expectedStatus: 3), code: "not_found")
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
        launchApp(defaultParent: fixture.parent.path)
        let taskID = try XCTUnwrap((try runCLI([
            "task", "create", "--title", "Headless task", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String)
        func pluginRecords() throws -> [String: [String: Any]] {
            let plugins = (try runCLI(["plugin", "list"])["result"] as? [String: Any])?["plugins"] as? [[String: Any]] ?? []
            return Dictionary(uniqueKeysWithValues: plugins.compactMap { plugin in (plugin["id"] as? String).map { ($0, plugin) } })
        }
        let record = try XCTUnwrap(try pluginRecords()["note-commands"])
        XCTAssertEqual(record["presentation"] as? String, "headless")
        XCTAssertEqual(record["valid"] as? Bool, true, "\(record["errors"] ?? "")")

        let menu = element("slash-menu")
        let composer = element("message-composer")
        let planButton = element("conversation-plan-button")
        let allCommands = ["mcp", "plan", "goal", "skill", "login", "plugin", "greet", "notes", "later", "broken"]
        func clearComposer() {
            composer.click()
            composer.typeKey("a", modifierFlags: .command)
            composer.typeKey(.delete, modifierFlags: [])
            XCTAssertTrue(waitUntil({ (composer.value as? String ?? "").isEmpty }, timeout: 5))
        }
        func slashRows() -> [String] {
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "slash-command-")).allElementsBoundByIndex
                .filter { $0.exists }.sorted { $0.frame.minY < $1.frame.minY }
                .map { String($0.identifier.dropFirst("slash-command-".count)) }
        }
        /// A real click at the row's center: XCUITest reports rows of the floating menu as not hittable.
        func clickRow(_ row: XCUIElement) {
            XCTAssertTrue(row.waitToExist(timeout: 10), "\(row) shows.")
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        }

        openTask(named: "Headless task")
        XCTAssertTrue(composer.waitToExist(timeout: 10))
        XCTAssertTrue(planButton.waitToExist(timeout: 10))
        XCTAssertFalse(element("plugin-entry-note-commands").exists, "A headless plugin has no button in the composer.")
        composer.click()
        composer.typeText("/")
        XCTAssertTrue(menu.waitToExist(timeout: 10), "Typing / opens the command menu.")
        XCTAssertTrue(waitUntil({ slashRows() == allCommands }, timeout: 10), "The plugin's commands follow the built-in ones: \(slashRows())")
        let later = element("slash-command-later")
        XCTAssertFalse(later.isEnabled, "The available handler disables /later.")
        XCTAssertEqual(later.value as? String, "Not yet", "The row shows the reason.")
        attachScreenshot(named: "A headless plugin's commands follow the built-in ones")
        attachElementScreenshot(menu, named: "The command menu with /greet, /notes and a disabled /later")
        clickRow(later)
        XCTAssertFalse(waitUntil({ (composer.value as? String) != "/" }, timeout: 2), "A disabled command does nothing when clicked.")
        XCTAssertTrue(menu.exists, "and the menu stays open.")

        // A command without a list runs at once; its text replaces the command.
        composer.typeText("g")
        XCTAssertTrue(waitUntil({ slashRows() == ["goal", "greet"] }, timeout: 5), "Typing narrows the commands by prefix.")
        clickRow(element("slash-command-greet"))
        XCTAssertTrue(waitUntil({ (composer.value as? String) == "Hello from Headless task " }, timeout: 10),
                      "/greet's text replaces the command: \(composer.value as? String ?? "")")
        XCTAssertTrue(waitForDisappearance(menu))
        clearComposer()

        // A handler that throws shows its message under the composer and removes the typed command.
        composer.typeText("Keep /bro")
        clickRow(element("slash-command-broken"))
        XCTAssertTrue(waitUntil({ (composer.value as? String) == "Keep " }, timeout: 10), "The failed command is removed: \(composer.value as? String ?? "")")
        let failure = element("codex-chat-error")
        XCTAssertTrue(failure.waitToExist(timeout: 10), "The failure shows under the composer.")
        XCTAssertTrue(accessibleLabelOrValue(of: failure).contains("Broken on purpose"), accessibleLabelOrValue(of: failure))
        attachScreenshot(named: "A failing command shows its error under the composer")
        clearComposer()

        // A command with a list shows the items its list handler builds through task.get.
        composer.typeText("/notes")
        let titleNote = element("slash-item-note-title")
        XCTAssertTrue(titleNote.waitToExist(timeout: 10), "Typing /notes lists its items.")
        XCTAssertTrue(element("slash-item-note-plain").exists)
        XCTAssertEqual(accessibleLabelOrValue(of: element("slash-menu-title")), "Notes")
        XCTAssertEqual(titleNote.value as? String, "Headless task", "The item's detail is the task title the plugin read.")
        XCTAssertTrue(element("slash-plan-note-title").exists, "The item has its button.")
        XCTAssertFalse(element("slash-plan-note-plain").exists, "An item without buttons has none.")
        attachScreenshot(named: "/notes lists the items the plugin built from task.get")
        attachElementScreenshot(menu, named: "/notes list with an item button")
        composer.typeText(" heading")
        XCTAssertTrue(waitForDisappearance(element("slash-item-note-plain")), "The filter matches the item's keywords.")
        clickRow(titleNote)
        XCTAssertTrue(waitUntil({ (composer.value as? String) == "Note: Headless task " }, timeout: 10),
                      "Choosing an item inserts its choose text: \(composer.value as? String ?? "")")
        XCTAssertTrue(waitForDisappearance(menu))
        clearComposer()

        // An item's button calls the press handler, which turns plan mode on.
        XCTAssertFalse(isModeOn("conversation-plan-button"), "The task starts outside plan mode.")
        composer.typeText("/notes")
        let notePlanButton = element("slash-plan-note-title")
        XCTAssertTrue(notePlanButton.waitToExist(timeout: 10))
        notePlanButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(waitUntil({ self.isModeOn("conversation-plan-button") }, timeout: 10), "The press handler's composer.setMode turns plan mode on.")
        XCTAssertTrue(waitUntil({ (composer.value as? String ?? "").isEmpty }, timeout: 5), "Pressing removes the typed command.")
        attachScreenshot(named: "The item's button turned plan mode on through the plugin")
        clearComposer()

        // A disabled plugin's commands aren't offered.
        _ = try runCLI(["plugin", "disable", "--id", "note-commands"])
        composer.typeText("/")
        XCTAssertTrue(waitUntil({ slashRows() == Array(allCommands.prefix(6)) }, timeout: 10), "Disabling the plugin removes its commands: \(slashRows())")
        clearComposer()
        _ = try runCLI(["plugin", "enable", "--id", "note-commands"])
        composer.typeText("/")
        XCTAssertTrue(waitUntil({ slashRows() == allCommands }, timeout: 10), "Enabling it restores them: \(slashRows())")
        clearComposer()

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
        _ = try runCLI(["plugin", "refresh"])
        let records = try pluginRecords()
        let expectedErrors = [
            "no-commands": "needs at least one command",
            "headless-board": "its placement must be \"composerActions\"",
            "plan-again": "/plan is a built-in command.",
            "never-registered": "never calls Playhouse.commands.register(\"ghost\"",
        ]
        for (pluginID, error) in expectedErrors {
            let errors = records[pluginID]?["errors"] as? [String] ?? []
            XCTAssertEqual(records[pluginID]?["valid"] as? Bool, false, pluginID)
            XCTAssertTrue(errors.contains { $0.contains(error) }, "\(pluginID): \(errors)")
        }
        XCTAssertEqual(records["flaky-commands"]?["valid"] as? Bool, true)
        composer.typeText("/")
        let flaky = element("slash-command-flaky")
        XCTAssertTrue(flaky.waitToExist(timeout: 10), "The window read the refreshed plugins.")
        XCTAssertFalse(flaky.isEnabled, "A failing available handler disables the plugin's commands.")
        XCTAssertTrue((flaky.value as? String ?? "").contains("Can't tell yet"), "The row shows the error: \(flaky.value as? String ?? "")")
        let refreshedCommands = Array(allCommands.prefix(6)) + ["flaky"] + Array(allCommands.dropFirst(6))
        XCTAssertEqual(slashRows(), refreshedCommands, "Invalid plugins offer no commands.")
        attachElementScreenshot(menu, named: "A failing available handler lists /flaky disabled with its error")
        let entries = (try runCLI(["slash-commands", "list", "--task", taskID])["result"] as? [String: Any])?["commands"] as? [[String: Any]] ?? []
        XCTAssertEqual(entries.first { $0["name"] as? String == "plan" }?["pluginID"] as? String, "built-in-commands", "/plan stays the built-in one.")
    }
    // case-contract: test_task_reply_shows_turn_token_usage | An ordinary task's conversation shows what each turn cost under the turn's last reply, as the standalone chat does. Before any turn the task's history marks no message; after two Claude fixture turns (Tell me a story.) the history marks only each turn's last assistant reply, with that turn's recorded usage exactly as its Token Stats row (1,000 input, 200 output, 300 cache read, 100 cache write), leaving the prompts and the turns' earlier replies unmarked. `task token-usage --turn` for each task turn lists only that turn's row (1,600 tokens) with the model calls only its own requests made in the task's one session (3 model calls, all main agent), and an unknown turn is not_found. In the open task, each turn sent from the composer shows a token line (1.6K tokens (input 1.1K / 300, output 200)) directly beneath its last reply, below the reply's own call line on the line with its time, whose tooltip names the turn's total and its parts and explains that the number after the slash is the cached input, while the prompts show none, and each turn keeps its own counter after the next turn; clicking the first turn's counter opens the window's Token Stats modal for that turn alone, with its total (1,600, not the task's 3,200), only its own turn row and its 3 model calls, which Done closes, leaving the task open, and the second turn's counter opens its own row. The history marking and the counter are Playhouse-owned and read the turn rows that the shared recording path writes for both Claude and Codex, so one representative provider (Claude) covers the case.
    func test_task_reply_shows_turn_token_usage() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-task-turn-token-usage")
        let executable = try XCTUnwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        // The fixture logs each turn's requests in the task's session file here, which a turn's Token
        // Stats read; the window's own bridge requests take the directory from PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR.
        let claudeConfig = dataDirectory.appendingPathComponent("claude-config").path
        environment["CLAUDE_CONFIG_DIR"] = claudeConfig
        environment["PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR"] = claudeConfig
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let title = "Task turn tokens"
        let taskID = try XCTUnwrap((try runCLI([
            "task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String)
        _ = try runCLI(["task", "draft", taskID, "--text", ""])
        openTask(named: title)
        waitForConversationLoad()
        let counters = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "message-token-usage-"))
        XCTAssertEqual(counters.count, 0, "A task with no turn has no reply to show tokens under.")

        // "Tell me a story." reports its outcome, so each send is exactly one Claude turn.
        let prompt = "Tell me a story."
        func send() {
            let earlier = fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt)
            sendFromComposer(prompt)
            XCTAssertTrue(waitUntil({
                self.fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt) > earlier && self.noTurnIsRunning()
            }, timeout: 30), "The task's turn should finish.")
        }
        func markedReplies() throws -> [(id: String, turnID: String, usage: [String: Int])] {
            let history = try XCTUnwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any])
            return try XCTUnwrap(history["messages"] as? [[String: Any]]).compactMap { message in
                guard let usage = message["turnTokenUsage"] as? [String: Int], let id = message["id"] as? String,
                      let turnID = message["turnID"] as? String else { return nil }
                return (id, turnID, usage)
            }
        }
        // A counter sits directly beneath its reply: below the reply's bubble and above whatever follows.
        func assertCounter(_ counter: XCUIElement, under replyID: String) {
            let reply = element("assistant-message-\(replyID)")
            XCTAssertTrue(reply.exists, "The marked reply is on screen.")
            // The reply's own call line sits on its time's line above it. The story's answer always carries its two calls (see test_claude_items_show_call_token_usage).
            assertCallLineBesideTime(of: replyID, equals: "1.3K tokens in 2 calls (input 300 / 900, output 60)")
            XCTAssertGreaterThanOrEqual(counter.frame.minY, reply.frame.maxY - 2, "The counter sits under its reply.")
            XCTAssertLessThan(counter.frame.minY - reply.frame.maxY, 30, "The counter sits right under its reply.")
        }
        // Matches TURN_USAGE in scripts/fixtures/claude-code-fixture.py: 1,000 + 200 + 300 + 100, the
        // input before the slash with its cache write, the cached input after it.
        let description = "This turn used 1,600 tokens: input 1,100 / 300, output 200. In input, the number before the slash "
            + "was sent fresh (1,000 new, 100 written to the cache) and the number after the slash was read from the cache"

        send()
        let first = try XCTUnwrap(try markedReplies().first, "History marks the turn's last reply.")
        XCTAssertEqual(first.usage, ["inputTokens": 1_000, "outputTokens": 200, "cacheReadTokens": 300, "cacheCreationTokens": 100])
        let firstCounter = element("message-token-usage-\(first.id)")
        XCTAssertTrue(firstCounter.waitToExist(timeout: 15), "The task's reply shows its turn's tokens beneath it.")
        XCTAssertTrue(firstCounter.label.hasPrefix(description), "The counter's label names the turn's total, its parts and the slash: \(firstCounter.label)")
        // A macOS button folds its text into its own label, so the visible text is read off the screen.
        XCTAssertTrue(waitUntil({ self.elementTextContains(firstCounter, "1.6K tokens (input 1.1K / 300, output 200)") }, timeout: 5), "The counter reads the turn's total and its parts.")
        XCTAssertEqual(counters.count, 1, "Only the turn's last reply shows tokens; the prompt shows none.")
        assertCounter(firstCounter, under: first.id)
        // Hovering the line explains its slash in its tooltip, which ends by offering Token Stats.
        assertNativeHelpText(for: firstCounter, equals: description)
        XCTAssertTrue(nativeHelpTextIsVisible("Click for Token Stats"), "The tooltip offers Token Stats.")
        attachScreenshot(named: "The turn line's tooltip explains the slash")

        send()
        let marked = try markedReplies()
        XCTAssertEqual(marked.count, 2, "Each turn marks its own last reply.")
        XCTAssertEqual(marked.first?.id, first.id, "The first turn's reply keeps its mark.")
        XCTAssertNotEqual(marked[0].turnID, marked[1].turnID)
        let secondCounter = element("message-token-usage-\(marked[1].id)")
        XCTAssertTrue(secondCounter.waitToExist(timeout: 15), "The second reply shows its own turn's tokens.")
        XCTAssertTrue(waitUntil({ counters.count == 2 }, timeout: 10), "Each reply keeps its own counter.")
        assertCounter(secondCounter, under: marked[1].id)
        attachScreenshot(named: "A task's replies show their turn's tokens")
        attachRegionScreenshot([element("message-time-\(marked[1].id)"), element("assistant-message-\(marked[1].id)"), secondCounter], named: "The task reply's call line beside its time and its turn's counter beneath it")

        // The first turn's counter opens Token Stats for that turn alone, not the whole task (3,200).
        let calls = element("token-stats-total-calls")
        let turnRows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "token-stats-turn-"))
        firstCounter.click()
        XCTAssertTrue(element("token-stats").waitToExist(timeout: 10), "Clicking the counter opens Token Stats.")
        assertText("token-stats-total", equals: "1,600")
        XCTAssertTrue(element("token-stats-turn-\(first.turnID)").waitToExist(timeout: 5), "Token Stats lists the clicked turn.")
        XCTAssertFalse(element("token-stats-turn-\(marked[1].turnID)").exists, "Token Stats lists no other turn of the task.")
        XCTAssertEqual(turnRows.count, 1, "Token Stats lists only the clicked turn.")
        // Its model calls are only its own requests in the task's session, not the later turn's.
        XCTAssertTrue(calls.waitToExist(timeout: 10), "The turn's model calls are read from the task's session.")
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: calls) == "3 model calls · 3 main, 0 across 0 subagents" }, timeout: 10),
                      "The turn counts only its own requests: \(accessibleLabelOrValue(of: calls))")
        attachScreenshot(named: "The task reply's counter opens Token Stats for that turn alone")
        element("close-token-stats-button").click()
        XCTAssertTrue(waitUntil({ !self.element("token-stats").exists }, timeout: 5), "Done closes Token Stats.")
        XCTAssertTrue(element("task-view-title").exists, "The task stays open after Token Stats closes.")

        secondCounter.click()
        XCTAssertTrue(element("token-stats-turn-\(marked[1].turnID)").waitToExist(timeout: 10), "The second counter opens its own turn's row.")
        XCTAssertFalse(element("token-stats-turn-\(first.turnID)").exists, "The second turn's Token Stats leave out the first turn.")
        assertText("token-stats-total", equals: "1,600")
        element("close-token-stats-button").click()
        XCTAssertTrue(waitUntil({ !self.element("token-stats").exists }, timeout: 5), "Done closes Token Stats.")
    }
    // case-contract: test_claude_items_show_call_token_usage | Each message and tool call a Claude model call produced shows what that call cost: its new input, cached input, cache writes and output. After a Claude task turn (Show call tokens.) that writes commentary and reads README.md with a shell command in one call, runs Glob in a second, runs Playhouse's own outcome report in a third and answers in a fourth, the history marks each call once, on the last item it produced that the conversation shows: the shell call carries the first call's final usage (12 input, 1,000 cached, 0 cache write, 30 output), which arrives once the call's stream ends and replaces the 2 output tokens its content blocks streamed with, the Glob call the second's (20, 1,100, 50, 15), the report call, a timeline row with its command and place like any other tool call, the third's (9, 1,300, 0, 4) and the final answer, stored under its own final ID, the fourth's (5, 1,200, 0, 8), each as one call, while the commentary and the prompt carry none, a second read returns the same marks, and a second such turn marks its own items the same way. An earlier story turn (Tell me a story.), whose answer joins the text of its two calls, marks only that answer, with both calls summed (2 calls: 220 input, 900 cached, 80 cache write, 60 output). A paged read (--limit) that splits these turns gives every item it holds the same marks as the full read. A standalone chat turn with the same prompt, whose report is its chat page close-turn, marks its shell call, Glob call, report call and answer the same way, through the same history read. Each line reads its calls' total, then the input sent fresh (cache writes included), a slash and the cached input, then the output, so its parts add up to the total. In the open task an answer shows its own calls' line on the line with its time, above the answer: the story answer's 1.3K tokens in 2 calls (input 300 / 900, output 60) and the call-tokens answer's 1.2K tokens (input 5 / 1.2K, output 8), and an answer that ends its turn also shows the whole turn's token counter directly beneath it; in the turn's Worked for the commentary shows no line, and the shell call's, the Glob call's and the report call's rows, which are collapsed, show none until expanded, when each shows its call's line at its bottom, beside its duration (1K tokens (input 12 / 1K, output 30); 1.2K tokens (input 70 / 1.1K, output 15); 1.3K tokens (input 9 / 1.3K, output 4)), hidden again once collapsed, and hovering the Glob call's line shows a tooltip with its exact counts that explains the number after the slash is the cached input. After the second turn the first turn's calls, loaded on an earlier page as the reader scrolls up, render inline with the same marks: the Glob call, which does not collapse, shows its line at its bottom, while the shell call, which collapses, shows none until expanded, and the outcome report renders inline as a shell call showing its task outcome command and, once shown, its own call's line (1.3K tokens (input 9 / 1.3K, output 4)). The standalone chat shows its answer's call line beside its time, wrapped in its narrow column rather than cut off, and its turn's counter beneath the answer the same way. Claude reports each call's usage on the events of its content blocks with the call's message ID, a Claude-specific path, so Codex has its own case.
    func test_claude_items_show_call_token_usage() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-call-tokens")
        let executable = try XCTUnwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let title = "Call tokens"
        let taskID = try XCTUnwrap((try runCLI([
            "task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String)
        _ = try runCLI(["task", "draft", taskID, "--text", ""])
        openTask(named: title)
        waitForConversationLoad()
        let prompt = "Show call tokens."
        func send() {
            let earlier = fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt)
            sendFromComposer(prompt)
            XCTAssertTrue(waitUntil({
                self.fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt) > earlier && self.noTurnIsRunning()
            }, timeout: 30), "The call-tokens turn should finish.")
        }
        // The story's answer joins the text of its two calls, so its line names both.
        let story = "Tell me a story."
        let storyTurns = fixtureTurnCount(URL(fileURLWithPath: executable), containing: story)
        sendFromComposer(story)
        XCTAssertTrue(waitUntil({
            self.fixtureTurnCount(URL(fileURLWithPath: executable), containing: story) > storyTurns && self.noTurnIsRunning()
        }, timeout: 30), "The story turn should finish.")
        let storyHistory = try XCTUnwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any])
        let storyAnswer = try XCTUnwrap((storyHistory["messages"] as? [[String: Any]] ?? []).last {
            $0["role"] as? String == "assistant" && $0["callTokenUsage"] != nil
        }?["id"] as? String)
        // The answer's own calls sit on its time's line; the turn's counter sits under it.
        let storyCounter = element("message-token-usage-\(storyAnswer)")
        XCTAssertTrue(storyCounter.waitToExist(timeout: 15), "The story's answer shows its turn's tokens.")
        let storyLine = assertCallLineBesideTime(of: storyAnswer, equals: "1.3K tokens in 2 calls (input 300 / 900, output 60)")
        attachRegionScreenshot([storyLine, element("assistant-message-\(storyAnswer)"), storyCounter], named: "An answer two calls wrote names both beside its time")

        send()
        let turn = try callTokensTurn(conversationID: taskID, prompt: prompt, index: 0)
        // The answer ends its turn: its own call sits on its time's line, the turn's counter under it.
        let turnCounter = element("message-token-usage-\(turn.answer)")
        XCTAssertTrue(turnCounter.waitToExist(timeout: 15), "The answer shows its turn's tokens.")
        XCTAssertFalse(turnCounter.label.contains("own call"), "The turn's counter names only the turn: \(turnCounter.label)")
        let answerLine = assertCallLineBesideTime(of: turn.answer, equals: "1.2K tokens (input 5 / 1.2K, output 8)")
        let answer = element("assistant-message-\(turn.answer)")
        XCTAssertGreaterThanOrEqual(turnCounter.frame.minY, answer.frame.maxY - 2, "The turn's line sits under its answer.")
        XCTAssertLessThan(turnCounter.frame.minY - answer.frame.maxY, 30, "The turn's line sits right under its answer.")
        attachRegionScreenshot([answerLine, answer, turnCounter], named: "The answer's call tokens beside its time and the turn's beneath it")

        // The finished turn folds its commentary and calls into Worked for, where each row is collapsed.
        let disclosure = element("codex-activity-disclosure")
        XCTAssertTrue(disclosure.waitToExist(timeout: 10))
        XCTAssertTrue(expandActivityDetails(disclosure), "Worked for expands.")
        XCTAssertTrue(element("codex-activity-details").waitToExist(timeout: 5), "Worked for expands.")
        openToolCallGroup("codex-activity-tool-group-\(turn.read)")
        XCTAssertFalse(element("conversation-item-token-usage-\(turn.commentary)").exists, "The commentary's call is shown on its Read call.")
        // The shell call's output is its call's final 30, not the 2 its blocks streamed with, and
        // Playhouse's own outcome report is a row like any other, with its own call's tokens.
        for (call, label) in [
            (turn.read, "1K tokens (input 12 / 1K, output 30)"), (turn.glob, "1.2K tokens (input 70 / 1.1K, output 15)"),
            (turn.report, "1.3K tokens (input 9 / 1.3K, output 4)"),
        ] {
            let line = element("conversation-item-token-usage-\(call)")
            XCTAssertTrue(element("codex-activity-row-\(call)").waitToExist(timeout: 5), "Worked for lists the call.")
            XCTAssertFalse(line.exists, "A collapsed row shows no tokens.")
            element("codex-activity-toggle-\(call)").click()
            XCTAssertTrue(line.waitToExist(timeout: 5), "An expanded row shows its call's tokens.")
            XCTAssertEqual(accessibleLabelOrValue(of: line), label)
            let row = element("codex-activity-row-\(call)")
            XCTAssertLessThan(row.frame.maxY - line.frame.maxY, 16, "The line sits at the bottom of the expanded row.")
            XCTAssertLessThan(abs(element("codex-activity-duration-\(call)").frame.midY - line.frame.midY), 4, "The line sits beside the row's duration.")
            if call == turn.glob {
                // Hovering the line explains its slash; the Glob call wrote 50 tokens to the cache.
                // The tooltip wraps over several lines, so it is read off the screen by its exact
                // count, which only it shows; the pointer rests on the line's text, not past it.
                app.activate()
                movePointerToHelpRunway(below: line)
                Thread.sleep(forTimeInterval: 1.5)
                line.hover()
                for dx in [0.1, 0.2, 0.15, 0.12] {
                    Thread.sleep(forTimeInterval: 0.2)
                    line.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.5)).hover()
                }
                XCTAssertTrue(waitUntil({
                    // Phrases from single tooltip lines: the tooltip covers the next row, whose text OCR can interleave.
                    self.screenTextContains("produced this used 1,185") && self.screenTextContains("the slash was read from the cache")
                }, timeout: 8), "Hovering the line shows its tooltip, which explains the slash.")
                attachScreenshot(named: "A call line's tooltip explains the slash")
                attachRegionScreenshot([row, line], named: "An expanded Worked for row with its call tokens at the bottom")
            }
            if call == turn.report {
                attachRegionScreenshot([row, line], named: "Playhouse's outcome report is a Worked for row with its own call tokens")
            }
            element("codex-activity-toggle-\(call)").click()
            XCTAssertTrue(waitUntil({ !line.exists }, timeout: 5), "Collapsing the row hides its tokens again.")
        }
        disclosure.click()

        // A later turn leaves the first one's calls inline, where only a call that collapses hides its tokens.
        send()
        XCTAssertTrue(revealWholeTranscript(), "The earlier turn should load as the reader scrolls up.")
        openToolCallGroup("conversation-tool-group-\(turn.read)")
        let globRow = element("conversation-tool-call-\(turn.glob)")
        XCTAssertTrue(scrollTranscriptUntilExists(globRow), "The first turn's Glob call renders inline.")
        let globLine = element("conversation-item-token-usage-\(turn.glob)")
        XCTAssertTrue(globLine.waitToExist(timeout: 5), "A call that does not collapse shows its tokens.")
        XCTAssertEqual(accessibleLabelOrValue(of: globLine), "1.2K tokens (input 70 / 1.1K, output 15)")
        XCTAssertLessThan(globRow.frame.maxY - globLine.frame.maxY, 12, "The line sits at the bottom of the call.")
        let readRow = element("conversation-tool-call-\(turn.read)")
        XCTAssertTrue(scrollTranscriptUntilExists(readRow), "The first turn's Read call renders inline.")
        let readLine = element("conversation-item-token-usage-\(turn.read)")
        XCTAssertFalse(readLine.exists, "A collapsed call shows no tokens.")
        element("conversation-tool-call-toggle-\(turn.read)").click()
        XCTAssertTrue(readLine.waitToExist(timeout: 5), "Expanding the call shows its tokens.")
        XCTAssertEqual(accessibleLabelOrValue(of: readLine), "1K tokens (input 12 / 1K, output 30)")
        XCTAssertLessThan(readRow.frame.maxY - readLine.frame.maxY, 12, "The line sits at the bottom of the expanded call.")
        attachScreenshot(named: "Inline tool calls show their call tokens")
        attachRegionScreenshot([readRow, globRow], named: "The expanded Read call and the Glob call with their tokens")
        element("conversation-tool-call-toggle-\(turn.read)").click()
        XCTAssertTrue(waitUntil({ !readLine.exists }, timeout: 5), "Collapsing the call hides its tokens again.")
        // Playhouse's own outcome report renders inline like any other shell call, with its command and its own tokens.
        let reportRow = element("conversation-tool-call-\(turn.report)")
        XCTAssertTrue(scrollTranscriptUntilExists(reportRow), "The first turn's outcome report renders inline.")
        XCTAssertTrue(accessibleLabelOrValue(of: element("conversation-tool-call-command-\(turn.report)")).contains("task outcome"), "The report row shows its command.")
        let reportLine = element("conversation-item-token-usage-\(turn.report)")
        if !reportLine.exists { element("conversation-tool-call-toggle-\(turn.report)").click() }
        XCTAssertTrue(reportLine.waitToExist(timeout: 5), "The report call shows its own tokens.")
        XCTAssertEqual(accessibleLabelOrValue(of: reportLine), "1.3K tokens (input 9 / 1.3K, output 4)")
        attachRegionScreenshot([reportRow, reportLine], named: "Playhouse's outcome report renders inline with its own call tokens")

        // The standalone chat draws its messages with the same rows; its entry is on the board.
        element("back-to-board-button").click()
        XCTAssertTrue(element("chat-sidebar-button").waitToExist(timeout: 10), "The board shows its Chat entry.")
        element("chat-sidebar-button").click()
        XCTAssertTrue(element("chat-sidebar").waitToExist(timeout: 10))
        let chatID = try XCTUnwrap((try runCLI(["chat", "open"])["result"] as? [String: Any])?["id"] as? String)
        let composer = element("message-composer")
        XCTAssertTrue(composer.waitToExist(timeout: 10))
        let earlier = fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt)
        typeIntoField(composer, text: prompt)
        element("send-message-button").click()
        XCTAssertTrue(waitUntil({
            self.fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt) > earlier && self.noTurnIsRunning()
        }, timeout: 30), "The chat turn should finish.")
        let chatTurn = try callTokensTurn(conversationID: chatID, prompt: prompt, index: 0)
        let chatLine = element("message-token-usage-\(chatTurn.answer)")
        XCTAssertTrue(chatLine.waitToExist(timeout: 15), "The chat's answer shows its turn's tokens.")
        let chatCallLine = assertCallLineBesideTime(of: chatTurn.answer, equals: "1.2K tokens (input 5 / 1.2K, output 8)")
        // The chat's column is narrow: the line wraps rather than cutting off its output, which the label alone wouldn't show.
        XCTAssertTrue(waitUntil({ self.elementTextContains(chatCallLine, "output 8)") }, timeout: 5), "The chat's call line shows all its numbers.")
        let chatAnswer = element("assistant-message-\(chatTurn.answer)")
        XCTAssertGreaterThanOrEqual(chatLine.frame.minY, chatAnswer.frame.maxY - 2, "The turn's line sits under the chat's answer.")
        XCTAssertLessThan(chatLine.frame.minY - chatAnswer.frame.maxY, 30, "The turn's line sits right under the chat's answer.")
        attachScreenshot(named: "The standalone chat's answer shows its call tokens")
        attachRegionScreenshot([chatCallLine, chatAnswer, chatLine], named: "The chat answer's call tokens beside its time and the turn's beneath it")
    }

    /// A reply's own call line: on the line with its time, above the reply's bubble.
    @discardableResult
    func assertCallLineBesideTime(of messageID: String, equals label: String? = nil, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let callLine = element("conversation-item-token-usage-\(messageID)")
        XCTAssertTrue(callLine.waitToExist(timeout: 10), "The reply shows its own call's tokens.", file: file, line: line)
        if let label { XCTAssertEqual(accessibleLabelOrValue(of: callLine), label, file: file, line: line) }
        let time = element("message-time-\(messageID)")
        XCTAssertTrue(time.exists, "The reply shows its time.", file: file, line: line)
        XCTAssertLessThan(abs(time.frame.midY - callLine.frame.midY), 4, "The call line sits on the time's line.", file: file, line: line)
        XCTAssertLessThanOrEqual(callLine.frame.maxY, element("assistant-message-\(messageID)").frame.minY + 2, "The call line sits above the reply.", file: file, line: line)
        return callLine
    }

    /// The items of one call-tokens turn, read from the conversation's history.
    func callTokensTurn(conversationID: String, prompt: String, index: Int) throws -> (answer: String, commentary: String, read: String, glob: String, report: String) {
        let history = try XCTUnwrap(try runCLI(["conversation", "history", conversationID])["result"] as? [String: Any])
        let messages = try XCTUnwrap(history["messages"] as? [[String: Any]])
        let activities = history["timelineActivities"] as? [[String: Any]] ?? []
        var turnIDs: [String] = []
        for message in messages where message["role"] as? String == "user" && message["text"] as? String == prompt {
            if let id = message["turnID"] as? String, !turnIDs.contains(id) { turnIDs.append(id) }
        }
        let turnID = try XCTUnwrap(turnIDs.indices.contains(index) ? turnIDs[index] : nil, "The conversation has the turn.")
        func message(_ phase: String) throws -> String {
            try XCTUnwrap(messages.first { $0["turnID"] as? String == turnID && $0["phase"] as? String == phase }?["id"] as? String)
        }
        func activity(_ prefix: String) throws -> String {
            try XCTUnwrap(activities.first { $0["turnID"] as? String == turnID && ($0["id"] as? String)?.hasPrefix(prefix) == true }?["id"] as? String)
        }
        return (try message("final_answer"), try message("commentary"), try activity("toolu_call_tokens_read_"), try activity("toolu_call_tokens_glob_"),
                try activity("toolu_call_tokens_report_"))
    }
    // case-contract: test_codex_items_show_call_token_usage | Each message and tool call a Codex model call produced shows what that call cost. After a Codex task turn whose app-server streams commentary and reports a first call's usage, streams a command and reports a second call's, then streams the answer and reports a third call's, the history marks the commentary with the first call (100 input, 700 cached, 0 cache write, 10 output; Codex's input count includes its cached part), the command with the second (200, 1,000, 0, 30) and the final answer, stored under its own final ID, with the third (100, 1,400, 0, 12), each as one call, while the prompt carries none, and a second such turn marks its own items the same way. In the open task the answer, which ends its turn, shows its own call's line on the line with its time, above the answer (1.5K tokens (input 100 / 1.4K, output 12)), and the turn's token counter directly beneath it (1,050 tokens: input 650 / 250, output 150); in the turn's Worked for, which the final answer folds closed and the reader opens, the commentary's progress panel shows 810 tokens (input 100 / 700, output 10) at its bottom, and the command row shows no line until expanded, when it shows 1.2K tokens (input 200 / 1K, output 30) at its bottom, beside its duration. Codex reports a call's usage once its items have started, without naming the call, so its items are attributed by order, a Codex-specific path.
    func test_codex_items_show_call_token_usage() throws {
        _ = try installCodexFixture(named: "codex-fixture-call-tokens-unique-turns-success")
        launchApp(defaultParent: fixture.parent.path)
        let prompt = "Check the workspace."
        let taskID = try openTaskAndSend(title: "Codex call tokens", provider: "codex", message: prompt)
        XCTAssertTrue(waitUntil({
            let history = (try? self.runCLI(["conversation", "history", taskID]))?["result"] as? [String: Any]
            let messages = history?["messages"] as? [[String: Any]] ?? []
            return messages.contains { $0["phase"] as? String == "final_answer" } && self.noTurnIsRunning()
        }, timeout: 30), "The Codex turn should finish with an answer.")
        let history = try XCTUnwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any])
        let messages = try XCTUnwrap(history["messages"] as? [[String: Any]])
        let turnID = try XCTUnwrap(messages.first { $0["role"] as? String == "user" && $0["text"] as? String == prompt }?["turnID"] as? String)
        let answerID = try XCTUnwrap(messages.first { $0["turnID"] as? String == turnID && $0["phase"] as? String == "final_answer" }?["id"] as? String)
        let commentaryID = try XCTUnwrap(messages.first { $0["turnID"] as? String == turnID && $0["phase"] as? String == "commentary" }?["id"] as? String)
        let commandID = try XCTUnwrap((history["timelineActivities"] as? [[String: Any]] ?? []).first {
            ($0["id"] as? String)?.hasPrefix("item_command_fixture_") == true
        }?["id"] as? String)

        // The answer ends its turn: its own call sits on its time's line, and the turn's line under it
        // (TURN_USAGE in the Codex fixture: 900 input, 250 of it cached, 150 output).
        let answerLine = element("message-token-usage-\(answerID)")
        XCTAssertTrue(answerLine.waitToExist(timeout: 15), "The answer shows its turn's tokens.")
        XCTAssertTrue(answerLine.label.hasPrefix("This turn used 1,050 tokens: input 650 / 250, output 150."), answerLine.label)
        XCTAssertFalse(answerLine.label.contains("own call"), "The turn's counter names only the turn: \(answerLine.label)")
        let answerCallLine = assertCallLineBesideTime(of: answerID, equals: "1.5K tokens (input 100 / 1.4K, output 12)")
        let answer = element("assistant-message-\(answerID)")
        XCTAssertGreaterThanOrEqual(answerLine.frame.minY, answer.frame.maxY - 2, "The turn's line sits under its answer.")
        XCTAssertLessThan(answerLine.frame.minY - answer.frame.maxY, 30, "The turn's line sits right under its answer.")
        attachRegionScreenshot([answerCallLine, answer, answerLine], named: "The Codex answer's call tokens beside its time and the turn's beneath it")

        // The final answer folds Worked for closed: the commentary's line shows only once it is expanded.
        let commentaryLine = element("conversation-item-token-usage-\(commentaryID)")
        XCTAssertFalse(commentaryLine.exists, "Collapsed Worked for shows no progress tokens.")
        let disclosure = element("codex-activity-disclosure")
        XCTAssertTrue(disclosure.waitToExist(timeout: 10))
        XCTAssertTrue(waitUntil({ (disclosure.value as? String ?? "").hasPrefix("Collapsed") }, timeout: 5), "The final answer folds Worked for closed.")
        XCTAssertTrue(expandActivityDetails(disclosure), "Worked for expands.")
        XCTAssertTrue(element("codex-activity-details").waitToExist(timeout: 5), "Worked for expands.")
        XCTAssertTrue(commentaryLine.waitToExist(timeout: 5), "The expanded progress message shows its call's tokens.")
        XCTAssertEqual(accessibleLabelOrValue(of: commentaryLine), "810 tokens (input 100 / 700, output 10)")
        let progress = element("codex-progress-message-\(commentaryID)")
        XCTAssertTrue(progress.exists, "The commentary is in Worked for's progress.")
        XCTAssertGreaterThanOrEqual(commentaryLine.frame.minY, progress.frame.maxY - 2, "The line sits at the bottom of the progress message.")
        XCTAssertLessThan(commentaryLine.frame.minY - progress.frame.maxY, 20, "The line sits right under the progress text.")
        attachRegionScreenshot([progress, commentaryLine], named: "A Codex progress message with its call tokens")
        let commandLine = element("conversation-item-token-usage-\(commandID)")
        XCTAssertTrue(element("codex-activity-row-\(commandID)").waitToExist(timeout: 5), "Worked for lists the command.")
        XCTAssertFalse(commandLine.exists, "A collapsed row shows no tokens.")
        element("codex-activity-toggle-\(commandID)").click()
        XCTAssertTrue(commandLine.waitToExist(timeout: 5), "The expanded command shows its call's tokens.")
        XCTAssertEqual(accessibleLabelOrValue(of: commandLine), "1.2K tokens (input 200 / 1K, output 30)")
        let row = element("codex-activity-row-\(commandID)")
        XCTAssertLessThan(row.frame.maxY - commandLine.frame.maxY, 16, "The line sits at the bottom of the expanded row.")
        XCTAssertLessThan(abs(element("codex-activity-duration-\(commandID)").frame.midY - commandLine.frame.midY), 4, "The line sits beside the row's duration.")
        attachScreenshot(named: "A Codex turn's answer and expanded command show their call tokens")
        attachRegionScreenshot([row, commandLine], named: "The expanded Codex command with its call tokens")
    }
    // case-contract: test_standalone_chat_reply_shows_turn_token_usage | A standalone chat shows what each turn cost under the turn's last reply. Providers report usage once per turn, so a history read marks only the last assistant reply of each turn with that turn's recorded usage (input, output, cache read and cache write exactly as the turn's Token Stats row), leaving the user's message and earlier commentary unmarked, and an empty chat has nothing marked. A second turn that replies twice (Claude Code's no-visible-output notice between its answer and a later reply) marks only its last reply, with its own row, while the first reply keeps the first turn's. A history page that ends inside a turn marks none of that turn's messages, because its last reply is on a later page, while an earlier turn whose reply is in the page stays marked, including a reply that ends the page when the next page starts another turn. In the chat, the marked reply shows a token line (1.6K tokens (input 1.1K / 300, output 200)) directly beneath it, whose tooltip names the turn's total and its parts and explains that the number after the slash is the cached input, while prompts and a turn's earlier replies show none, and clicking it opens the window's usual Token Stats modal for that turn alone, which Done closes. A turn's Token Stats read only the session the turn ran in, its page's own session rather than the page the chat is on now, and only the requests sent from the turn's first message until the next turn's: after a third turn (Saturn again) on a new page, the chat's own map reads the new page's session (3 requests) and its own summary still covers every turn (4,800 tokens), while with --turn the first turn's map reads its 2 requests and each Saturn turn's its 3, each holding the prompt that turn sent and listing, by what it says, the injected reminder that turn was sent and no other turn's, every listed item's preview is the start of the text Show reads for it, the second turn's summary lists only its row (1,600 tokens) with its 3 model calls, Raw Input numbers its requests from 1 to 3 and exports its first request with its prompt, a request past its last is not_found, and an unknown turn is not_found. In the window, after that third turn the second turn's counter opens Token Stats with its total (1,600), only its own turn row and 3 model calls, and the first turn's counter opens Token Stats with its 2 model calls, whose Raw Input single-request scope shows Request 2 of 2 and where Show reads that turn's injected reminder and not the other turn's, and its prompt row the Jupiter prompt and not the Saturn one (on the CLI, the first turn's summary has 2 model calls and its latest request's third and fourth items are that reminder and that Jupiter prompt). A fourth turn (Jupiter again) that switches topic with close-turn --continues false is filed on the new page it opens, which has no session yet, but ran in the third turn's page session: with --turn its map reads its own 2 requests with the close_first reminder and its summary lists 2 model calls, and in the window its counter opens Token Stats with 2 model calls and Wasters listing that turn's items rather than the request log's empty state. Every turn's usage row records the session it ran in; with those removed, as in rows recorded before, each turn reads its page's session and the topic-switching turn, which began before its page existed, the previous page's, so the four turns still read 2, 3, 3 and 2 requests. Usage is attributed to Playhouse's local turn on the shared recording path for both Claude and Codex, so one representative provider (Claude) covers the case.
    func test_standalone_chat_reply_shows_turn_token_usage() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-chat-token-usage")
        let executable = try XCTUnwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        // The fixture writes each page's session file here, which a turn's Token Stats read; the
        // window's own bridge requests take the same directory from PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR.
        let claudeConfig = dataDirectory.appendingPathComponent("claude-config").path
        environment["CLAUDE_CONFIG_DIR"] = claudeConfig
        environment["PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR"] = claudeConfig
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        _ = try runCLI(["settings", "clear-parent"])
        launchApp(defaultParent: nil, environmentOverrides: environment)
        element("chat-sidebar-button").click()
        XCTAssertTrue(element("chat-sidebar").waitToExist(timeout: 10))
        let chatID = try XCTUnwrap((try runCLI(["chat", "open"])["result"] as? [String: Any])?["id"] as? String)
        let counters = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "message-token-usage-"))
        XCTAssertEqual(counters.count, 0, "An empty chat has no reply to show tokens under.")

        // The fixture's close-turn-first chat turn answers once; its Saturn turn answers, gets Claude
        // Code's no-visible-output notice, and replies again, so that turn has two replies.
        let composer = element("message-composer")
        XCTAssertTrue(composer.waitToExist(timeout: 10))
        func send(_ prompt: String) {
            let earlier = fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt)
            typeIntoField(composer, text: prompt)
            element("send-message-button").click()
            XCTAssertTrue(waitUntil({
                self.fixtureTurnCount(URL(fileURLWithPath: executable), containing: prompt) > earlier && self.noTurnIsRunning()
            }, timeout: 30), "The chat turn \(prompt) should finish.")
        }
        func assistantMessageID(_ text: String) throws -> String {
            let history = try XCTUnwrap(try runCLI(["conversation", "history", chatID])["result"] as? [String: Any])
            let messages = try XCTUnwrap(history["messages"] as? [[String: Any]])
            return try XCTUnwrap(messages.first { ($0["role"] as? String) == "assistant" && ($0["text"] as? String) == text }?["id"] as? String)
        }
        // A counter sits directly beneath its reply: below the reply's bubble and above whatever follows.
        func assertCounter(_ counter: XCUIElement, under replyID: String) {
            let reply = element("assistant-message-\(replyID)")
            XCTAssertTrue(reply.exists, "The marked reply is on screen.")
            // The reply's own call line, when history gives it one, sits on its time's line above it.
            let history = (try? runCLI(["conversation", "history", chatID]))?["result"] as? [String: Any]
            let entry = (history?["messages"] as? [[String: Any]] ?? []).first { $0["id"] as? String == replyID }
            if entry?["callTokenUsage"] != nil {
                assertCallLineBesideTime(of: replyID)
            } else {
                XCTAssertFalse(element("conversation-item-token-usage-\(replyID)").exists, "A reply without call usage shows no call line.")
            }
            XCTAssertGreaterThanOrEqual(counter.frame.minY, reply.frame.maxY - 2, "The counter sits under its reply.")
            XCTAssertLessThan(counter.frame.minY - reply.frame.maxY, 30, "The counter sits right under its reply.")
        }
        func markedReplies() throws -> [(id: String, turnID: String, usage: [String: Int])] {
            let history = try XCTUnwrap(try runCLI(["conversation", "history", chatID])["result"] as? [String: Any])
            return try XCTUnwrap(history["messages"] as? [[String: Any]]).compactMap { message in
                guard let usage = message["turnTokenUsage"] as? [String: Int], let id = message["id"] as? String,
                      let turnID = message["turnID"] as? String else { return nil }
                return (id, turnID, usage)
            }
        }
        // Matches TURN_USAGE in scripts/fixtures/claude-code-fixture.py: 1,000 + 200 + 300 + 100, the
        // input before the slash with its cache write, the cached input after it.
        let description = "This turn used 1,600 tokens: input 1,100 / 300, output 200. In input, the number before the slash "
            + "was sent fresh (1,000 new, 100 written to the cache) and the number after the slash was read from the cache"

        send("Name the largest moon of Jupiter.")
        let first = try XCTUnwrap(try markedReplies().first, "History marks the turn's last reply.")
        XCTAssertEqual(first.usage, ["inputTokens": 1_000, "outputTokens": 200, "cacheReadTokens": 300, "cacheCreationTokens": 100])
        let firstCounter = element("message-token-usage-\(first.id)")
        XCTAssertTrue(firstCounter.waitToExist(timeout: 15), "The reply shows its turn's tokens beneath it.")
        XCTAssertTrue(firstCounter.label.hasPrefix(description), "The counter's label names the turn's total, its parts and the slash: \(firstCounter.label)")
        // A macOS button folds its text into its own label, so the visible text is read off the screen.
        XCTAssertTrue(waitUntil({ self.elementTextContains(firstCounter, "1.6K tokens (input 1.1K / 300, output 200)") }, timeout: 5), "The counter reads the turn's total and its parts.")
        XCTAssertEqual(counters.count, 1, "Only the turn's last reply shows tokens; the prompt shows none.")
        assertCounter(firstCounter, under: first.id)

        send("Name the largest moon of Saturn.")
        let marked = try markedReplies()
        XCTAssertEqual(marked.count, 2, "Each turn marks its own last reply.")
        XCTAssertNotEqual(marked[0].turnID, marked[1].turnID)
        let secondCounter = element("message-token-usage-\(marked[1].id)")
        XCTAssertTrue(secondCounter.waitToExist(timeout: 15), "The second reply shows its own turn's tokens.")
        XCTAssertTrue(waitUntil({ counters.count == 2 }, timeout: 10), "Each reply keeps its own counter.")
        XCTAssertEqual(marked[1].id, try assistantMessageID("I already answered above."), "The turn's last reply carries its tokens.")
        let earlierReplyID = try assistantMessageID("Titan is the largest moon of Saturn.")
        XCTAssertFalse(element("message-token-usage-\(earlierReplyID)").exists, "The turn's earlier reply shows no counter.")
        assertCounter(firstCounter, under: first.id)
        assertCounter(secondCounter, under: marked[1].id)
        attachScreenshot(named: "Standalone chat replies show their turn's tokens")
        attachRegionScreenshot([element("assistant-message-\(marked[1].id)"), secondCounter], named: "A reply's small token counter beneath it")

        // A third turn (Saturn again) on a new page runs in a session of its own, which becomes the
        // chat's current one. The fixture logs 2 requests for the Jupiter turn and 3 for each Saturn turn.
        _ = try runCLI(["chat", "page", "new", "--title", "Another topic"], extraEnvironment: environment)
        send("Name the largest moon of Saturn.")
        XCTAssertTrue(waitUntil({ counters.count == 3 }, timeout: 15), "The new page's turn shows its own counter.")
        // The chat keeps its newest reply in view, and XCTest calls a counter scrolled out of the
        // transcript hittable, so scroll until the counter sits between the chat's top and its composer.
        func reveal(_ counter: XCUIElement) {
            let sidebar = element("chat-sidebar")
            func visible() -> Bool {
                counter.frame.minY >= sidebar.frame.minY + 40 && counter.frame.maxY <= composer.frame.minY - 20
            }
            for _ in 0..<20 {
                guard !visible() else { break }
                sidebar.scroll(byDeltaX: 0, deltaY: counter.frame.maxY > composer.frame.minY - 20 ? -80 : 80)
            }
            XCTAssertTrue(visible(), "The earlier turn's counter is in view: \(counter.frame), composer \(composer.frame)")
        }
        reveal(secondCounter)

        secondCounter.click()
        XCTAssertTrue(element("token-stats").waitToExist(timeout: 10), "Clicking the counter opens Token Stats.")
        assertText("token-stats-total", equals: "1,600")
        XCTAssertTrue(element("token-stats-turn-\(marked[1].turnID)").waitToExist(timeout: 5), "Token Stats lists the clicked turn.")
        XCTAssertFalse(element("token-stats-turn-\(marked[0].turnID)").exists, "Token Stats lists no other turn of the chat.")
        // Its model calls are the turn's own requests in its page's session, not the current page's.
        let calls = element("token-stats-total-calls")
        XCTAssertTrue(calls.waitToExist(timeout: 10), "The turn's model calls are read from its session.")
        XCTAssertEqual(accessibleLabelOrValue(of: calls), "3 model calls · 3 main, 0 across 0 subagents")
        attachScreenshot(named: "The reply's counter opens Token Stats for that turn alone")
        element("close-token-stats-button").click()
        XCTAssertTrue(waitUntil({ !self.element("token-stats").exists }, timeout: 5), "Done closes Token Stats.")

        // The first turn shares the second's page session, so only its own 2 requests count, and
        // Raw Input and Show opened from its Token Stats read that turn too: its latest request is
        // its second, and the prompt that request sent is the Jupiter one.
        reveal(firstCounter)
        firstCounter.click()
        XCTAssertTrue(calls.waitToExist(timeout: 10), "The first turn's Token Stats open.")
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: calls) == "2 model calls · 2 main, 0 across 0 subagents" }, timeout: 10),
                      "The first turn counts only its own requests: \(accessibleLabelOrValue(of: calls))")
        let rawInputButton = element("token-stats-raw-input-button")
        XCTAssertTrue(waitUntil({ rawInputButton.exists && rawInputButton.isEnabled }, timeout: 10), "The raw input opens once the map has loaded.")
        rawInputButton.click()
        let requestScope = element("raw-input-scope-request")
        XCTAssertTrue(requestScope.waitToExist(timeout: 10), "The raw input offers a single-request scope.")
        requestScope.click()
        assertText("raw-input-request-number", equals: "Request 2 of 2")
        // The system prompt and the Bash tool definition lead the request; the turn's injected
        // reminder follows, then its prompt. Show reads each as this turn sent it.
        func textLines(containing text: String) -> XCUIElementQuery {
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "raw-input-text-line-", text))
        }
        // Over the chat's modal, XCTest reports the sheet's visible rows as not hittable, so a row is clicked at its centre.
        func selectRow(_ identifier: String) {
            revealRawInputRow(identifier)
            element(identifier).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        }
        selectRow("raw-input-request-row-2")
        XCTAssertTrue(waitUntil({ textLines(containing: "Chat fixture reminder sent with the close_first turn.").count > 0 }, timeout: 10),
                      "Show reads the reminder the first turn was sent.")
        XCTAssertEqual(textLines(containing: "sent with the notice turn").count, 0, "Show reads no other turn's reminder.")
        attachScreenshot(named: "Show reads the injected reminder this turn sent")
        selectRow("raw-input-request-row-3")
        XCTAssertTrue(waitUntil({ textLines(containing: "Name the largest moon of Jupiter.").count > 0 }, timeout: 10),
                      "Show reads the prompt the first turn sent.")
        XCTAssertEqual(textLines(containing: "Name the largest moon of Saturn.").count, 0, "Show reads no other turn's prompt.")
        attachScreenshot(named: "Raw Input from a turn's Token Stats shows only that turn's requests")
        element("close-raw-input-button").click()
        element("close-token-stats-button").click()
        XCTAssertTrue(waitUntil({ !self.element("token-stats").exists }, timeout: 5), "Done closes Token Stats.")

        // A fourth turn switches topic: its close-turn opens a new page the turn is filed on, but the
        // turn ran in the third turn's page session, so its Token Stats read its requests there.
        FileManager.default.createFile(atPath: executable + ".close-first-new-page", contents: Data())
        send("Name the largest moon of Jupiter.")
        // The chat opens the turn's new page, so only that page's counter need be in view.
        XCTAssertTrue(waitUntil({ ((try? markedReplies()) ?? []).count == 4 }, timeout: 15), "History marks the topic-switching turn's reply.")
        let switched = try XCTUnwrap(try markedReplies().last)
        let pages = try XCTUnwrap((try runCLI(["chat", "page", "list"], extraEnvironment: environment)["result"] as? [String: Any])?["pages"] as? [[String: Any]])
        let switchedPage = try XCTUnwrap(pages.first { ($0["title"] as? String) == "Jupiter moons" }, "The turn opened a new page.")
        XCTAssertNil(switchedPage["providerSessionID"], "The new page has no session of its own until its next turn.")
        let switchedCounter = element("message-token-usage-\(switched.id)")
        XCTAssertTrue(switchedCounter.waitToExist(timeout: 15))
        reveal(switchedCounter)
        switchedCounter.click()
        XCTAssertTrue(calls.waitToExist(timeout: 10), "The topic-switching turn's Token Stats open.")
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: calls) == "2 model calls · 2 main, 0 across 0 subagents" }, timeout: 10),
                      "The turn's model calls are read from the session it ran in: \(accessibleLabelOrValue(of: calls))")
        showTokenStatsSection("wasters")
        XCTAssertTrue(element("token-stats-waster-0").waitToExist(timeout: 10), "Wasters lists the turn's items.")
        XCTAssertFalse(element("token-stats-map-unavailable").exists, "The turn's map is not the empty request log.")
        attachScreenshot(named: "A topic-switching turn's Token Stats list its wasters")
        element("close-token-stats-button").click()
        XCTAssertTrue(waitUntil({ !self.element("token-stats").exists }, timeout: 5), "Done closes Token Stats.")
    }
}
