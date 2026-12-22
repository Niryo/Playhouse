from test_bridge_support import *
from test_bridge_support import __file__

class BridgeTestCases36:
    # The daemon deletes removed worktrees at background priority, whose disk I/O macOS throttles
    # while other I/O is busy (a Docker build, a concurrent suite), so even a small fixture folder
    # can take minutes to go. A wait returns as soon as the folder is gone.
    BACKGROUND_DELETION_TIMEOUT = 300

    def create_ignored_dependencies_repository(self, name):
        """A repository whose `node_modules` is ignored, as a JavaScript project's is."""
        repository = self.data_directory / name
        repository.mkdir()
        self.run_git(repository, "init", "--initial-branch=main")
        self.run_git(repository, "config", "user.name", "Playhouse Test")
        self.run_git(repository, "config", "user.email", "playhouse-test@example.invalid")
        (repository / ".gitignore").write_text("node_modules/\n", encoding="utf-8")
        (repository / "README.md").write_text("background removal fixture\n", encoding="utf-8")
        self.run_git(repository, "add", ".gitignore", "README.md")
        self.run_git(repository, "commit", "-m", "Baseline")
        return repository

    def fill_dependencies(self, worktree, count=2000):
        """A large ignored folder like the `node_modules` an agent installs."""
        for index in range(count):
            package = worktree / "node_modules" / f"package-{index // 100}"
            package.mkdir(parents=True, exist_ok=True)
            (package / f"file-{index}.js").write_text("module.exports = 1;\n", encoding="utf-8")

    def pending_deletions(self):
        directory = self.worktree_directory / ".pending-deletion"
        return sorted(directory.iterdir()) if directory.is_dir() else []

    def listed_worktrees(self, repository):
        return [
            line[len("worktree "):] for line in self.run_git(repository, "worktree", "list", "--porcelain").splitlines()
            if line.startswith("worktree ")
        ]

    def assert_branch_free(self, repository, branch):
        """A branch git still thinks is checked out can't be checked out again."""
        checkout = self.data_directory / f"branch-check-{uuid.uuid4().hex[:8]}"
        self.run_git(repository, "worktree", "add", str(checkout), branch)
        self.run_git(repository, "worktree", "remove", str(checkout))

    def install_removal_gh_fixture(self):
        gh_directory = self.data_directory / "removal-gh"
        gh_directory.mkdir()
        gh = gh_directory / "gh"
        copy_file(Path(__file__).resolve().parent / "fixtures" / "gh-fixture.sh", gh)
        gh.chmod(0o755)
        gh_state = gh_directory / "state"
        gh_state.write_text("", encoding="utf-8")
        return gh_state, {
            "PATH": f"{gh_directory}:{os.environ.get('PATH', '')}",
            "PLAYHOUSE_E2E_GH_STATE_PATH": str(gh_state),
            "PLAYHOUSE_E2E_GH_CALL_LOG": str(gh_directory / "calls"),
            "PLAYHOUSE_E2E_GH_CREATE_LOG": str(gh_directory / "create-calls"),
            "PLAYHOUSE_E2E_GH_DETECT_LOG": str(gh_directory / "detect-calls"),
        }

    def removal_events(self, event, path):
        return [item for item in self.diagnostic_events() if item.get("event") == event and item.get("pendingDeletionPath") == str(path)]

    # case-contract: test_task_done_and_delete_remove_worktrees_in_background | Moving a reviewed task whose worktree holds a large ignored node_modules folder to Done answers without waiting for its files: before the move returns, the worktree folder is renamed aside into the worktree root's pending-deletion folder and pruned from Git, so its path is gone, `git worktree list` no longer lists it and its branch can be checked out again, while reading the task, its conversation history and its pull request status answer at once. Its files are deleted in the background, which is recorded with its duration, and the renamed folder is gone once that finishes. Deleting a task removes its worktree the same way. A background deletion that fails is recorded with its error and duration and neither fails nor undoes the move; its renamed folder stays in the pending-deletion folder, and a later daemon deletes it in the background, recording a recovery sweep. In the window the task shows in Done as soon as it is dropped there.
    def test_task_done_and_delete_remove_worktrees_in_background(self):
        repository = self.create_ignored_dependencies_repository("background-removal-repository")
        task = self.create_repo_task("Background Done removal", [str(repository)], materialize=True)
        record = task["repositoryWorktrees"][0]
        worktree = Path(record["worktreePath"])
        self.fill_dependencies(worktree)
        self.assertEqual(self.run_git(worktree, "status", "--porcelain").strip(), "", "The dependencies are ignored, so Done needs no confirmation.")
        # The hold outlasts the move and the reads that follow it (about 2 seconds together).
        held = {"PLAYHOUSE_E2E_WORKTREE_DELETE_DELAY_SECONDS": "5"}

        started = time.monotonic()
        done = self.assert_success(self.call_cli("task", "move", task["id"], "Done", extra_environment=held)[0])
        self.assertLess(time.monotonic() - started, 5, "Done must not wait for the worktree's files to be deleted.")
        self.assertEqual(done["status"], "Done")
        self.assertFalse(worktree.exists(), "The worktree folder is renamed aside before the move answers.")
        pending = self.pending_deletions()
        self.assertEqual(len(pending), 1, "The renamed worktree waits in the pending-deletion folder.")
        self.assertTrue((pending[0] / "node_modules").is_dir(), "Its files are still being deleted after the move answered.")
        self.assertNotIn(str(worktree), self.listed_worktrees(repository), "Git no longer lists the removed worktree.")
        self.assert_branch_free(repository, record["branch"])
        self.assertTrue(self.branch_exists(repository, record["branch"]), "Done keeps the task branch.")
        # Nothing about the task waits for the deletion.
        _, gh_environment = self.install_removal_gh_fixture()
        started = time.monotonic()
        self.assertEqual(self.assert_success(self.call_cli("task", "get", task["id"])[0])["status"], "Done")
        self.assert_success(self.call_cli("conversation", "history", task["id"])[0])
        self.assert_success(self.call_cli("task", "pr", "status", task["id"], extra_environment=gh_environment)[0])
        self.assertLess(time.monotonic() - started, 6, "Reading the task, its history and its pull requests must not wait for the deletion.")
        self.assertTrue(pending[0].exists(), "The deletion is still held back while the task is read.")
        self.wait_for(lambda: not pending[0].exists(), "The background deletion removes the renamed worktree.", timeout=self.BACKGROUND_DELETION_TIMEOUT)
        succeeded = self.wait_for(lambda: self.removal_events("worktree.removal.delete_succeeded", pending[0]),
                                  "The finished deletion is recorded.")
        self.assertIn("durationMilliseconds", succeeded[0])
        self.assertEqual(succeeded[0]["reason"], "removal")
        events = [item.get("event") for item in self.diagnostic_events() if item.get("worktreePath") == str(worktree)]
        for expected in ["worktree.removal.watchman", "worktree.removal.renamed", "worktree.removal.unregistered"]:
            self.assertIn(expected, events, f"Each removal step is recorded: {expected}")
        unregistered = next(item for item in self.diagnostic_events()
                            if item.get("event") == "worktree.removal.unregistered" and item.get("worktreePath") == str(worktree))
        self.assertEqual(unregistered["method"], "admin-entry", "Only the removed worktree's own Git entry is dropped.")

        # Deleting a task removes its worktree the same way.
        deleted = self.create_repo_task("Background delete removal", [str(repository)], materialize=True)
        deleted_worktree = Path(deleted["repositoryWorktrees"][0]["worktreePath"])
        self.fill_dependencies(deleted_worktree, count=300)
        started = time.monotonic()
        self.assertTrue(self.assert_success(self.call_cli("task", "delete", deleted["id"], extra_environment=held)[0])["deleted"])
        self.assertLess(time.monotonic() - started, 5, "Deleting a task must not wait for its worktree's files.")
        self.assertFalse(deleted_worktree.exists())
        self.assertNotIn(str(deleted_worktree), self.listed_worktrees(repository))
        self.assert_branch_free(repository, deleted["repositoryWorktrees"][0]["branch"])
        pending = self.pending_deletions()
        self.assertEqual(len(pending), 1)
        self.wait_for(lambda: not pending[0].exists(), "The deleted task's worktree is deleted in the background.", timeout=self.BACKGROUND_DELETION_TIMEOUT)

        # A background deletion that fails is recorded and fails nothing; the folder stays until
        # a later daemon's sweep deletes it.
        restart = {
            "PLAYHOUSE_BRIDGE_SERVICE_NAME": f"{arguments.service_name}.removal-{uuid.uuid4().hex[:8]}",
            "PLAYHOUSE_E2E_CODEX_EXECUTABLE": str(self.data_directory / "codex-fixture"),
        }
        failing = self.create_repo_task("Failed removal", [str(repository)], materialize=True)
        failing_worktree = Path(failing["repositoryWorktrees"][0]["worktreePath"])
        self.fill_dependencies(failing_worktree, count=300)
        moved = self.assert_success(self.call_cli(
            "task", "move", failing["id"], "Done", extra_environment={**restart, "PLAYHOUSE_E2E_WORKTREE_DELETE_DELAY_SECONDS": "4"}
        )[0])
        self.assertEqual(moved["status"], "Done")
        leftover = self.pending_deletions()
        self.assertEqual(len(leftover), 1)
        # A folder that can't leave the pending-deletion folder can't be deleted.
        pending_directory = self.worktree_directory / ".pending-deletion"
        pending_directory.chmod(0o555)
        try:
            failed = self.wait_for(lambda: self.removal_events("worktree.removal.delete_failed", leftover[0]),
                                   "The failed deletion is recorded.", timeout=self.BACKGROUND_DELETION_TIMEOUT)
            self.assertIn("durationMilliseconds", failed[0])
            self.assertIn("errorDescription", failed[0])
        finally:
            pending_directory.chmod(0o755)
        self.assertTrue(leftover[0].exists(), "A failed deletion leaves the renamed folder for the sweep.")
        self.assertEqual(self.assert_success(self.call_cli("task", "get", failing["id"])[0])["status"], "Done",
                         "A failed background deletion doesn't undo the move.")
        self.kill_daemon(restart)
        self.assert_success(self.call_cli("status", extra_environment=restart)[0])
        self.wait_for(lambda: not leftover[0].exists(), "The next daemon's sweep deletes the leftover folder.", timeout=self.BACKGROUND_DELETION_TIMEOUT)
        self.wait_for(lambda: any(item.get("event") == "worktree.removal.sweep_started" for item in self.diagnostic_events()),
                      "The recovery sweep is recorded.")
        recovered = self.wait_for(lambda: self.removal_events("worktree.removal.delete_succeeded", leftover[0]),
                                  "The recovered deletion is recorded.")
        self.assertEqual(recovered[0]["reason"], "recovery")
        self.assertEqual(self.pending_deletions(), [])

    # case-contract: test_task_done_removes_orphaned_worktree | A task whose worktree Git no longer knows (its admin entry under the repository's .git/worktrees is gone, as a removal Git half finished leaves it, so every Git command in the folder fails) still moves to Done without confirmation: the move records the worktree as orphaned instead of failing on git status, renames it aside and deletes it in the background, so its folder is gone afterwards and Git doesn't list it. Deleting a task whose worktree is orphaned the same way succeeds and removes the folder. In the window, dropping the orphaned task on Done moves it to Done with no error alert.
    def test_task_done_removes_orphaned_worktree(self):
        def orphan(worktree):
            admin = (self.run_git(worktree, "rev-parse", "--git-dir").strip())
            shutil.rmtree(admin)
            broken = subprocess.run(["git", "-C", str(worktree), "status"], capture_output=True, text=True)
            self.assertNotEqual(broken.returncode, 0, "Git can no longer read the orphaned worktree.")

        task = self.create_repo_task("Orphaned Done", [str(self.primary)], materialize=True)
        worktree = Path(task["repositoryWorktrees"][0]["worktreePath"])
        orphan(worktree)
        done = self.assert_success(self.call_cli("task", "move", task["id"], "Done")[0])
        self.assertEqual(done["status"], "Done")
        self.assertFalse(worktree.exists(), "The orphaned worktree's folder is taken away.")
        self.assertNotIn(str(worktree), self.listed_worktrees(self.primary))
        events = self.diagnostic_events()
        self.assertTrue(any(item.get("event") == "worktree.check_changes.orphaned" and item.get("worktreePath") == str(worktree) for item in events),
                        "The change check records the orphaned worktree instead of failing.")
        self.assertTrue(any(item.get("event") == "worktree.removal.orphaned" and item.get("worktreePath") == str(worktree) for item in events))
        self.wait_for(lambda: self.pending_deletions() == [], "The orphaned folder is deleted in the background.", timeout=self.BACKGROUND_DELETION_TIMEOUT)

        deleted = self.create_repo_task("Orphaned delete", [str(self.primary)], materialize=True)
        deleted_worktree = Path(deleted["repositoryWorktrees"][0]["worktreePath"])
        orphan(deleted_worktree)
        self.assertTrue(self.assert_success(self.call_cli("task", "delete-check", deleted["id"])[0])["requiresConfirmation"],
                        "A task with a conversation still asks before it is deleted.")
        self.assertTrue(self.assert_success(self.call_cli("task", "delete", deleted["id"])[0])["deleted"])
        self.assertFalse(deleted_worktree.exists())
        self.wait_for(lambda: self.pending_deletions() == [], "The orphaned folder of the deleted task is deleted.", timeout=self.BACKGROUND_DELETION_TIMEOUT)

    # case-contract: test_task_pr_status_survives_missing_worktree | A task in Review whose linked pull request's worktree folder vanishes while a probe reads from it, whose worktree Git later lost track of, and whose worktree folder was then deleted by hand, still reads its pull request: a probe that loses its folder midway is retried once from the repository, `task pr status` runs GitHub CLI from the repository instead of the broken or missing folder and returns the pull request with the worktree's path, and once the pull request merged the task moves to Done. In the window the card keeps its pull request link and no pull request alert appears when the folder vanishes during a probe or is missing; when every probe fails the same way, the alert shows once and a later probe that fails the same way doesn't show it again.
    def test_task_pr_status_survives_missing_worktree(self):
        gh_state, gh_environment = self.install_removal_gh_fixture()
        task = self.create_repo_task("Missing worktree PR", [str(self.primary)], materialize=True)
        record = task["repositoryWorktrees"][0]
        worktree = Path(record["worktreePath"])
        url = "https://github.com/playhouse-test/fixture/pull/641"
        gh_state.write_text(f"head.{record['branch']}=641\n", encoding="utf-8")
        self.assert_success(self.call_cli("task", "pr", "link", task["id"], "--worktree", str(worktree), "--url", url, extra_environment=gh_environment)[0])

        def status():
            states = self.assert_success(self.call_cli("task", "pr", "status", task["id"], extra_environment=gh_environment)[0])
            return [(item["number"], item["worktreePath"], item["url"]) for item in states]

        calls = Path(gh_environment["PLAYHOUSE_E2E_GH_CALL_LOG"])

        def probes():
            return calls.read_text(encoding="utf-8").splitlines().count("641") if calls.exists() else 0

        # The folder vanishes while a probe reads from it: the probe started in the worktree.
        before = probes()
        gh_state.write_text(f"head.{record['branch']}=641\n641.hide-folder={worktree}\n", encoding="utf-8")
        self.assertEqual(status(), [(641, str(worktree), url)], "A worktree folder that vanishes during the probe doesn't fail the pull request read.")
        self.assertFalse(worktree.exists(), "The folder vanished while the probe ran.")
        self.assertEqual(probes() - before, 2, "The probe that lost its folder is retried once from the repository.")
        Path(f"{worktree}.hidden").rename(worktree)
        gh_state.write_text(f"head.{record['branch']}=641\n", encoding="utf-8")

        # Git loses track of the worktree: its admin entry is gone.
        shutil.rmtree(self.run_git(worktree, "rev-parse", "--git-dir").strip())
        self.assertEqual(status(), [(641, str(worktree), url)], "A worktree Git can't read doesn't fail the pull request read.")
        # The folder is then deleted by hand.
        shutil.rmtree(worktree)
        self.assertEqual(status(), [(641, str(worktree), url)], "A missing worktree folder doesn't fail the pull request read.")
        self.assertEqual(self.assert_success(self.call_cli("task", "get", task["id"])[0])["status"], "Review")

        gh_state.write_text(f"head.{record['branch']}=641\n641=merged\n", encoding="utf-8")
        done = self.assert_success(self.call_cli("task", "move", task["id"], "Done", extra_environment=gh_environment)[0])
        self.assertEqual(done["status"], "Done", "The merge is confirmed without the worktree folder.")
        self.assertTrue(done["repositoryWorktrees"][0]["isPullRequestMerged"])
        self.assertNotIn(str(worktree), self.listed_worktrees(self.primary))
