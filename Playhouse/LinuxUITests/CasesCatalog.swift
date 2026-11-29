import Foundation

extension LinuxUIFixture {
    // case-contract: test_plugin_stack_surface_composes_panel_and_choice_bar | The Plugin Catalog's Stack page draws a surface on a Stack in both axes, while its Stacks without surface props draw nothing: a column filled accent at 0.18 with an accent border and an 8-point radius keeps its children at its top leading corner, inside its padding, when its 220-point minWidth and 90-point minHeight are larger than they are; a capsule row filled #2E7D32 with a dashed border lays its icon and text out side by side on that green; and a border-only Stack with align unset (a Stack's default, center) and fillWidth stretches across the page, draws its border and no fill with rounded corners, and keeps its text centered both ways in its 60-point minHeight. The Panel page shows each Panel beside the Stack it is shorthand for (a column Stack with group, fill primary at 0.05, radius 8 and padding 12 unless set), and each pair is the same size, including a Panel with no padding prop beside a Stack padded 12, including the accent Log in Panel and the single decorated row Stack that replaces its nested row. `plugin render` reports the surface props on those nodes with no errors and none on the plain Stacks, and a mistyped surface prop on a Stack (fill, fillOpacity, cornerRadius, capsule, strokeWidth, dash or shadow) or an unknown one (axis on a Panel) is reported in errors with exit 1, naming the prop and what is wrong. The ChoiceBar page also composes the bar from atoms, a decorated row Stack of Buttons each marked selected (the Button's selected prop) around a decorated Stack with a Text: it is the same size as the ChoiceBar atom beside it, its Overview button carries the selected trait, and clicking Wasters runs its onPress, which moves the selected trait to it (Composed: wasters) while the ChoiceBar atom stays on Overview; a mistyped selected on a Button is reported with its path.
    func test_plugin_stack_surface_composes_panel_and_choice_bar() throws {
        try click(waitFor("plugins-menu"))
        try click(waitFor("open-plugin-catalog"))
        try openCatalogPage("Stack")
        let column = try waitFor("stack-surface-column")
        let first = try waitFor("stack-surface-column-first")
        let plain = try waitFor("stack-fill")
        let surface = try waitFor("plugin-catalog-surface")
        try assert(column.width == 220 && column.height == 90, "The decorated column is 220×90")
        try assert(abs(first.left - column.left - 8) <= 2 && abs(first.top - column.top - 8) <= 2,
                   "Column children start at the top leading padded edge")
        try assert(surface.right - plain.right > 60, "The plain Stack leaves a readable area beyond the text")
        try attach("plain-and-decorated-stacks")
        try attach("column-surface", elementID: "stack-surface-column")
        try attach("catalog-surface", elementID: "plugin-catalog-surface")

        // Sample inside the Stack's padded edge and outside the Stack on the same row.
        let plainY = Double(plain.top + 2 - surface.top) / Double(surface.height)
        let plainX = Double(plain.right - 3 - surface.left) / Double(surface.width)
        let background = try catalogPixels("catalog-surface", [[0.99, plainY], [plainX, plainY]])
        try assert(colorDistance(background[0], background[1]) <= 4, "Plain Stack draws no fill")
        let columnColors = try catalogPixels("column-surface", [[0.9, 0.85], [0.5, 0.003], [0, 0]])
        try assert(colorDistance(columnColors[0], background[0]) > 8, "The column is filled")
        try assert(colorDistance(columnColors[1], columnColors[0]) > 20, "The column has an accent border")
        try assert(colorDistance(columnColors[2], background[0]) <= 6, "The column has rounded corners")

        let scroll = try waitFor("plugin-catalog-scroll")
        for _ in 0..<7 {
            let center = try waitFor("stack-surface-center")
            if center.bottom <= scroll.bottom - 2 { break }
            _ = try command("/usr/bin/xdotool", ["mousemove", String(scroll.left + scroll.width / 2),
                                                String(scroll.top + scroll.height - 30), "click", "5"])
        }
        let capsule = try waitFor("stack-surface-row")
        let rowText = try waitFor("stack-surface-row-text")
        let center = try waitFor("stack-surface-center")
        let centerText = try waitFor("stack-surface-center-text")
        try assert(center.bottom <= scroll.bottom - 2 && capsule.top >= scroll.top + 2,
                   "The capsule and border-only Stack are visible after scrolling")
        try assert(abs(rowText.midY - capsule.midY) <= 2 && rowText.left - capsule.left > 20,
                   "The capsule lays out text beside its icon")
        try assert(center.height == 60 && center.width > column.width + 40, "The border-only Stack stretches at 60 points tall")
        try assert(abs(centerText.midX - center.midX) <= 2 && abs(centerText.midY - center.midY) <= 2,
                   "The stretched Stack keeps its text centered on both axes")
        try attach("capsule-and-border-only-stack")
        try attach("capsule-surface", elementID: "stack-surface-row")
        try attach("border-only-surface", elementID: "stack-surface-center")
        let rowColors = try catalogPixels("capsule-surface", [[0.5, 0.14], [0.5, 0.86], [0, 0]])
        try assert(colorDistance(rowColors[0], [46, 125, 50]) <= 25 && colorDistance(rowColors[1], [46, 125, 50]) <= 25,
                   "Both ends of the green fill are rendered")
        try assert(colorDistance(rowColors[2], background[0]) <= 6, "The capsule's corner is the page behind it")
        let dash = try catalogPixels("capsule-surface", (0..<28).map { [0.27 + Double($0) / Double(capsule.width), 0] })
        try assert(zip(dash, dash.dropFirst()).filter { colorDistance($0, $1) > 6 }.count >= 4,
                   "The capsule's top border alternates between dashes and gaps")
        let centerColors = try catalogPixels("border-only-surface", [[0.5, 0.007], [0.1, 0.5], [0, 0]])
        try assert(colorDistance(centerColors[0], background[0]) > 40, "The centered Stack has a stroke")
        try assert(centerColors.dropFirst().allSatisfy { colorDistance($0, background[0]) <= 6 },
                   "The border-only Stack has empty fill and rounded corners")

        try openCatalogPage("Panel")
        for name in ["panel-padded", "panel-default", "panel-accent", "panel-capsule"] {
            let panel = try waitFor(name)
            let stack = try waitFor(name + "-stack")
            try assert(panel.width == stack.width && panel.height == stack.height, "\(name) has its equivalent Stack's dimensions")
            try attach(name, elementID: name)
            try attach(name + "-stack", elementID: name + "-stack")
            let a = try catalogPixels(name, [[0.97, 0.5]])
            let b = try catalogPixels(name + "-stack", [[0.97, 0.5]])
            try assert(colorDistance(a[0], b[0]) <= 3, "\(name) draws the same surface as the Stack")
        }
        try attach("panel-and-equivalent-stack")

        try openCatalogPage("ChoiceBar")
        let atom = try waitFor("choice-bar")
        let composed = try waitFor("choice-bar-composed")
        try assert(abs(atom.width - composed.width) <= 1 && abs(atom.height - composed.height) <= 1,
                   "The composed ChoiceBar and the atom have equal dimensions")
        _ = try waitFor("choice-composed-overview") { $0.selected }
        let wasters = try waitFor("choice-composed-wasters") { !$0.selected }
        try click(wasters)
        _ = try waitFor("choice-composed-selected") { $0.text == "Composed: wasters" }
        _ = try waitFor("choice-composed-wasters") { $0.selected }
        _ = try waitFor("choice-composed-overview") { !$0.selected }
        _ = try waitFor("choice-overview") { $0.selected }
        _ = try waitFor("choice-selected") { $0.text == "Selected: overview" }
        try attach("choice-bar-and-composed-selection")
        try attach("composed-choice-bar-selection", elementID: "choice-bar-composed")
    }

