import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases02.swift.
extension LinuxUIFixture {
    // case-contract: test_task_creation_rejects_worktree_assigned_to_active_task | Adding a repository branch already assigned to another active task is rejected in the new conversation, and the existing task and repository reservation remain unchanged.
    func test_task_creation_rejects_worktree_assigned_to_active_task() throws {
        try launchApp(defaultParent: fixture.parent.path)
        let branch = "active-shared-\(UUID().uuidString.prefix(8).lowercased())"
        let owner = try cli(["task", "create", "--title", "Active owner", "--prompt", Self.fixtureTaskPrompt,
                             "--repo", fixture.primary.path, "--branch", "\(fixture.primary.path)=\(branch)"])
        let ownerID = try unwrap(owner["id"] as? String, "The owner task has an ID")
        try openNewTaskConversation()
        try chooseRepositorySuggestion("primary")
        let newTask = try unwrap(try tasksFromBoardList().first { $0["id"] as? String != ownerID }, "The new conversation is a task")
        let newTaskID = try unwrap(newTask["id"] as? String, "The new task has an ID")
        try click(waitFor("conversation-repository-badge-primary", timeout: .seconds(5)))
        try click(waitFor("conversation-repository-branch-edit"))
        try replaceText(in: waitFor("conversation-repository-branch"), with: branch)
        try click(waitFor("conversation-repository-branch-save"))
        let error = try waitFor("codex-chat-error", timeout: .seconds(10))
        let errorText = error.label + (error.value ?? "")
        try assert(errorText.contains("is already used by task \"Active owner\""), errorText)
        try assert(errorText.contains("`\(branch)`"), errorText)
        try assert(try query("conversation-repository-branch") != nil, "The user should be able to choose another branch after the conflict.")
        try assert(try repositoryRecord(taskID: ownerID, repositoryPath: fixture.primary.path)?["branch"] as? String == branch,
                   "The owner keeps its branch")
        try assert(try repositoryRecord(taskID: newTaskID, repositoryPath: fixture.primary.path)?["branch"] as? String == "auto",
                   "The new task keeps its automatic branch")
        try attach("assigned-worktree-conflict-preserves-settings")
    }

    // case-contract: test_task_creation_serializes_repository_branch_reservations | Two concurrent CLI/XPC creates targeting the same explicit branch in one repository serialize through a shared cross-process lock, leaving exactly one persisted active task and rejecting the other.
    func test_task_creation_serializes_repository_branch_reservations() throws {
        try launchApp(defaultParent: fixture.parent.path)
        let branch = "concurrent-reservation-\(UUID().uuidString.prefix(8).lowercased())"
        let barrier = try LinuxRecordLockBarrier.repositoryAllocation(dataDirectory: dataDirectory, repositoryURL: fixture.primary)
        var processes: [RunningCLIProcess] = []
        defer {
            try? barrier.release()
            for running in processes where running.process.isRunning {
                running.process.terminate()
                running.process.waitUntilExit()
            }
        }
        for title in ["Reservation contender one", "Reservation contender two"] {
            processes.append(try startCLIProcess([
                "task", "create", "--title", title, "--prompt", Self.fixtureTaskPrompt,
                "--repo", fixture.primary.path, "--branch", "\(fixture.primary.path)=\(branch)",
            ]))
        }
        Thread.sleep(forTimeInterval: 1)
        try assert(processes.allSatisfy { $0.process.isRunning }, "Both creates should wait on the held repository allocation lock.")
        try barrier.release()

        let responses = try processes.map { try finishCLIProcess($0, expectedStatus: nil) }
        try assert(processes.map(\.process.terminationStatus).sorted() == [0, 2],
                   "One create succeeds and one is refused: \(processes.map(\.process.terminationStatus)) \(responses)")
        let successful = responses.filter { $0["ok"] as? Bool == true }
        let rejected = try unwrap(responses.first { $0["ok"] as? Bool == false }, "One create is rejected")
        try assert(successful.count == 1, "Exactly one create succeeds")
        try assertCLIError(rejected, code: "invalid_argument")
        try assert(((rejected["error"] as? [String: Any])?["message"] as? String ?? "").contains("is already used by task"),
                   "The rejection names the reserving task: \(rejected)")

        let tasks = try tasksFromBoardList()
        try assert(tasks.count == 1, "Exactly one task persists: \(tasks.count)")
        let taskID = try unwrap(tasks.first?["id"] as? String, "The task has an ID")
        let record = try unwrap((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first, "The task has its repository")
        try assert(record["branch"] as? String == branch, "The reservation keeps its branch")
        try assert(record["isPending"] as? Bool == true, "The reservation stays pending")
        _ = try waitFor("task-card-\(taskID.uppercased())", timeout: .seconds(10))
        try clickTaskCardTitle(taskID: taskID)
        _ = try waitFor("task-view-title", timeout: .seconds(10))
    }

    // case-contract: test_persistence_store_open_failure_records_detailed_error | A real task-store open failure against an isolated invalid store path returns an error and durably logs the phase, exact underlying error domain/code/userInfo, resolved store path, file/sidecar snapshot, and read-only schema probe failure; the paired visible UI case keeps Playhouse open on its normal board while the same isolated CLI/XPC request fails and verifies the persisted diagnostic.
    func test_persistence_store_open_failure_records_detailed_error() throws {
        try launchApp(defaultParent: fixture.parent.path)
        let failureDirectory = dataDirectory.appendingPathComponent("invalid-store-open", isDirectory: true)
        try FileManager.default.createDirectory(at: failureDirectory, withIntermediateDirectories: true)
        let store = failureDirectory.appendingPathComponent("Playhouse-v3.sqlite", isDirectory: true)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: false)

        let failedResponse = try runCLI(["task", "list"], expectedStatus: 1,
                                        extraEnvironment: ["PLAYHOUSE_DATA_DIRECTORY": failureDirectory.path])
        try assert(failedResponse["ok"] as? Bool == false, "The isolated request fails")
        let events = try jsonLines(failureDirectory.appendingPathComponent("Diagnostics.jsonl"))
        let failedOpen = try unwrap(events.first { $0["event"] as? String == "persistence.store.open.failed" },
                                    "The open failure is logged: \(events)")
        try assert(failedOpen["phase"] as? String == "model-container-open", "phase: \(failedOpen)")
        try assert(failedOpen["storePath"] as? String == store.path, "storePath: \(failedOpen)")
        try assert(failedOpen["storeFileExists"] as? String == "true", "storeFileExists: \(failedOpen)")
        for key in ["storeWALExists", "storeSHMExists", "errorDescription", "error0Domain", "error0Code",
                    "error0UserInfoKeys", "error0UserInfoKeyCount", "error0UserInfo", "schemaProbeSQLiteMessage"] {
            try assert(failedOpen[key] as? String != nil, "The open failure records \(key): \(failedOpen)")
        }
        try assert(failedOpen["schemaProbeResult"] as? String == "open-failed", "schemaProbeResult: \(failedOpen)")
        try assert(app.isRunning, "The normal Playhouse app should remain open after the isolated CLI failure.")
        _ = try waitFor("board-title", timeout: .seconds(5))
    }

