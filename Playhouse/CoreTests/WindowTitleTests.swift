import Foundation
import XCTest
@testable import PlayhouseCore

/// Both apps title their main window from the same launch environment.
final class WindowTitleTests: XCTestCase {
    func testTitleNamesTheWorktreeOrTheConfiguredTitle() {
        XCTAssertEqual(PlayhouseAppIdentity.windowTitle(environment: [:]), "Playhouse")
        XCTAssertEqual(PlayhouseAppIdentity.windowTitle(environment: ["PLAYHOUSE_WORKTREE_LABEL": ""]), "Playhouse")
        XCTAssertEqual(PlayhouseAppIdentity.windowTitle(environment: ["PLAYHOUSE_WORKTREE_LABEL": "feature-x"]), "Playhouse — feature-x")
        XCTAssertEqual(PlayhouseAppIdentity.windowTitle(environment: ["PLAYHOUSE_WORKTREE_LABEL": "feature-x", "PLAYHOUSE_WINDOW_TITLE": " Custom "]), "Custom")
        XCTAssertEqual(PlayhouseAppIdentity.windowTitle(environment: ["PLAYHOUSE_WORKTREE_LABEL": "feature-x", "PLAYHOUSE_WINDOW_TITLE": "  "]), "Playhouse — feature-x")
    }
}
