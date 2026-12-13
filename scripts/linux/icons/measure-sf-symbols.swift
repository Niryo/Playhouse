// Measures the SF Symbols PHIcon names on macOS, for the Linux icon set's fitting
// (Playhouse/Resources/LinuxIcons/README.md): each symbol's SwiftUI frame and ink box at 100 pt, regular
// weight, in points. It records numbers only; no glyph data leaves the Mac.
// usage: swiftc -O measure-sf-symbols.swift -o /tmp/measure-sf && /tmp/measure-sf <PHIcon.swift> <sf-metrics.json> [render-dir]
import AppKit
import SwiftUI

@MainActor
func measure() throws {
    let arguments = CommandLine.arguments
    guard arguments.count >= 3 else {
        FileHandle.standardError.write("usage: measure-sf <PHIcon.swift> <sf-metrics.json> [render-dir]\n".data(using: .utf8)!)
        exit(2)
    }
    let source = try String(contentsOfFile: arguments[1], encoding: .utf8)
    guard let start = source.range(of: "public var sfSymbolName"),
          let end = source.range(of: "case .named", range: start.upperBound..<source.endIndex) else {
        throw NSError(domain: "measure-sf", code: 1)
    }
    let names = source[start.upperBound..<end.lowerBound].matches(of: #/case \.\w+: "([^"]+)"/#).map { String($0.1) }
    let renders = arguments.count > 3 ? URL(fileURLWithPath: arguments[3], isDirectory: true) : nil
    var metrics: [String: [String: Any]] = [:]
    for name in names {
        let image = Image(systemName: name).font(.system(size: 100, weight: .regular))
        let size = NSHostingView(rootView: image).fittingSize
        let renderer = ImageRenderer(content: image.frame(width: size.width, height: size.height)
            .background(Color.white).foregroundStyle(Color.black))
        renderer.scale = 2
        guard let cgImage = renderer.cgImage else { throw NSError(domain: "measure-sf", code: 2) }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        var (x0, y0, x1, y1) = (Int.max, Int.max, -1, -1)
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                let brightness: CGFloat = bitmap.colorAt(x: x, y: y)?.brightnessComponent ?? 1
                if brightness < 0.5 {
                    x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x + 1); y1 = max(y1, y + 1)
                }
            }
        }
        let ink: [Double] = [Double(x0) / 2, Double(y0) / 2, Double(x1) / 2, Double(y1) / 2]
        metrics[name] = ["width": Double(size.width), "height": Double(size.height), "ink": ink]
        if let renders, let png = bitmap.representation(using: NSBitmapImageRep.FileType.png, properties: [:]) {
            try png.write(to: renders.appendingPathComponent(name + ".png"))
        }
    }
    let data = try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys, .prettyPrinted])
    try data.write(to: URL(fileURLWithPath: arguments[2]))
}

MainActor.assumeIsolated {
    do { try measure() } catch { FileHandle.standardError.write("\(error)\n".data(using: .utf8)!); exit(1) }
}