    // case-contract: test_persistence_read_failure_records_detailed_error | A real task-store read failure against an isolated store with a missing task column returns an error and logs a correlated read ID, error domain/code/userInfo, store path, file/sidecar snapshot, and the exact missing-column message from a read-only schema probe before the CLI/XPC request completes; the paired visible UI case keeps the normal task board open and verifies the same isolated failure record.
    func test_persistence_read_failure_records_detailed_error() throws {
        try launchApp(defaultParent: fixture.parent.path)
        _ = try waitFor("board-title", timeout: .seconds(10))
        let failureDirectory = dataDirectory.appendingPathComponent("fetch-failure", isDirectory: true)
        try FileManager.default.createDirectory(at: failureDirectory, withIntermediateDirectories: true)
        _ = try runCLI(["task", "create", "--title", "Missing column read failure", "--prompt", Self.fixtureTaskPrompt,
                        "--root", fixture.primary.path],
                       extraEnvironment: ["PLAYHOUSE_DATA_DIRECTORY": failureDirectory.path])
        let store = failureDirectory.appendingPathComponent("Playhouse-v3.sqlite")
        // The image has no sqlite3 shell; Python's sqlite3 module runs the same statement on the store.
        try command("/usr/bin/python3", ["-c", "import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.execute(sys.argv[2]); c.commit(); c.close()",
                                         store.path, "ALTER TABLE board_tasks DROP COLUMN progressLabel"])

        let failedResponse = try runCLI(["task", "list"], expectedStatus: 1,
                                        extraEnvironment: ["PLAYHOUSE_DATA_DIRECTORY": failureDirectory.path])
        try assert(failedResponse["ok"] as? Bool == false, "The isolated read fails")
        let events = try jsonLines(failureDirectory.appendingPathComponent("Diagnostics.jsonl"))
        let failedRead = try unwrap(events.first {
            $0["event"] as? String == "persistence.read.failed" && $0["operation"] as? String == "BoardTaskManager.list"
        }, "The read failure is logged")
        let readID = try unwrap(failedRead["readID"] as? String, "The failed read has an ID")
        try assert(failedRead["storePath"] as? String == store.path, "storePath: \(failedRead)")
        try assert(failedRead["storeFileExists"] as? String == "true", "storeFileExists: \(failedRead)")
        for key in ["storeWALExists", "storeSHMExists", "errorDescription", "error0Domain", "error0Code",
                    "error0UserInfoKeys", "error0UserInfoKeyCount", "error0UserInfo"] {
            try assert(failedRead[key] as? String != nil, "The read failure records \(key): \(failedRead)")
        }
        try assert(failedRead["schemaProbeResult"] as? String == "prepare-failed", "schemaProbeResult: \(failedRead)")
        try assert(failedRead["schemaProbeSQLiteCode"] as? String == "1", "schemaProbeSQLiteCode: \(failedRead)")
        let message = failedRead["schemaProbeSQLiteMessage"] as? String ?? ""
        try assert(message.contains("no such column") && message.contains("progressLabel"), "The probe names the column: \(message)")
        try assert(events.contains {
            $0["event"] as? String == "persistence.read.started" && $0["readID"] as? String == readID
                && $0["storePath"] as? String == store.path
        }, "The error should correlate to its started store read.")
        try assert(app.isRunning, "The normal app should stay open while the isolated bridge store fails.")
        _ = try waitFor("board-title", timeout: .seconds(5))
    }