    private func openCatalogPage(_ page: String) throws {
        try click(waitFor("plugin-catalog-atom-" + page))
        _ = try waitFor("plugin-catalog-title") { $0.text == page }
        _ = try waitFor("plugin-last-commit")
        try assert(try query("plugin-error") == nil && query("plugin-node-error") == nil,
                   "The \(page) Catalog page renders without errors")
    }

    private func catalogPixels(_ attachment: String, _ coordinates: [[Double]]) throws -> [[Int]] {
        let encoded = try JSONEncoder().encode(coordinates)
        let path = artifacts.appendingPathComponent(attachment + ".png").path
        let sampling = """
            import json, sys
            from PIL import Image
            with Image.open(sys.argv[1]) as image:
                image = image.convert('RGB')
                print(json.dumps([image.getpixel((int(x*image.width), int(y*image.height))) for x,y in json.loads(sys.argv[2])]))
            """
        return try JSONDecoder().decode([[Int]].self, from: command("/usr/bin/python3",
                                               ["-c", sampling, path, String(decoding: encoded, as: UTF8.self)]))
    }

    private func colorDistance(_ a: [Int], _ b: [Int]) -> Int {
        zip(a, b).map { abs($0 - $1) }.max() ?? 0
    }
}

extension AccessibleElement {
    var left: Int { bounds[0] }
    var top: Int { bounds[1] }
    var width: Int { bounds[2] }
    var height: Int { bounds[3] }
    var right: Int { left + width }
    var bottom: Int { top + height }
    var midX: Int { left + width / 2 }
    var midY: Int { top + height / 2 }
}
