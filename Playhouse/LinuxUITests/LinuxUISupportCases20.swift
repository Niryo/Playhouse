import Foundation

/// Helpers only the model, effort and plan-mode cases (Cases19 and Cases20) use.
extension LinuxUIFixture {
    /// The effort a slider shows, as the macOS `effortTitle(of:)`: its value is the title, or
    /// the index of one.
    func effortTitle(of slider: AccessibleElement?) -> String? {
        guard let value = slider?.value else { return nil }
        let titles = ["Low", "Medium", "High", "Extra High"]
        if titles.contains(value) { return value }
        guard let index = Double(value).map({ Int($0.rounded()) }) else { return value }
        return titles.indices.contains(index) ? titles[index] : nil
    }

    /// The composer's model button's text ("Model: <name>, effort: <effort>").
    func modelPickerLabel() -> String {
        ((try? query("model-picker-menu")) ?? nil)?.label ?? ""
    }

    /// The RGB of every pixel the screen shows at the points of `element` given as fractions
    /// of its width and height, as the macOS suite samples `element.screenshot()`.
    func pixels(of element: AccessibleElement, at points: [(Double, Double)]) throws -> [(Int, Int, Int)] {
        let script = """
            import sys
            from PIL import ImageGrab
            x, y, w, h = (int(v) for v in sys.argv[1:5])
            image = ImageGrab.grab(bbox=(x, y, x + w, y + h)).convert('RGB')
            values = [float(v) for v in sys.argv[5:]]
            for fx, fy in zip(values[0::2], values[1::2]):
                px = min(w - 1, max(0, int(w * fx))); py = min(h - 1, max(0, int(h * fy)))
                print(*image.getpixel((px, py)))
            """
        let arguments = element.bounds.map(String.init) + points.flatMap { [String($0.0), String($0.1)] }
        let output = String(decoding: try command("/usr/bin/python3", ["-c", script] + arguments), as: UTF8.self)
        return output.split(whereSeparator: \.isNewline).map { line in
            let values = line.split(separator: " ").compactMap { Int($0) }
            return values.count == 3 ? (values[0], values[1], values[2]) : (-1, -1, -1)
        }
    }

    /// The macOS `accentShare(of:)`: the share of `element` in an accent blue (the system accent and
    /// the workspace's tint, not the grays and whites around them), sampled on a 24 by 8 grid.
    func accentShare(of element: AccessibleElement) throws -> Double {
        let grid = sampleGrid(columns: 24, rows: 8)
        let samples = try pixels(of: element, at: grid)
        let accent = samples.filter(isAccent).count
        return Double(accent) / Double(max(1, samples.count))
    }

    /// The middles of a grid of cells over `element`, as fractions of its size, from `fromX` across.
    private func sampleGrid(columns: Int, rows: Int, fromX: Double = 0) -> [(Double, Double)] {
        var points: [(Double, Double)] = []
        let width: Double = 1 - fromX
        for column in 0..<columns {
            let x: Double = fromX + width * (Double(column) + 0.5) / Double(columns)
            for row in 0..<rows {
                points.append((x, (Double(row) + 0.5) / Double(rows)))
            }
        }
        return points
    }

    /// An accent blue: the system accent or the workspace's tint, not grays and whites.
    private func isAccent(_ sample: (Int, Int, Int)) -> Bool {
        let (red, green, blue) = sample
        return blue >= 170 && blue - red >= 120 && green <= 170
    }

    /// The macOS `accentMean(of:)`: the mean color of `element`'s accent pixels, nil when it has none.
    func accentMean(of element: AccessibleElement) throws -> (Double, Double, Double)? {
        let grid = sampleGrid(columns: 24, rows: 8)
        let accent = try pixels(of: element, at: grid).filter(isAccent)
        guard !accent.isEmpty else { return nil }
        let count = Double(accent.count)
        let red = Double(accent.reduce(0) { $0 + $1.0 }) / count
        let green = Double(accent.reduce(0) { $0 + $1.1 }) / count
        let blue = Double(accent.reduce(0) { $0 + $1.2 }) / count
        return (red, green, blue)
    }

    /// The macOS `trailingInk(of:)`: samples in the trailing quarter of `element` that stand out
    /// from its background at its leading edge, as a pull-down's chevron after its title.
    func trailingInk(of element: AccessibleElement) throws -> Int {
        let grid: [(Double, Double)] = [(0.01, 0.5)] + sampleGrid(columns: 10, rows: 10, fromX: 0.75)
        let samples = try pixels(of: element, at: grid)
        let background = samples[0]
        return samples.dropFirst().filter { sample in
            let red: Int = abs(sample.0 - background.0)
            let green: Int = abs(sample.1 - background.1)
            let blue: Int = abs(sample.2 - background.2)
            return max(red, green, blue) > 60
        }.count
    }

