import Foundation
import XCTest
@testable import PlayhouseCore

/// A shortcut's hover hint names the keys each platform's binding takes: macOS's glyphs, and on
/// Linux the GTK-style names of the keys `GTKAtomControls` binds, where Ctrl takes Cmd's place.
final class AtomShortcutTests: XCTestCase {
    private func names(_ spec: String) throws -> (macOS: String, linux: String) {
        let shortcut = try XCTUnwrap(AtomShortcut(spec), spec)
        return (shortcut.display(on: .macOS), shortcut.display(on: .linux))
    }

    func testAppShortcutsNameTheirKeysOnEachPlatform() throws {
        let expected: [(String, String, String)] = [
            (AppShortcut.newTask, "⌘N", "Ctrl+N"),
            (AppShortcut.chat, "⇧⌘C", "Shift+Ctrl+C"),
            (AppShortcut.doneArchive, "⇧⌘D", "Shift+Ctrl+D"),
            (AppShortcut.back, "⌘[", "Ctrl+["),
            (AppShortcut.sidebar, "⌃⌘S", "Ctrl+Super+S"),
            (AppShortcut.terminal, "⌃`", "Ctrl+`"),
            (AppShortcut.stopResponse, "⌘.", "Ctrl+."),
            ("ctrl+option+t", "⌃⌥T", "Ctrl+Alt+T"),
            ("cmd+shift+option+delete", "⌥⇧⌘Delete", "Shift+Ctrl+Alt+Backspace"),
            ("cancel", "Esc", "Esc"),
            ("default", "Return", "Return"),
        ]
        for (spec, macOS, linux) in expected {
            let named = try names(spec)
            XCTAssertEqual(named.macOS, macOS, spec)
            XCTAssertEqual(named.linux, linux, spec)
        }
    }

    func testLinuxBindingTakesTheKeysTheHintNames() throws {
        XCTAssertEqual(try XCTUnwrap(AtomShortcut(AppShortcut.sidebar)).linuxModifiers, [.ctrl, .super])
        XCTAssertEqual(try XCTUnwrap(AtomShortcut("ctrl+shift+x")).linuxModifiers, [.shift, .ctrl])
        XCTAssertEqual(try XCTUnwrap(AtomShortcut("option+`")).linuxModifiers, [.alt])
    }

    func testHelpEndsWithThePlatformsName() {
        #if os(Linux)
        XCTAssertEqual(AtomShortcut.help("Pause Codex response", shortcut: AppShortcut.stopResponse), "Pause Codex response (Ctrl+.)")
        #else
        XCTAssertEqual(AtomShortcut.help("Pause Codex response", shortcut: AppShortcut.stopResponse), "Pause Codex response (⌘.)")
        #endif
        XCTAssertEqual(AtomShortcut.help("Plain", shortcut: nil), "Plain")
    }
}
