import Foundation
import XCTest
@testable import PlayhouseCore

/// The process and file calls each kernel answers its own way (libproc on macOS, /proc on Linux).
final class POSIXTests: XCTestCase {
    func testDescribesThisProcess() throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let summary = try XCTUnwrap(POSIX.processSummary(pid: pid))
        XCTAssertEqual(summary.userID, getuid())
        XCTAssertEqual(summary.parentPID, getppid())
        XCTAssertFalse(summary.name.isEmpty)
        let start = try XCTUnwrap(POSIX.processStartMicroseconds(pid: pid))
        XCTAssertEqual(POSIX.processStartMicroseconds(pid: pid), start, "The start time names this process from one read to the next.")
        XCTAssertFalse(POSIX.isZombie(pid: pid))
        XCTAssertTrue(POSIX.allProcessIDs().contains(pid))
        XCTAssertTrue(POSIX.childProcessIDs(of: getppid()).contains(pid))
        XCTAssertNotNil(POSIX.cumulativeCPUTimeNanoseconds(pid: pid))
        XCTAssertEqual(
            POSIX.workingDirectory(pid: pid).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath().path
        )
        XCTAssertNotNil(POSIX.currentExecutablePath())
    }

    func testFileLockRunsTheBodyAndReleases() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("posix-lock-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertEqual(try POSIX.withExclusiveFileLock(at: path) { 7 }, 7)
        XCTAssertEqual(try POSIX.withExclusiveFileLock(at: path) { 8 }, 8)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertFalse(POSIX.isSymbolicLink(path))
    }

    func testAbbreviatesTheHomeFolder() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(POSIX.abbreviatingHome(home + "/Projects"), "~/Projects")
        XCTAssertEqual(POSIX.abbreviatingHome("/opt/tools"), "/opt/tools")
    }

    #if os(Linux)
    func testProcessExitWatchDetectsChildExit() async throws {
        let input = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/cat")
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let exited = expectation(description: "pidfd signaled process exit")
        let watch = ProcessExitWatch(pid: process.processIdentifier, queue: .global()) {
            exited.fulfill()
        }
        defer { watch.cancel() }
        try input.fileHandleForWriting.close()
        await fulfillment(of: [exited], timeout: 2)
        process.waitUntilExit()
    }

    func testFileWriteWatchDetectsWriteThroughAnotherDescriptor() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        let writer = try FileHandle(forWritingTo: file)
        defer { try? writer.close() }
        let changed = expectation(description: "inotify signaled file write")
        changed.assertForOverFulfill = false
        let watch = FileWriteWatch(descriptor: reader.fileDescriptor, queue: .global()) {
            changed.fulfill()
        }
        defer { watch.cancel() }
        try writer.write(contentsOf: Data("output".utf8))
        await fulfillment(of: [changed], timeout: 2)
    }

    @MainActor
    func testWorkspaceWatcherTracksNewNestedDirectories() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("new/nested", isDirectory: true)
        let file = directory.appendingPathComponent("change.txt")
        let registered = expectation(description: "Root directory registered")
        let created = expectation(description: "New directory detected")
        let modified = expectation(description: "New nested directory receives later changes")
        for signal in [registered, created, modified] { signal.assertForOverFulfill = false }
        let watcher = WorkspaceChangeWatcher(paths: [root.path]) {
            switch try? String(contentsOf: file, encoding: .utf8) {
            case "created": created.fulfill()
            case "modified": modified.fulfill()
            default: registered.fulfill()
            }
        }
        watcher.start()
        defer { watcher.stop() }
        await fulfillment(of: [registered], timeout: 3)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("created".utf8).write(to: file)
        await fulfillment(of: [created], timeout: 3)
        try Data("modified".utf8).write(to: file, options: .atomic)
        await fulfillment(of: [modified], timeout: 3)
    }

    @MainActor
    func testWorkspaceWatcherReattachesToARecreatedRoot() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = parent.appendingPathComponent("workspace", isDirectory: true)
        let file = root.appendingPathComponent("change.txt")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let registered = expectation(description: "Initial root registered")
        let removed = expectation(description: "Root moved away")
        let recreated = expectation(description: "Replacement root registered")
        let updated = expectation(description: "Replacement receives later changes")
        for signal in [registered, removed, recreated, updated] { signal.assertForOverFulfill = false }
        let watcher = WorkspaceChangeWatcher(paths: [root.path]) {
            if !FileManager.default.fileExists(atPath: root.path) {
                removed.fulfill()
            } else {
                switch try? String(contentsOf: file, encoding: .utf8) {
                case "recreated": recreated.fulfill()
                case "updated": updated.fulfill()
                default: registered.fulfill()
                }
            }
        }
        watcher.start()
        defer { watcher.stop() }
        await fulfillment(of: [registered], timeout: 3)
        try FileManager.default.moveItem(at: root, to: parent.appendingPathComponent("old-workspace"))
        await fulfillment(of: [removed], timeout: 3)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try Data("recreated".utf8).write(to: file)
        await fulfillment(of: [recreated], timeout: 5)
        try Data("updated".utf8).write(to: file, options: .atomic)
        await fulfillment(of: [updated], timeout: 3)
    }

    /// A root that stays missing is reported once, when it goes, and not again on every retry:
    /// each report makes the window rescan the task's folders.
    @MainActor
    func testWorkspaceWatcherStaysQuietWhileARootIsMissing() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = parent.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let registered = expectation(description: "Initial root registered")
        let removed = expectation(description: "Root removed")
        let recreated = expectation(description: "Root came back")
        for signal in [registered, removed, recreated] { signal.assertForOverFulfill = false }
        var reportsWhileMissing = 0
        var hasSettled = false
        let watcher = WorkspaceChangeWatcher(paths: [root.path]) {
            if FileManager.default.fileExists(atPath: root.path) {
                if hasSettled { recreated.fulfill() } else { registered.fulfill() }
            } else {
                removed.fulfill()
                if hasSettled { reportsWhileMissing += 1 }
            }
        }
        watcher.start()
        defer { watcher.stop() }
        await fulfillment(of: [registered], timeout: 3)
        try FileManager.default.removeItem(at: root)
        await fulfillment(of: [removed], timeout: 3)
        try await Task.sleep(for: .seconds(1))
        hasSettled = true
        // Two retry periods with the root still missing.
        try await Task.sleep(for: .seconds(7))
        XCTAssertEqual(reportsWhileMissing, 0, "A root that stays missing is not reported on every retry")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        await fulfillment(of: [recreated], timeout: 5)
    }
    #endif
}