    /// The macOS `brightCentroid(of:)`: the middle of `element`'s near-white pixels, as fractions of
    /// its width and height, sampled on a 24 by 24 grid; nil when it draws none.
    func brightCentroid(of element: AccessibleElement) throws -> (x: Double, y: Double)? {
        let grid = sampleGrid(columns: 24, rows: 24)
        let samples = try pixels(of: element, at: grid)
        var bright: [(Double, Double)] = []
        for (point, sample) in zip(grid, samples) where min(sample.0, sample.1, sample.2) >= 225 { bright.append(point) }
        guard !bright.isEmpty else { return nil }
        let x = bright.reduce(0.0) { $0 + $1.0 } / Double(bright.count)
        let y = bright.reduce(0.0) { $0 + $1.1 } / Double(bright.count)
        return (x, y)
    }

    /// The macOS `assertTrackThickness`: the share of the slider's rows that the accent-filled
    /// track covers, a tenth of the way along it.
    func assertTrackThickness(_ slider: AccessibleElement) throws {
        let rows = max(1, slider.height)
        let samples = try pixels(of: slider, at: (0..<rows).map { (0.10, (Double($0) + 0.5) / Double(rows)) })
        let accentRows = samples.filter { Double($0.2) / 255 > 0.55 && Double($0.2) > Double($0.0) * 1.2 }.count
        let fraction = Double(accentRows) / Double(rows)
        try assert(fraction >= 0.23, "The 6-point effort track should remain visibly thicker than the previous 4-point track (blue-pixel fraction: \(fraction)).")
    }

    /// The macOS `assertNoBlueFocusOutline`: no blue along the slider's top and bottom edges.
    func assertNoBlueFocusOutline(_ slider: AccessibleElement) throws {
        let edges = (1...9).map { (Double($0) / 10, 0.04) } + (1...9).map { (Double($0) / 10, 0.96) }
        let blue = try pixels(of: slider, at: edges).filter { Double($0.2) / 255 > 0.55 && Double($0.2) > Double($0.0) * 1.4 }
        try assert(blue.isEmpty, "The focused effort slider should not draw a blue focus border: \(blue)")
    }

    /// The macOS `assertPixel` over an element.
    func assertPixel(_ element: AccessibleElement, normalizedX: Double, normalizedY: Double,
                     rgb expected: (Int, Int, Int), accuracy: Int) throws {
        let pixel = try unwrap(try pixels(of: element, at: [(normalizedX, normalizedY)]).first, "the pixel")
        try assert(abs(pixel.0 - expected.0) <= accuracy && abs(pixel.1 - expected.1) <= accuracy && abs(pixel.2 - expected.2) <= accuracy,
                   "The pixel at \(normalizedX),\(normalizedY) of \(element.id ?? element.name) is \(pixel), expected \(expected) ±\(accuracy)")
    }

    /// Runs `statements` (SQL, with `?` bound to `arguments`) on the case's real store with
    /// Python's sqlite3 module, since the image has no sqlite3 shell.
    @discardableResult
    func sqlite(_ statement: String, _ arguments: [String] = []) throws -> String {
        let store = dataDirectory.appendingPathComponent("Playhouse-v3.sqlite")
        let script = """
            import sqlite3, sys
            c = sqlite3.connect(sys.argv[1])
            rows = c.execute(sys.argv[2], sys.argv[3:]).fetchall()
            c.commit(); c.close()
            for row in rows: print(*[bytes(v).decode() if isinstance(v, (bytes, memoryview)) else v for v in row])
            """
        return String(decoding: try command("/usr/bin/python3", ["-c", script, store.path, statement] + arguments), as: UTF8.self)
    }
}

extension LinuxUIFixture {
    /// The height Pango gives `text` wrapped at `width` pixels in the app's system font at
    /// `size`, as the macOS cases' `boundingRect`.
    func textHeight20(_ text: String, size: Double, width: Int) throws -> Double {
        try appTextLayout(text, size: size, width: width).height
    }
}

extension LinuxUIFixture {
    /// `assertNativeHelpText` for a control with an accessibility value: GTK keeps the value in
    /// the accessible description, so the accessible help reads the hint, then the tooltip's help
    /// (`gtkAccessibleTexts`); the tooltip itself shows only the help.
    func assertNativeHelpText(for id: String, equals expected: String, afterHint hint: String) throws {
        for attempt in 0..<3 {
            let element = try waitFor(id)
            try moveMouseAway()
            Thread.sleep(forTimeInterval: 1)
            try hover(element)
            for dx in [0.35, 0.65, 0.45, 0.55] {
                Thread.sleep(forTimeInterval: 0.15)
                _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(element.left + Int(Double(element.width) * dx)),
                                                     String(element.top + Int(Double(element.height) * (0.5 + Double(attempt) * 0.05)))])
            }
            if (try? waitUntil(timeout: .seconds(6), "") { try visibleTooltipWindow(near: element) != nil }) == true {
                let help = try waitFor(id).help
                try assert(help == "\(hint) \(expected)", "The tooltip shows the control's help ‘\(expected)’: \(String(describing: help))")
                return
            }
        }
        throw LinuxUITestFailure(message: "Hovering should present the native help text ‘\(expected)’ beside \(id).")
    }
}