    // case-contract: test_legacy_swiftdata_store_is_left_untouched | An unsupported or corrupt legacy file leaves the current board writable and the source unchanged, records no successful import, and can be replaced by a supported store for automatic recovery on restart.
    func test_legacy_swiftdata_store_is_left_untouched() throws {
        let source = dataDirectory.appendingPathComponent("Playhouse-v2.store")
        let original = Data("Invalid legacy database".utf8)
        try original.write(to: source)
        try launchApp(defaultParent: fixture.parent.path)
        try assert(try recoverySQL("SELECT count(*) FROM store_meta WHERE key GLOB 'swiftDataRecovery:*'") == "0",
                   "The invalid source must have no completion record")
        try openNewTaskConversation()
        try chooseRepositorySuggestion("primary")
        try saveNewTaskPromptAndReturnToBoard("First GRDB task", prompt: "Current task")
        try assertTaskVisible("First GRDB task", inColumn: "Backlog")
        try assert(try Data(contentsOf: source) == original, "The original file stays unchanged")
        terminateApp()
        try FileManager.default.removeItem(at: source)
        try FileManager.default.copyItem(at: recoveryFixtures.appendingPathComponent("v014.store"), to: source)
        try relaunchApp()
        try assertTaskVisible("Plain task", inColumn: "Backlog")
        try assertTaskVisible("First GRDB task", inColumn: "Backlog")
        try assert(try recoverySQL("SELECT count(*) FROM store_meta WHERE key GLOB 'swiftDataRecovery:*'") == "1",
                   "The retry succeeds")
        try attach("recovered-after-retry")
    }

    // case-contract: test_task_store_recovers_direct_swiftdata_upgrades | Each shipped SwiftData schema and the older task-only schema recover directly on startup without updater metadata, preserving stable task IDs and stored task and chat data. The visible board opens with the recovered tasks.
    func test_task_store_recovers_direct_swiftdata_upgrades() throws {
        for name in ["v010.store", "v012.store", "v014.store", "pre-v2.store"] {
            let directory = dataDirectory.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let environment = ["PLAYHOUSE_DATA_DIRECTORY": directory.path]
            if name == "v012.store" {
                try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
                terminateApp()
                try assert(try recoverySQL("SELECT count(*) FROM board_tasks", in: directory) == "0", "Empty GRDB board")
                try FileManager.default.removeItem(at: directory.appendingPathComponent("task-lifecycle-v2-reset"))
            }
            let older = name == "pre-v2.store"
            try FileManager.default.copyItem(at: recoveryFixtures.appendingPathComponent(name),
                                             to: directory.appendingPathComponent(older ? "Playhouse.store" : "Playhouse-v2.store"))
            try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
            let id = older ? "948A506B-0AE6-47E4-A99E-EAE60CDDDAFB" : "84F158A4-1F82-4FEC-9AED-4797553722C8"
            let column = try waitFor("column-backlog")
            let card = try waitFor("task-card-\(id)")
            try assert(card.midX >= column.left && card.midX <= column.right, "The recovered task appears in Backlog")
            try assert(try recoverySQL("SELECT count(*) FROM board_tasks WHERE id = '\(id)'", in: directory) == "1",
                       "The recovered task keeps its ID")
            try attach("direct-upgrade-\(name)")
            terminateApp()
        }
    }

    // case-contract: test_task_store_merges_legacy_sources_on_upgrade | An existing GRDB board keeps its new and overlapping tasks while importing committed WAL rows and tasks from both legacy filenames in priority order. Completed sources and the historical import record prevent replay, including after a recovered task is deleted. The visible board shows the merged tasks across relaunch.
    func test_task_store_merges_legacy_sources_on_upgrade() throws {
        try cli(["task", "create", "--title", "Post-upgrade task", "--prompt", "Keep me"])
        let overlap = try cli(["task", "create", "--title", "Current repository task", "--prompt", "Keep my edits"])
        let id = try unwrap(overlap["id"] as? String, "Current task ID")
        _ = try recoverySQL("UPDATE board_tasks SET id = 'C80A51AE-E6F3-4990-A049-043060FB750D' WHERE id = '\(id)'")
        for filename in ["Playhouse-v2.store", "Playhouse-v2.store-wal"] {
            try FileManager.default.copyItem(at: recoveryFixtures.appendingPathComponent("wal/\(filename)"),
                                             to: dataDirectory.appendingPathComponent(filename))
        }
        try FileManager.default.copyItem(at: recoveryFixtures.appendingPathComponent("pre-v2.store"),
                                         to: dataDirectory.appendingPathComponent("Playhouse.store"))
        try launchApp(defaultParent: fixture.parent.path)
        for title in ["Post-upgrade task", "Current repository task", "Task recovered from WAL", "Legacy pending prompt store"] {
            try assertTaskVisible(title, inColumn: "Backlog")
        }
        try attach("merged-board")
        let recoveredID = "84F158A4-1F82-4FEC-9AED-4797553722C8"
        try cli(["task", "delete", recoveredID])
        try relaunchApp()
        try assertTaskVisible("Post-upgrade task", inColumn: "Backlog")
        try assertTaskVisible("Legacy pending prompt store", inColumn: "Backlog")
        try assert(try recoverySQL("SELECT count(*) FROM board_tasks WHERE id = '\(recoveredID)'") == "0",
                   "The deleted task does not return")
        try assert(try query("task-card-\(recoveredID)") == nil, "The deleted card remains absent")
        try attach("board-after-deletion-and-relaunch")
    }

