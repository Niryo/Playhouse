from test_bridge_support import *
from test_bridge_support import __file__

class BridgeTestCases35:
    def create_github_remote(self, name, branches):
        """A bare repository standing in for a GitHub repository: `main` and each of
        `branches` one commit ahead of it, as open pull requests' heads."""
        seed = self.data_directory / f"{name}-seed"
        seed.mkdir()
        self.run_git(seed, "init", "-q", "--initial-branch=main")
        self.run_git(seed, "config", "user.email", "playhouse-bridge-test@example.invalid")
        self.run_git(seed, "config", "user.name", "Playhouse Bridge Test")
        (seed / "README.md").write_text(f"{name} baseline.\n", encoding="utf-8")
        self.run_git(seed, "add", "README.md")
        self.run_git(seed, "commit", "-q", "-m", "Baseline")
        for branch in branches:
            self.run_git(seed, "checkout", "-q", "-b", branch, "main")
            (seed / f"{branch}.txt").write_text(f"{branch} change.\n", encoding="utf-8")
            self.run_git(seed, "add", f"{branch}.txt")
            self.run_git(seed, "commit", "-q", "-m", f"Work on {branch}")
        self.run_git(seed, "checkout", "-q", "main")
        bare = self.data_directory / f"{name}.git"
        self.run_git(self.data_directory, "clone", "-q", "--bare", str(seed), str(bare))
        return bare

    def clone_as_github(self, bare, destination, repository):
        """A local clone whose origin reads as https://github.com/<repository>.git, as a real
        clone's does, while fetches and pushes go to the bare repository."""
        self.run_git(self.data_directory, "clone", "-q", str(bare), str(destination))
        self.run_git(destination, "remote", "set-url", "origin", f"https://github.com/{repository}.git")
        self.run_git(destination, "config", f"url.{bare}.insteadOf", f"https://github.com/{repository}.git")

    def create_rootless_review_task(self, title):
        task = self.assert_success(self.call_cli("task", "create", "--title", title, "--prompt", "Fixture task description.")[0])
        self.complete_fixture_turn(task["id"])
        return self.assert_success(self.call_cli("task", "get", task["id"])[0])

    # case-contract: test_task_pr_link_by_url_without_worktree | `task pr link <task-id> --url <pr-url>` with no `--worktree` or `--repo` links any GitHub pull request to the task by its URL alone, reading it from GitHub without a checkout, and `task get` lists it under linkedPullRequests with its repository (owner/name), number and head branch while no worktree holds it; a URL that isn't a GitHub pull request is rejected as invalid_argument and one GitHub can't find fails, each leaving the task unchanged, and linking the same URL again keeps one record. `task pr status` lists it as linkOnly with its checks and health read from GitHub by URL (red for failing checks), and one GitHub reports closed is listed closed; `task pr conflicts` names a conflicting one as owner/name#N. The task card shows it as a #N link valued by that health, and the task header links it beside the repository chips. `task repository add-worktree --existing-branch <branch>` checks out the branch origin already has, tracking it, with no new branch, and the link-only pull request of that repository and branch moves onto the new worktree so one record remains, after which the header links it inside that worktree's chip; linking a pull request whose repository and branch match a worktree the task already has attaches it to that worktree at once. `task pr unlink` removes a link-only pull request and refuses one a worktree holds. Moving the task to Done is refused while a link-only pull request is unmerged, naming it, and `--allow-unmerged` moves it to Done.
    def test_task_pr_link_by_url_without_worktree(self):
        gh_state, detect_log, gh_environment = self.install_detect_gh_fixture("link-url-gh-fixture")
        bare = self.create_github_remote("linked-remote", ["feature-731", "feature-735"])
        local = self.data_directory / "linked-local"
        self.clone_as_github(bare, local, "playhouse-test/linked")
        task = self.create_rootless_review_task("Link by URL")
        self.assertEqual(task["repositoryWorktrees"], [])
        base = "https://github.com/playhouse-test/linked/pull/"
        states = "head.feature-731=731\n731.checks=failure\nhead.gone-branch=732\n732.closed=true\nhead.feature-735=735\nhead.elsewhere=736\n"
        gh_state.write_text(states, encoding="utf-8")
        link = ("task", "pr", "link", task["id"], "--url")

        def linked_numbers():
            return [item["number"] for item in self.assert_success(self.call_cli("task", "get", task["id"])[0]).get("linkedPullRequests", [])]

        self.assert_failure(self.call_cli(*link, "https://github.com/playhouse-test/linked/issues/731", expected_status=2, extra_environment=gh_environment)[0], "invalid_argument")
        missing, _ = self.call_cli(*link, base + "799", expected_status=1, extra_environment=gh_environment)
        self.assertFalse(missing["ok"])
        self.assertEqual(linked_numbers(), [], "Failed links change nothing.")

        linked = self.assert_success(self.call_cli(*link, base + "731", extra_environment=gh_environment)[0])
        self.assertEqual(linked["repositoryWorktrees"], [], "A URL-only link needs no worktree.")
        self.assertEqual(linked["linkedPullRequests"], [{
            "url": base + "731", "number": 731, "repository": "playhouse-test/linked", "headRefName": "feature-731",
            "isCrossRepository": False, "isPullRequestMerged": False, "isPullRequestClosed": False,
        }])
        self.assertTrue(any("\tpr view " + base + "731 --json" in line for line in detect_log.read_text(encoding="utf-8").splitlines()),
                        "The pull request is read from GitHub by its URL.")
        self.assert_success(self.call_cli(*link, base + "731", extra_environment=gh_environment)[0])
        self.assertEqual(linked_numbers(), [731], "Linking the same URL again keeps one record.")
        self.assert_success(self.call_cli(*link, base + "732", extra_environment=gh_environment)[0])
        self.assertEqual(linked_numbers(), [731, 732])

        status = {item["number"]: item for item in self.assert_success(self.call_cli("task", "pr", "status", task["id"], extra_environment=gh_environment)[0])}
        self.assertEqual(sorted(status), [731, 732])
        self.assertEqual((status[731].get("linkOnly"), status[731]["worktreePath"], status[731]["repositoryPath"], status[731]["branch"]),
                         (True, "", "playhouse-test/linked", "feature-731"))
        self.assertEqual((status[731]["checks"], status[731]["failingChecks"], status[731]["health"]), ("failure", ["fixture-ci"], "red"))
        self.assertEqual((status[732].get("linkOnly"), status[732]["closed"]), (True, True), "A closed link-only pull request is listed closed.")
        gh_state.write_text(states + "731=conflicting\n", encoding="utf-8")
        conflicts = self.assert_success(self.call_cli("task", "pr", "conflicts", task["id"], extra_environment=gh_environment)[0])
        self.assertEqual(conflicts["repositories"], ["playhouse-test/linked#731"])
        gh_state.write_text(states, encoding="utf-8")

        # A worktree added by hand on the pull request's existing branch takes it over.
        added = self.assert_success(self.call_cli(
            "task", "repository", "add-worktree", task["id"], "--repo", str(local), "--existing-branch", "feature-731",
            extra_environment=gh_environment,
        )[0])
        self.assertEqual(len(added["repositoryWorktrees"]), 1)
        record = added["repositoryWorktrees"][0]
        self.assertEqual((record["branch"], record["pullRequestNumber"], record["pullRequestURL"]), ("feature-731", 731, base + "731"))
        self.assertEqual([item["number"] for item in added["linkedPullRequests"]], [732], "The attached pull request has one record.")
        worktree = Path(record["worktreePath"])
        self.assertEqual(self.run_git(worktree, "branch", "--show-current").strip(), "feature-731", "No new branch is made.")
        self.assertEqual(self.run_git(worktree, "rev-parse", "HEAD").strip(),
                         self.run_git(bare, "rev-parse", "refs/heads/feature-731").strip(), "The worktree is origin's branch.")
        self.assertEqual(self.run_git(worktree, "rev-parse", "--abbrev-ref", "@{upstream}").strip(), "origin/feature-731")

        # A pull request whose branch a worktree already has attaches to it at once.
        with_worktree = self.assert_success(self.call_cli(
            "task", "repository", "add-worktree", task["id"], "--repo", str(local), "--existing-branch", "feature-735",
            extra_environment=gh_environment,
        )[0])
        self.assertIsNone(with_worktree["repositoryWorktrees"][1].get("pullRequestNumber"))
        attached = self.assert_success(self.call_cli(*link, base + "735", extra_environment=gh_environment)[0])
        self.assertEqual(attached["repositoryWorktrees"][1]["pullRequestNumber"], 735)
        self.assertEqual([item["number"] for item in attached["linkedPullRequests"]], [732])

        self.assert_failure(self.call_cli("task", "pr", "unlink", task["id"], "--url", base + "731", expected_status=2)[0], "invalid_argument")
        self.assert_failure(self.call_cli("task", "pr", "unlink", task["id"], "--url", base + "798", expected_status=3)[0], "not_found")
        unlinked = self.assert_success(self.call_cli("task", "pr", "unlink", task["id"], "--url", base + "732")[0])
        self.assertEqual(unlinked.get("linkedPullRequests", []), [])
        self.assertEqual(linked_numbers(), [], "Unlinking persists.")

        # An unmerged link-only pull request holds Done back like any other.
        self.assert_success(self.call_cli(*link, base + "736", extra_environment=gh_environment)[0])
        gh_state.write_text(states + "731=merged\n735=merged\n", encoding="utf-8")
        refused, _ = self.call_cli("task", "move", task["id"], "Done", expected_status=1, extra_environment=gh_environment)
        self.assert_failure(refused, "invalid_transition")
        self.assertIn("#736", refused["error"]["message"])
        self.assertNotIn("#731", refused["error"]["message"])
        done = self.assert_success(self.call_cli("task", "move", task["id"], "Done", "--allow-unmerged", extra_environment=gh_environment)[0])
        self.assertEqual(done["status"], "Done")
        self.assertEqual([item["number"] for item in done["linkedPullRequests"]], [736], "The Done task keeps its link-only pull request listed.")

    # case-contract: test_task_pr_autopilot_checks_out_link_only_pull_request | When autopilot must change a red pull request linked by URL alone, it finds the pull request's repository among those under the repository suggestions folder by its origin, or clones it there with `gh repo clone`, adds a task worktree that checks out the pull request's existing head branch as origin has it (no new branch, so pushes update the pull request), moves the pull request onto that worktree, and sends its fix turn naming the pull request, with the worktree among the task's workspace roots. A link-only pull request whose head lives in a fork is not checked out: the pass reports stalled, the task moves to Waiting Response with a reason naming the fork, and the pull request stays linked by URL with that problem, which `task pr status` reports and the task header's status message shows; a repository the clone can't reach does the same with GitHub's error. A green link-only pull request beside a red one, even a fork's, stays linked by URL and doesn't stop the fix. A merged link-only pull request shows merged and autopilot leaves it alone.
    def test_task_pr_autopilot_checks_out_link_only_pull_request(self):
        gh_state, detect_log, gh_environment = self.install_detect_gh_fixture("autopilot-link-gh-fixture")
        suggestions = self.data_directory / "suggestions"
        suggestions.mkdir()
        self.assert_success(self.call_cli("settings", "set-parent", suggestions)[0])
        cloned_remote = self.create_github_remote("autopilot-remote", ["pr-741"])
        local_remote = self.create_github_remote("existing-remote", ["pr-744"])
        existing = suggestions / "existing-clone"
        self.clone_as_github(local_remote, existing, "playhouse-test/existing")
        task = self.create_rootless_review_task("Autopilot link-only")
        link = ("task", "pr", "link", task["id"], "--url")

        def autopilot():
            return self.assert_success(self.call_cli("task", "pr", "autopilot", task["id"], extra_environment=gh_environment)[0])

        def current():
            return self.assert_success(self.call_cli("task", "get", task["id"])[0])

        # A merged link-only pull request is shown merged and left alone.
        gh_state.write_text("head.finished=743\n743=merged\n", encoding="utf-8")
        merged_task = self.assert_success(self.call_cli(*link, "https://github.com/playhouse-test/autopilot/pull/743", extra_environment=gh_environment)[0])
        self.assertTrue(merged_task["linkedPullRequests"][0]["isPullRequestMerged"])
        self.assertEqual(autopilot()["action"], "merged")
        self.assertEqual(current()["repositoryWorktrees"], [], "A merged pull request is never checked out.")
        self.assert_success(self.call_cli("task", "pr", "unlink", task["id"], "--url", "https://github.com/playhouse-test/autopilot/pull/743")[0])

        # A fork's head branch is in another repository: autopilot doesn't check it out.
        gh_state.write_text("head.fork-feature=742\n742.fork=true\n742.checks=failure\n", encoding="utf-8")
        fork_url = "https://github.com/playhouse-test/autopilot/pull/742"
        self.assertTrue(self.assert_success(self.call_cli(*link, fork_url, extra_environment=gh_environment)[0])["linkedPullRequests"][0]["isCrossRepository"])
        stalled = autopilot()
        self.assertEqual(stalled["action"], "stalled")
        self.assertIn("fork", stalled["reason"])
        stalled_task = current()
        self.assertEqual(stalled_task["status"], "Waiting Response")
        self.assertIn("fork", stalled_task["statusMessage"])
        self.assertEqual(stalled_task["repositoryWorktrees"], [])
        self.assertIn("fork", stalled_task["linkedPullRequests"][0]["autopilotProblem"], "The problem is recorded on the pull request.")
        fork_status = self.assert_success(self.call_cli("task", "pr", "status", task["id"], extra_environment=gh_environment)[0])
        self.assertIn("fork", fork_status[0]["problem"])
        self.assertFalse(any(line.startswith("clone\t") for line in detect_log.read_text(encoding="utf-8").splitlines()))
        self.assert_success(self.call_cli("task", "pr", "unlink", task["id"], "--url", fork_url)[0])

        # A repository the clone can't reach stalls the same way, with GitHub's error.
        cloned_url = "https://github.com/playhouse-test/autopilot/pull/741"
        states = f"head.pr-741=741\n741.checks=failure\n741.base=main\n741.remote={cloned_remote}\n"
        gh_state.write_text(states, encoding="utf-8")
        self.complete_fixture_turn(task["id"])
        self.assert_success(self.call_cli(*link, cloned_url, extra_environment=gh_environment)[0])
        unreachable = autopilot()
        self.assertEqual(unreachable["action"], "stalled")
        self.assertIn("Could not resolve to a Repository", unreachable["reason"])
        self.assertEqual([item["number"] for item in current()["linkedPullRequests"]], [741], "It stays linked by URL.")
        self.assertFalse((suggestions / "autopilot").exists())

        # With access, autopilot clones the repository into the suggestions folder and
        # checks out the pull request's existing branch before its fix turn.
        gh_state.write_text(states + f"clone.playhouse-test/autopilot={cloned_remote}\n", encoding="utf-8")
        self.complete_fixture_turn(task["id"])
        observed = {}

        def while_fixing(environment):
            observed["task"] = current()
            gh_state.write_text(states.replace("741.checks=failure", "741.checks=pending") + f"clone.playhouse-test/autopilot={cloned_remote}\n", encoding="utf-8")

        fixed = self.drive_held_fixture_command(task["id"], ["task", "pr", "autopilot", task["id"]], "completed",
                                                on_hold=while_fixing, extra_environment=gh_environment)
        self.assertEqual(fixed["action"], "fixed")
        clone = suggestions / "autopilot"
        self.assertTrue((clone / ".git").is_dir(), "The missing repository is cloned into the suggestions folder.")
        cloned = [line.split("\t") for line in detect_log.read_text(encoding="utf-8").splitlines() if line.startswith("clone\t")]
        # The unreachable attempt before it is logged too, at the same destination.
        self.assertEqual([(repository, Path(destination).resolve()) for _, repository, destination in cloned], [("playhouse-test/autopilot", clone.resolve())] * 2)
        during = observed["task"]
        self.assertEqual(during["status"], "In Progress")
        self.assertEqual(during.get("linkedPullRequests", []), [], "The pull request moved onto the worktree.")
        record = during["repositoryWorktrees"][0]
        self.assertEqual((str(Path(record["repositoryPath"]).resolve()), record["branch"], record["pullRequestNumber"], record["mergeTarget"]),
                         (str(clone.resolve()), "pr-741", 741, "main"))
        self.assertIn(record["worktreePath"], during["workspaceRoots"])
        worktree = Path(record["worktreePath"])
        self.assertEqual(self.run_git(worktree, "branch", "--show-current").strip(), "pr-741", "The existing branch is checked out, not a new one.")
        self.assertEqual(self.run_git(worktree, "rev-parse", "HEAD").strip(), self.run_git(cloned_remote, "rev-parse", "refs/heads/pr-741").strip())
        self.assertEqual(self.run_git(worktree, "rev-parse", "--abbrev-ref", "@{upstream}").strip(), "origin/pr-741")
        history = self.assert_success(self.call_cli(
            "conversation", "history", task["id"], extra_environment={"PLAYHOUSE_E2E_CODEX_EXECUTABLE": str(self.data_directory / "codex-fixture")},
        )[0])
        prompt = [item["text"] for item in history["messages"] if item["role"] == "user"][-1]
        self.assertTrue(prompt.startswith("Playhouse autopilot:"), prompt)
        self.assertIn("#741", prompt)

        # A repository already under the suggestions folder is found by its origin, not cloned.
        clones_before = [line for line in detect_log.read_text(encoding="utf-8").splitlines() if line.startswith("clone\t")]
        gh_state.write_text(
            states.replace("741.checks=failure", "741.checks=success")
            + f"head.pr-744=744\n744.checks=failure\n744.remote={local_remote}\nhead.fork-green=745\n745.fork=true\n745.checks=success\n",
            encoding="utf-8",
        )
        self.assert_success(self.call_cli(*link, "https://github.com/playhouse-test/existing/pull/744", extra_environment=gh_environment)[0])
        # A green fork's pull request beside it is left linked by URL and doesn't stop the fix.
        self.assert_success(self.call_cli(*link, "https://github.com/playhouse-test/autopilot/pull/745", extra_environment=gh_environment)[0])
        found = self.drive_held_fixture_command(task["id"], ["task", "pr", "autopilot", task["id"]], "completed", extra_environment=gh_environment)
        self.assertEqual(found["action"], "fixed")
        self.assertEqual([line for line in detect_log.read_text(encoding="utf-8").splitlines() if line.startswith("clone\t")], clones_before)
        second = next(item for item in current()["repositoryWorktrees"] if item.get("pullRequestNumber") == 744)
        self.assertEqual((str(Path(second["repositoryPath"]).resolve()), second["branch"]), (str(existing.resolve()), "pr-744"))
        self.assertEqual([item["number"] for item in current()["linkedPullRequests"]], [745], "The green fork's pull request stays linked by URL.")