    private var recoveryFixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("BridgeTests/Fixtures/swiftdata-recovery", isDirectory: true)
    }

    private func recoverySQL(_ statement: String, in directory: URL? = nil) throws -> String {
        String(decoding: try command("/usr/bin/python3", [
            "-c", "import sqlite3, sys; db = sqlite3.connect(sys.argv[1]); print(*db.execute(sys.argv[2]).fetchone() or []); db.commit()",
            (directory ?? dataDirectory).appendingPathComponent("Playhouse-v3.sqlite").path, statement,
        ]), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // case-contract: test_test_bundle_rejects_unisolated_data_directory | A test-built Playhouse service rejects a data directory outside the temporary test area and a linked store inside it before creating or opening either store; the visible app remains on its isolated board and can still read its tasks.
    func test_test_bundle_rejects_unisolated_data_directory() throws {
        try launchApp(defaultParent: fixture.parent.path)
        let title = "Isolated board remains available"
        let created = try cli(["task", "create", "--title", title, "--prompt", Self.fixtureTaskPrompt])
        let taskID = try unwrap(created["id"] as? String, "The task has an ID")
        try assertTaskVisible(title, inColumn: "Backlog")

        let caches = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let unsafe = caches.appendingPathComponent("Playhouse-bridge-guard-\(UUID().uuidString)", isDirectory: true)
        try assert(!FileManager.default.fileExists(atPath: unsafe.path), "The guard folder is new")
        try FileManager.default.createDirectory(at: unsafe, withIntermediateDirectories: false)
        let marker = unsafe.appendingPathComponent(".playhouse-test-owner")
        let markerText = "Playhouse bridge guard test (v1).\n"
        try markerText.write(to: marker, atomically: true, encoding: .utf8)
        defer {
            if (try? String(contentsOf: marker, encoding: .utf8)) == markerText { try? FileManager.default.removeItem(at: unsafe) }
        }
        let denied = try runCLI(["board", "list"], expectedStatus: 1, extraEnvironment: ["PLAYHOUSE_DATA_DIRECTORY": unsafe.path])
        try assert(denied["error"] as? [String: String] == [
            "code": "operation_failed",
            "message": "A Playhouse test bundle requires an isolated temporary data directory.",
        ], "An unisolated data directory is refused: \(denied)")
        try assert(!FileManager.default.fileExists(atPath: unsafe.appendingPathComponent("Playhouse-v3.sqlite").path),
                   "No store is created outside the test area")
        let linked = dataDirectory.appendingPathComponent("linked-store", isDirectory: true)
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent("Playhouse-v3.sqlite"),
                                                   withDestinationURL: unsafe.appendingPathComponent("Playhouse-v3.sqlite"))
        let linkedDenied = try runCLI(["board", "list"], expectedStatus: 1, extraEnvironment: ["PLAYHOUSE_DATA_DIRECTORY": linked.path])
        try assert(linkedDenied["error"] as? [String: String] == [
            "code": "operation_failed",
            "message": "A Playhouse test bundle cannot open a linked task store.",
        ], "A linked store is refused: \(linkedDenied)")
        try assert(!FileManager.default.fileExists(atPath: unsafe.appendingPathComponent("Playhouse-v3.sqlite").path),
                   "The linked store's target is never created")
        try assert(try taskRecord(id: taskID)?["title"] as? String == title, "The isolated store still reads its task")
        try assertTaskVisible(title, inColumn: "Backlog")
    }

    // case-contract: test_task_store_serializes_cross_process_writes | If another process holds the shared task-store write lock when a Codex turn completes after an explicit completed outcome, final status persistence waits and then saves Review status and full history across fresh CLI/XPC reads. Correlated persistence diagnostics include task ID, store path, lock wait, attempts, and retry count; task reads correlate started and completed events by read ID and store path, while failed reads include store file and sidecar state. Reopening the conversation in the UI shows the saved exchange without a store error.
    func test_task_store_serializes_cross_process_writes() throws {
        let fixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-store-write-success-wait")
        try assert(FileManager.default.isExecutableFile(atPath: fixtureExecutable.path), "The store-write fixture is installed")
        let ready = URL(fileURLWithPath: fixtureExecutable.path + ".resolve-ready")
        let continuation = URL(fileURLWithPath: fixtureExecutable.path + ".resolve-continue")
        try? FileManager.default.removeItem(at: ready)
        try? FileManager.default.removeItem(at: continuation)

        let title = "Store write contention"
        try cli(["settings", "set-parent", fixture.parent.path])
        let created = try cli(["task", "create", "--title", title, "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path])
        let taskID = try unwrap(created["id"] as? String, "The task has an ID")
        codexFixtureExecutable = fixtureExecutable.path
        let prompt = "Persist this completed turn."
        let process = try startCLIProcess(["conversation", "send", taskID, "--message", prompt],
                                          extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": fixtureExecutable.path])
        var barrier: LinuxRecordLockBarrier?
        defer {
            try? barrier?.release()
            if process.process.isRunning {
                process.process.terminate()
                process.process.waitUntilExit()
            }
        }
        try waitUntil(timeout: .seconds(25), "The app-server fixture should pause during the active Codex turn.") {
            FileManager.default.fileExists(atPath: ready.path)
        }
        try assert(try cli(["task", "outcome", taskID, "completed"])["outcome"] as? String == "completed", "The outcome is recorded")
        barrier = try LinuxRecordLockBarrier.taskStoreWrite(dataDirectory: dataDirectory)
        try "Release the completed fixture turn.\n".write(to: continuation, atomically: true, encoding: .utf8)
        try waitUntil(timeout: .seconds(15), "Codex should finish before the task's final status save.") {
            (try? self.diagnosticEvents().contains {
                $0["event"] as? String == "codex.turn.ended"
                    && $0["threadID"] as? String == "00000000-0000-0000-0000-000000000001"
                    && $0["turnStatus"] as? String == "completed"
            }) == true
        }
        Thread.sleep(forTimeInterval: 0.2)
        try assert(process.process.isRunning, "Final task status persistence should wait for the shared store write lock.")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "The task is still In Progress while the lock is held")

        try barrier?.release()
        let response = try finishCLIProcess(process)
        try assert(response["ok"] as? Bool == true, "The send succeeds: \(response)")
        let finalTask = try unwrap(try taskRecord(id: taskID), "The task exists")
        try assert(finalTask["status"] as? String == "Review", "The task reaches Review: \(finalTask["status"] ?? "nil")")
        try assert(finalTask["pendingSubmittedPrompt"] as? String == nil, "No submitted prompt is pending")
        let history = try cli(["conversation", "history", taskID],
                              extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": fixtureExecutable.path])
        let messages = try unwrap(history["messages"] as? [[String: Any]], "The history has messages")
        try assert(messages.contains { $0["role"] as? String == "user" && $0["text"] as? String == prompt }, "The prompt is saved")
        try assert(messages.contains {
            $0["role"] as? String == "assistant" && $0["text"] as? String == "Answers received: Blue / fixture-secret."
        }, "The reply is saved")
        let storePath = dataDirectory.appendingPathComponent("Playhouse-v3.sqlite").path
        let lockEvents = try diagnosticEvents().filter {
            $0["taskID"] as? String == taskID && $0["event"] as? String == "persistence.write.lock_acquired"
        }
        let waitedWrite = try unwrap(lockEvents.first { (Int($0["lockWaitMilliseconds"] as? String ?? "0") ?? 0) > 0 },
                                     "The final task write should log its wait for the shared store lock.")
        try assert(waitedWrite["storePath"] as? String == storePath, "The waited write names the store: \(waitedWrite)")
        let waitedWriteID = try unwrap(waitedWrite["writeID"] as? String, "The waited write has an ID")
        let matchingWrite = try unwrap(try diagnosticEvents().first {
            $0["taskID"] as? String == taskID && $0["event"] as? String == "persistence.write.succeeded"
                && $0["writeID"] as? String == waitedWriteID
        }, "The waited write succeeds")
        try assert(matchingWrite["attemptCount"] as? String == "1", "attemptCount: \(matchingWrite)")
        try assert(matchingWrite["retryCount"] as? String == "0", "retryCount: \(matchingWrite)")

        let readEvents = try diagnosticEvents().filter {
            $0["taskID"] as? String == taskID && $0["operation"] as? String == "BoardTaskManager.requireTask"
                && ["persistence.read.started", "persistence.read.succeeded"].contains($0["event"] as? String ?? "")
        }
        let successfulRead = try unwrap(readEvents.first { $0["event"] as? String == "persistence.read.succeeded" }, "A read succeeded")
        let readID = try unwrap(successfulRead["readID"] as? String, "The read has an ID")
        let matchingReadStart = try unwrap(readEvents.first {
            $0["event"] as? String == "persistence.read.started" && $0["readID"] as? String == readID
        }, "The read's start is logged")
        let snapshotPrefixes = ["storeDirectory", "storeFile", "storeWAL", "storeSHM"]
        for readEvent in [matchingReadStart, successfulRead] {
            try assert(readEvent["storePath"] as? String == storePath, "The read names the store: \(readEvent)")
            for key in readEvent.keys {
                try assert(!snapshotPrefixes.contains { key.hasPrefix($0) }, "Successful read events should omit filesystem snapshot field \(key).")
            }
        }
        try assert(successfulRead["durationMilliseconds"] as? String != nil, "The read records its duration")

        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: title)
        _ = try waitFor("task-view-title", timeout: .seconds(10))
        _ = try waitFor("user-message-*", timeout: .seconds(10)) { ($0.text ?? $0.name) == prompt || $0.value == prompt }
        _ = try waitFor("assistant-message-*", timeout: .seconds(10)) { $0.label == "Answers received: Blue / fixture-secret." }
        try assert(try query("codex-chat-error") == nil, "A recovered store write must not leave a conversation error banner.")
        try attach("conversation-persists-after-store-contention")
    }

    // case-contract: test_task_worktree_preparation_serializes_auto_branch_claims | Tasks with the same automatic branch choice remain pending without creating a worktree before conversation start. When one task has claimed the generated branch, a send from the other (through the CLI) succeeds with its own suffixed branch and a separate worktree, leaving both tasks started; the opt-in live provider integration sends both turns concurrently and confirms each task gets a distinct branch and worktree.
    func test_task_worktree_preparation_serializes_auto_branch_claims() throws {
        try launchApp(defaultParent: fixture.parent.path)
        func worktreeCount() throws -> Int {
            try runGitOutput(fixture.primary, "worktree", "list", "--porcelain").components(separatedBy: "worktree ").count - 1
        }
        let existingWorktreeCount = try worktreeCount()
        let title = "Concurrent auto branch \(UUID().uuidString.prefix(8).lowercased())"
        var taskIDs: [String] = []
        for _ in 0..<2 {
            let created = try cli(["task", "create", "--title", title, "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path])
            taskIDs.append(try unwrap(created["id"] as? String, "The task has an ID"))
        }
        let tasks = try taskIDs.map { try unwrap(try taskRecord(id: $0), "The task exists") }
        func first(_ task: [String: Any]) -> [String: Any]? { (task["repositoryWorktrees"] as? [[String: Any]])?.first }
        try assert(tasks.allSatisfy { first($0)?["isPending"] as? Bool == true }, "Both repositories stay pending")
        try assert(tasks.allSatisfy { first($0)?["branch"] as? String == "auto" }, "Both branches stay automatic")
        try assert(tasks.allSatisfy { first($0)?["worktreePath"] as? String == fixture.primary.path }, "Both point at the repository")
        try assert(tasks.allSatisfy { $0["status"] as? String == "Backlog" }, "Both tasks stay in Backlog")
        try assert(try worktreeCount() == existingWorktreeCount,
                   "Same-title pending tasks must not reserve a branch or create worktrees before their first conversation turn.")
        for taskID in taskIDs { _ = try waitFor("task-card-\(taskID.uppercased())", timeout: .seconds(10)) }

        // Materialize the first task's generated branch, then start the second:
        // it must get its own suffixed branch and worktree instead of a rejection.
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let winnerID = taskIDs[0]
        let loserID = taskIDs[1]
        try cli(["conversation", "send", winnerID, "--message", "Claim the generated branch.", "--answer", "color=Blue", "--answer", "token=fixture-secret"])
        let claimed = try unwrap(first(try unwrap(try taskRecord(id: winnerID), "winner")), "The winner has its repository")
        try assert(claimed["isPending"] as? Bool == false, "The winner's repository started")
        let claimedCount = try worktreeCount()
        try assert(claimedCount == existingWorktreeCount + 1, "The winner created one worktree")
        try cli(["conversation", "send", loserID, "--message", "Claim the same generated title.", "--answer", "color=Blue", "--answer", "token=fixture-secret"])
        let started = try unwrap(first(try unwrap(try taskRecord(id: loserID), "loser")), "The second task has its repository")
        try assert(started["isPending"] as? Bool == false, "The second task's repository started")
        try assert(started["branch"] as? String != claimed["branch"] as? String, "The second task has its own branch")
        try assert(started["worktreePath"] as? String != claimed["worktreePath"] as? String, "The second task has its own worktree")
        try assert(try worktreeCount() == claimedCount + 1, "The second task created one more worktree")
    }

    // case-contract: test_auto_branch_gets_suffix_when_name_is_taken | Two tasks with the same title and an automatic branch on one repository both start: the first gets the title slug, the second a fresh branch named like the slug plus a hyphen and four lowercase letters or digits, in a different worktree. An existing local branch named like the slug, with no task using it, is never checked out: a new automatic task gets a suffixed fresh branch started from its branch-from. The visible task conversation shows the resolved suffixed branch.
    func test_auto_branch_gets_suffix_when_name_is_taken() throws {
        try launchApp(defaultParent: fixture.parent.path)
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let token = UUID().uuidString.prefix(8).lowercased()
        let title = "Suffix branch \(token)"
        let slug = "suffix-branch-\(token)"
        func startTask(_ title: String, branchFrom: String? = nil) throws -> (id: String, record: [String: Any]) {
            var command = ["task", "create", "--title", title, "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path]
            if let branchFrom { command += ["--branch-from", "\(fixture.primary.path)=\(branchFrom)"] }
            let id = try unwrap(try cli(command)["id"] as? String, "The task has an ID")
            try cli(["conversation", "send", id, "--message", "Start this task.", "--answer", "color=Blue", "--answer", "token=fixture-secret"])
            let record = try unwrap((try taskRecord(id: id)?["repositoryWorktrees"] as? [[String: Any]])?.first, "The task has its repository")
            return (id, record)
        }
        func isSuffixed(_ branch: String, of slug: String) -> Bool {
            branch.range(of: "^\(NSRegularExpression.escapedPattern(for: slug))-[a-z0-9]{4}$", options: .regularExpression) != nil
        }

        let first = try startTask(title)
        let second = try startTask(title)
        try assert(first.record["branch"] as? String == slug, "The first task gets the slug: \(first.record)")
        let secondBranch = try unwrap(second.record["branch"] as? String, "The second task has a branch")
        try assert(isSuffixed(secondBranch, of: slug), "The second branch should be the slug plus a short suffix: \(secondBranch)")
        try assert(first.record["worktreePath"] as? String != second.record["worktreePath"] as? String, "The worktrees differ")

        let staleSlug = "stale-branch-\(token)"
        try runGit(fixture.primary, "branch", staleSlug, "HEAD")
        let staleCommit = try runGitOutput(fixture.primary, "rev-parse", staleSlug)
        try runGit(fixture.primary, "branch", "branch-source-for-suffix", "HEAD")
        let third = try startTask("Stale branch \(token)", branchFrom: "branch-source-for-suffix")
        let thirdBranch = try unwrap(third.record["branch"] as? String, "The third task has a branch")
        try assert(isSuffixed(thirdBranch, of: staleSlug), "An existing branch must not be reused: \(thirdBranch)")
        try assert(third.record["branchFrom"] as? String == "branch-source-for-suffix", "The branch-from is kept: \(third.record)")
        try assert(try runGitOutput(fixture.primary, "rev-parse", staleSlug) == staleCommit, "The stale branch is untouched")

        _ = try waitFor("task-card-\(second.id.uppercased())", timeout: .seconds(10))
        try clickTaskCardTitle(taskID: second.id)
        try click(waitFor("conversation-repository-badge-primary", timeout: .seconds(10)))
        let branchValue = try waitFor("conversation-repository-branch-value", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: branchValue) == secondBranch,
                   "The conversation should show the second task's suffixed branch: \(accessibleLabelOrValue(of: branchValue))")
        try attach("task-keeps-resolved-suffixed-branch")
    }

    // case-contract: test_cli_help_lists_commands_by_group_and_audience | The CLI's help is printed from its single command catalog, which the parser also requires: help, help <group> and <group> --help print that group's declared commands with their usage and a one-line description, and --for <audience> narrows them to one agent. The standalone chat's help lists the board commands, task create and every schedule command but no internal command (schedule tick) and no task-only command (task outcome, task progress publish, task pr autopilot, task move to Done --discard-changes); the task agent's help lists those task commands and still no internal one; the side chat's help lists only the read-only board commands its hook lets it run, the same list it is refused with, and never the option that starts a task; the plugin editor's help lists plugin render and no task or schedule command. The full help lists everything, internal commands marked. An unknown group or audience and an undeclared command or operation are refused as invalid_argument, pointing at help. Following the chat's help, a new task is created and scheduled once for tomorrow at 09:00 with schedule set, and it is in schedule list and in the Scheduled Tasks popover with that run time. The help reads only the CLI's own catalog and the schedule goes through the shared board manager, so provider selection cannot change either; no provider runs.
    func test_cli_help_lists_commands_by_group_and_audience() throws {
        try launchApp(defaultParent: fixture.parent.path)
        /// The CLI's help: plain text, not a JSON response.
        func helpText(_ arguments: [String]) throws -> String {
            String(decoding: try command(cliPath, arguments, environment: baseEnvironment()), as: UTF8.self)
        }
        func commands(_ text: String) -> [String] {
            text.components(separatedBy: "\n").filter { $0.hasPrefix("  playhouse ") }.map { $0.trimmingCharacters(in: .whitespaces) }
        }
        func refused(_ arguments: [String]) throws -> String {
            let response = try runCLI(arguments, expectedStatus: 2)
            try assertCLIError(response, code: "invalid_argument")
            let message = ((response["error"] as? [String: Any])?["message"] as? String) ?? ""
            try assert(message.contains("help"), "\(arguments) should point at help: \(message)")
            return message
        }

        let full = try helpText(["help"])
        try assert(full.contains("`playhouse` stands for this CLI: \(cliPath)"), full)
        try assert(try helpText([]) == full, "Running the CLI with no arguments prints the full help.")
        try assert(full.contains("  playhouse schedule tick [--now <ISO8601>]"), "The full help lists schedule tick")
        try assert(full.contains("each minute. (internal)"), "The full help marks internal commands.")
        try assert(full.contains("  playhouse task outcome <task-id> <completed|waiting-response|blocked> [--reason <text>]"), "The full help lists task outcome")

        // One group, asked either way, lists only its own commands, each with a description.
        let schedule = try helpText(["help", "schedule"])
        try assert(try helpText(["schedule", "--help"]) == schedule, "schedule --help matches help schedule")
        try assert(!commands(schedule).isEmpty, "The schedule group lists commands")
        try assert(commands(schedule).allSatisfy { $0.hasPrefix("playhouse schedule ") }, schedule)
        try assert(commands(schedule).contains("playhouse schedule set <task-id> --prompt <text> --once <ISO8601> [--title <title>] [--image <path>...] [--mode default|plan] [--model <id>]"), schedule)
        try assert(schedule.contains("      Schedule a task to start once with this prompt"), schedule)
        try assert(commands(try helpText(["task", "--help"])).contains("playhouse task create --title <title> --prompt <text> [--root <path>...] [--provider <codex|claude|opencode>]"), "task --help lists task create")
        try assert(try helpText(["task", "pr", "--help"]) == (try helpText(["help", "task", "pr"])), "task pr --help matches help task pr")
        try assert(commands(try helpText(["help", "task", "pr"])).allSatisfy { $0.hasPrefix("playhouse task pr ") }, "help task pr lists only task pr")

        let chat = try helpText(["help", "--for", "chat"])
        for line in ["playhouse task create --title <title> --prompt <text> [--root <path>...] [--provider <codex|claude|opencode>]",
                     "playhouse schedule list", "playhouse schedule clear|pause|resume|run-now <task-id>",
                     "playhouse workspace repos list", "playhouse plugin mode [--on|--off]"] {
            try assert(commands(chat).contains(line), "The chat's help should list \(line).")
        }
        try assert(commands(chat).contains { $0.hasPrefix("playhouse schedule set <task-id> --prompt <text> --once ") }, "The chat's help lists schedule set")
        for hidden in ["schedule tick", "task outcome", "task progress publish", "task pr autopilot", "--discard-changes", "(internal)", "chat page new"] {
            try assert(!chat.contains(hidden), "The chat's help must not list \(hidden).")
        }
        try assert(try helpText(["schedule", "--help", "--for", "chat"]) == (try helpText(["help", "schedule", "--for", "chat"])), "Both forms match for the chat")
        try assert(!(try helpText(["help", "schedule", "--for", "chat"]).contains("schedule tick")), "The chat's schedule help hides tick")

        let task = try helpText(["help", "--for", "task"])
        for line in ["playhouse task outcome <task-id> <completed|waiting-response|blocked> [--reason <text>]",
                     "playhouse task move <task-id> Done --discard-changes", "playhouse task repository add <task-id> --repo <path>",
                     "playhouse task repository add-worktree <task-id> --repo <path> [--branch <name>] [--branch-from <ref>]",
                     "playhouse task pr link <task-id> (--worktree <path>|--repo <path>) --url <pr-url>"] {
            try assert(commands(task).contains(line), "The task agent's help should list \(line).")
        }
        try assert(commands(task).contains { $0.hasPrefix("playhouse task progress publish ") }, "The task help lists progress publish")
        try assert(commands(task).contains { $0.hasPrefix("playhouse task pr autopilot ") }, "The task help lists pr autopilot")
        try assert(!task.contains("schedule tick"), "The task help hides schedule tick")
        try assert(!task.contains("(internal)"), "The task help hides internal commands")

        let side = Set(commands(try helpText(["help", "--for", "side-chat"])).map { line in
            String(line.components(separatedBy: " <")[0].components(separatedBy: " --")[0].components(separatedBy: " [")[0])
        })
        try assert(side.sorted() == [
            "playhouse conversation outline", "playhouse conversation read",
            "playhouse help", "playhouse task create", "playhouse task get|show", "playhouse task list", "playhouse task prompt",
            "playhouse task rename", "playhouse version", "playhouse workspace repos list",
        ], "The side chat's help: \(side.sorted())")
        try assert(!(try helpText(["help", "--for", "side-chat"]).contains("--submitted")), "A read-only side chat can't start a task.")
        let editor = commands(try helpText(["help", "--for", "plugin-editor"]))
        try assert(editor.contains { $0.hasPrefix("playhouse plugin render ") }, "\(editor)")
        try assert(!editor.contains { $0.hasPrefix("playhouse task ") || $0.hasPrefix("playhouse schedule ") }, "\(editor)")

        try assert(try refused(["help", "nosuch"]).contains("Groups: help, status"), "An unknown group lists the groups")
        try assert(try refused(["help", "--for", "nobody"]).contains("chat, side-chat, task, plugin-editor"), "An unknown audience lists the audiences")
        try assert(try refused(["task", "bogus"]).contains("playhouse help task"), "An unknown operation points at its group's help")
        try assert(try refused(["frobnicate"]).contains("playhouse help"), "An unknown command points at help")

        // An agent that follows the chat's help can schedule a task for tomorrow at 09:00.
        let once = try unwrap(commands(chat).first { $0.hasPrefix("playhouse schedule set <task-id> --prompt <text> --once ") }, "schedule set is listed")
        try assert(once.contains("--once <ISO8601>"), once)
        let taskID = try unwrap(try cli(["task", "create", "--title", "Write the release notes",
                                         "--prompt", "Write the release notes for the next version."])["id"] as? String, "The task has an ID")
        let calendar = Calendar.current
        let tomorrow = try unwrap(calendar.date(bySettingHour: 9, minute: 0, second: 0,
                                                of: try unwrap(calendar.date(byAdding: .day, value: 1, to: Date()), "tomorrow")), "09:00")
        try cli(["schedule", "set", taskID, "--prompt", "Write the release notes.", "--once", scheduleISO(tomorrow)])
        let listed = try unwrap(try cli(["schedule", "list"])["tasks"] as? [[String: Any]], "schedule list returns tasks")
        try assert(listed.compactMap { $0["id"] as? String } == [taskID], "The task is scheduled: \(listed)")
        try assert(scheduleDate((listed.first?["schedule"] as? [String: Any])?["scheduledAt"] as? String) == tomorrow, "It runs tomorrow at 09:00")

        try openScheduledTasksPopover()
        _ = try waitFor("scheduled-task-row-\(taskID)", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: try waitFor("scheduled-task-title-\(taskID)")) == "Write the release notes", "The row shows the title")
        _ = try waitFor("scheduled-task-summary-\(taskID)") { self.accessibleLabelOrValue(of: $0) == "Tomorrow 09:00" }
        try attach("task-scheduled-through-chat-help")
        try attach("scheduled-tasks-popover-tomorrow-0900", elementID: "plugin-surface-scheduled-tasks")
    }
}

extension LinuxUIFixture {
    static let cases02: [String: LinuxUICase] = [
        "test_task_creation_rejects_worktree_assigned_to_active_task": { try $0.test_task_creation_rejects_worktree_assigned_to_active_task() },
        "test_task_creation_serializes_repository_branch_reservations": { try $0.test_task_creation_serializes_repository_branch_reservations() },
        "test_persistence_store_open_failure_records_detailed_error": { try $0.test_persistence_store_open_failure_records_detailed_error() },
        "test_persistence_read_failure_records_detailed_error": { try $0.test_persistence_read_failure_records_detailed_error() },
        "test_task_store_recovers_direct_swiftdata_upgrades": { try $0.test_task_store_recovers_direct_swiftdata_upgrades() },
        "test_task_store_merges_legacy_sources_on_upgrade": { try $0.test_task_store_merges_legacy_sources_on_upgrade() },
        "test_legacy_swiftdata_store_is_left_untouched": { try $0.test_legacy_swiftdata_store_is_left_untouched() },
        "test_test_bundle_rejects_unisolated_data_directory": { try $0.test_test_bundle_rejects_unisolated_data_directory() },
        "test_task_store_serializes_cross_process_writes": { try $0.test_task_store_serializes_cross_process_writes() },
        "test_task_worktree_preparation_serializes_auto_branch_claims": { try $0.test_task_worktree_preparation_serializes_auto_branch_claims() },
        "test_auto_branch_gets_suffix_when_name_is_taken": { try $0.test_auto_branch_gets_suffix_when_name_is_taken() },
        "test_cli_help_lists_commands_by_group_and_audience": { try $0.test_cli_help_lists_commands_by_group_and_audience() },
    ]
}
