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

    # case-contract: test_task_pr_link_by_url_without_worktree | Above three header chips the repository menu includes URL-only chips and groups exclusively merged PRs below pending repositories. `task pr link <task-id> --url <pr-url>` with no `--worktree` or `--repo` links any GitHub pull request to the task by its URL alone, reading it from GitHub without a checkout, and `task get` lists it under linkedPullRequests with its repository (owner/name), number and head branch while no worktree holds it; a URL that isn't a GitHub pull request is rejected as invalid_argument and one GitHub can't find fails, each leaving the task unchanged, and linking the same URL again keeps one record. `task pr status` lists it as linkOnly with its checks and health read from GitHub by URL (red for failing checks), and one GitHub reports closed is listed closed; `task pr conflicts` names a conflicting one as owner/name#N. The task card shows it as a #N link valued by that health, and the task header shows it beside the repository chips in a chip like theirs that shows the GitHub repository's name without its owner, `linked`, as text before its #N link, one chip per repository holding each of that repository's URL-linked pull requests. `task repository add-worktree --existing-branch <branch>` checks out the branch origin already has, tracking it, with no new branch, and the link-only pull request of that repository and branch moves onto the new worktree so one record remains, after which the header links it inside that worktree's chip; linking a pull request whose repository and branch match a worktree the task already has attaches it to that worktree at once. `task pr unlink` removes a link-only pull request and refuses one a worktree holds. Moving the task to Done is refused while a link-only pull request is unmerged, naming it, and cancelling leaves it unchanged. Confirmation (--allow-unmerged) closes open links only and a failure prevents Done. A confirmed merge stays a single event when its linked record moves onto a worktree, and a closed unmerged link emits no merge event.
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
        def watch(number):
            return self.monitor("create", "--config", self.monitor_config(eventTrigger={
                "name": "task.pullRequestMerged", "fields": {"taskID": task["id"], "number": number}
            }))["id"]

        merged_event, closed_event = watch(731), watch(732)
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

        gh_state.write_text(states + "731=merged\n", encoding="utf-8")
        self.assert_success(self.call_cli("task", "pr", "status", task["id"], extra_environment=gh_environment)[0])
        self.wait_for_monitor_settlement(merged_event)
        self.assertIsNone(self.monitor("get", closed_event).get("lastRun"))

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

        attached_status = self.assert_success(self.call_cli("task", "pr", "status", task["id"], extra_environment=gh_environment)[0])
        self.assertTrue(next(item for item in attached_status if item["number"] == 731)["merged"])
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
        self.assertEqual(refused["error"].get("reason"), "unmerged_pull_requests",
                         "The refusal names what the board asks the user to confirm.")
        self.assertNotIn("#731", refused["error"]["message"])
        self.assertIn("Open linked pull requests will be closed", refused["error"]["message"])
        self.assertNotIn("736.closed=true", gh_state.read_text())
        initial = gh_state.read_text()
        gh_state.write_text(initial + "736.fail-close=true\n")
        failure, _ = self.call_cli("task", "move", task["id"], "Done", "--allow-unmerged", expected_status=1, extra_environment=gh_environment)
        self.assertIn("close failed", failure["error"]["message"])
        self.assertEqual(self.assert_success(self.call_cli("task", "get", task["id"])[0])["status"], "Review")
        gh_state.write_text(initial)
        done = self.assert_success(self.call_cli("task", "move", task["id"], "Done", "--allow-unmerged", extra_environment=gh_environment)[0])
        self.assertEqual(done["status"], "Done")
        self.assertEqual([line for line in gh_state.read_text().splitlines() if line.endswith(".closed=true") and line not in initial], ["736.closed=true"])
        self.assertTrue(done["linkedPullRequests"][0]["isPullRequestClosed"])
        self.assertEqual([item["number"] for item in done["linkedPullRequests"]], [736], "The Done task keeps its link-only pull request listed.")

        self.assertEqual(len(self.monitor("history", merged_event)), 1, "Moving the same link to a worktree cannot publish again.")
        self.assertIsNone(self.monitor("get", closed_event).get("lastRun"))

    # case-contract: test_task_pr_autopilot_checks_out_link_only_pull_request | When autopilot must change a red pull request linked by URL alone, it finds the pull request's repository among those under the repository suggestions folder by its origin, or clones it there with `gh repo clone`, adds a task worktree that checks out the pull request's existing head branch as origin has it (no new branch, so pushes update the pull request), moves the pull request onto that worktree, and sends its fix turn naming the pull request, with the worktree among the task's workspace roots. A link-only pull request whose head lives in a fork is not checked out: the pass reports stalled, the task moves to Waiting Response with a reason naming the fork, and the pull request stays linked by URL with that problem, which `task pr status` reports and the task header's status message shows; a repository the clone can't reach does the same with GitHub's error. A green link-only pull request beside a red one, even a fork's, stays linked by URL and doesn't stop the fix. A merged link-only pull request shows merged and autopilot leaves it alone. The task card shows the mode picker for an open URL-linked pull request both without a worktree and alongside a merged PR on a worktree. Choosing Green in Review clones the missing repository and runs the fix turn when checkout succeeds, and reports the clone error when it fails. A URL-linked pull request shows as #N on the card, the same as a pull request on a worktree, and in the task header as a repository chip that shows its GitHub repository's name, `autopilot`, as text before #N, also beside a worktree's chip. Beside the merged worktree pull request, the two open URL-linked ones don't fit on the card, so all three move into the popover of its "3 PRs" button, the open ones first and the merged one last, while the mode picker stays on the card.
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
        self.set_pull_request_mode(task["id"], "autopilot", extra_environment=gh_environment)
        self.wait_for(lambda: current()["status"] == "Waiting Response", "Choosing Green follows the URL-linked pull request.")
        self.assertIn("Could not resolve to a Repository", current()["statusMessage"])
        self.assertEqual(self.pull_request_mode(task["id"]), "autopilot")
        self.set_pull_request_mode(task["id"], None)
        self.assertEqual([item["number"] for item in current()["linkedPullRequests"]], [741], "It stays linked by URL.")
        self.assertFalse((suggestions / "autopilot").exists())

        # With access, autopilot clones the repository into the suggestions folder and
        # checks out the pull request's existing branch before its fix turn.
        gh_state.write_text(states + f"clone.playhouse-test/autopilot={cloned_remote}\n", encoding="utf-8")
        self.complete_fixture_turn(task["id"])
        executable = self.data_directory / "codex-fixture"
        hold = executable.with_suffix(".hold-release")
        active = executable.with_suffix(".turn-active")
        release = executable.with_suffix(".turn-release")
        fixture_environment = {"PLAYHOUSE_E2E_CODEX_EXECUTABLE": str(executable), **gh_environment}
        hold.touch()
        try:
            self.set_pull_request_mode(task["id"], "autopilot", extra_environment=fixture_environment)
            self.wait_for(active.exists, "Choosing Green should clone the repository and start a fix turn.", timeout=60)
            during = current()
            gh_state.write_text(states.replace("741.checks=failure", "741.checks=pending") + f"clone.playhouse-test/autopilot={cloned_remote}\n", encoding="utf-8")
            self.set_pull_request_mode(task["id"], None)
            self.assert_success(self.call_cli("task", "outcome", task["id"], "completed", extra_environment=fixture_environment)[0])
        finally:
            release.write_text("Release the fixture turn.\n", encoding="utf-8")
            hold.unlink(missing_ok=True)
        self.wait_for(lambda: any(
            event.get("event") == "plugin.pull_request_mode.followed"
            and event.get("taskID") == task["id"] and event.get("trigger") == "mode" and event.get("action") == "fixed"
            for event in self.diagnostic_events()
        ), "The Green mode pass finishes.", timeout=60)
        self.wait_for(lambda: not active.exists(), "The fix turn releases its fixture.")
        release.unlink(missing_ok=True)
        clone = suggestions / "autopilot"
        self.assertTrue((clone / ".git").is_dir(), "The missing repository is cloned into the suggestions folder.")
        cloned = [line.split("\t") for line in detect_log.read_text(encoding="utf-8").splitlines() if line.startswith("clone\t")]
        # The unreachable attempt before it is logged too, at the same destination.
        self.assertEqual([(repository, Path(destination).resolve()) for _, repository, destination in cloned], [("playhouse-test/autopilot", clone.resolve())] * 2)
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
            states.replace("741.checks=failure", "741=merged")
            + f"head.pr-744=744\n744.checks=failure\n744.remote={local_remote}\nhead.fork-green=745\n745.fork=true\n745.checks=success\n",
            encoding="utf-8",
        )
        self.assert_success(self.call_cli(*link, "https://github.com/playhouse-test/existing/pull/744", extra_environment=gh_environment)[0])
        # A green fork's pull request beside it is left linked by URL and doesn't stop the fix.
        self.assert_success(self.call_cli(*link, "https://github.com/playhouse-test/autopilot/pull/745", extra_environment=gh_environment)[0])
        self.assert_success(self.call_cli("task", "pr", "status", task["id"], extra_environment=gh_environment)[0])
        mixed = current()
        self.assertTrue(mixed["repositoryWorktrees"][0]["isPullRequestMerged"])
        self.assertEqual([item["number"] for item in mixed["linkedPullRequests"] if not item["isPullRequestMerged"]], [744, 745])
        self.assertEqual([item["repository"] for item in mixed["linkedPullRequests"] if not item["isPullRequestMerged"]],
                         ["playhouse-test/existing", "playhouse-test/autopilot"], "Each records its GitHub repository, which the header names.")
        found = self.drive_held_fixture_command(task["id"], ["task", "pr", "autopilot", task["id"]], "completed", extra_environment=gh_environment)
        self.assertEqual(found["action"], "fixed")
        self.assertEqual([line for line in detect_log.read_text(encoding="utf-8").splitlines() if line.startswith("clone\t")], clones_before)
        second = next(item for item in current()["repositoryWorktrees"] if item.get("pullRequestNumber") == 744)
        self.assertEqual((str(Path(second["repositoryPath"]).resolve()), second["branch"]), (str(existing.resolve()), "pr-744"))
        self.assertEqual([item["number"] for item in current()["linkedPullRequests"]], [745], "The green fork's pull request stays linked by URL.")

    # case-contract: test_pull_request_mode_follows_url_linked_pull_request_when_creation_fails | A worktree whose pull request can't be opened (its branch has no remote to publish to) doesn't stop Green or Merge from acting on a pull request the task already links by URL. Without such a link, choosing Merge in Review records the failed creation and follows nothing. With an open link-only pull request whose repository isn't checked out anywhere, choosing Merge still records the failed creation, then its pass clones the repository into the repository suggestions folder, adds a worktree on the pull request's existing head branch tracking origin, moves the pull request onto it and merges it once green; the task's own worktree keeps no pull request and the task stays in Review.
    def test_pull_request_mode_follows_url_linked_pull_request_when_creation_fails(self):
        gh_state, detect_log, gh_environment = self.install_detect_gh_fixture("mode-link-merge-gh-fixture")
        create_log = detect_log.with_name("create-calls")
        suggestions = self.data_directory / "suggestions"
        suggestions.mkdir()
        self.assert_success(self.call_cli("settings", "set-parent", suggestions)[0])
        remote = self.create_github_remote("mode-link-remote", ["pr-751"])
        task = self.create_repo_task("Merge a URL-linked PR", [self.primary], merge_targets={self.primary: "main"}, materialize=True)
        self.assertEqual(task["status"], "Review")
        own = task["repositoryWorktrees"][0]["worktreePath"]

        def events(name, **fields):
            return [event for event in self.diagnostic_events() if event.get("event") == name and event.get("taskID") == task["id"]
                    and all(event.get(key) == value for key, value in fields.items())]

        def current():
            return self.assert_success(self.call_cli("task", "get", task["id"])[0])

        # With nothing linked, a pull request that couldn't be opened isn't followed.
        self.set_pull_request_mode(task["id"], "merge", extra_environment=gh_environment)
        self.wait_for(lambda: events("task.review.auto_pr.failed", trigger="mode"), "Choosing Merge tries to open the task's pull request.")
        self.assertIn("no Git remote configured for publishing", events("task.review.auto_pr.failed", trigger="mode")[0]["error"])
        time.sleep(2)
        self.assertEqual(events("plugin.pull_request_mode.follow", trigger="mode"), [], "Nothing is followed while no pull request is linked.")
        self.set_pull_request_mode(task["id"], None)

        # An open pull request linked by URL alone, in a repository nothing has checked out.
        url = "https://github.com/playhouse-test/mode-link/pull/751"
        gh_state.write_text(
            f"head.pr-751=751\n751=unmerged\n751.base=main\n751.remote={remote}\nclone.playhouse-test/mode-link={remote}\n", encoding="utf-8",
        )
        self.assert_success(self.call_cli("task", "pr", "link", task["id"], "--url", url, extra_environment=gh_environment)[0])
        self.set_pull_request_mode(task["id"], "merge", extra_environment=gh_environment)
        self.wait_for(lambda: len(events("task.review.auto_pr.failed", trigger="mode")) == 2, "The task's own pull request still can't be opened.")
        self.wait_for(lambda: events("plugin.pull_request_mode.followed", trigger="mode"), "Merge goes on to the URL-linked pull request.", timeout=60)
        self.assertEqual(events("plugin.pull_request_mode.followed", trigger="mode")[-1]["action"], "merged")
        self.assertIn("merged\t751\t", create_log.read_text(encoding="utf-8"))
        self.assertNotIn("created\t", create_log.read_text(encoding="utf-8"), "The failed branch never reached gh pr create.")

        clone = suggestions / "mode-link"
        self.assertTrue((clone / ".git").is_dir(), "The missing repository is cloned into the suggestions folder.")
        cloned = [line.split("\t") for line in detect_log.read_text(encoding="utf-8").splitlines() if line.startswith("clone\t")]
        self.assertEqual([(repository, Path(destination).resolve()) for _, repository, destination in cloned], [("playhouse-test/mode-link", clone.resolve())])
        after = current()
        self.assertEqual(after["status"], "Review")
        self.assertEqual(after.get("linkedPullRequests", []), [], "The pull request moved onto its new worktree.")
        self.assertIsNone(next(item for item in after["repositoryWorktrees"] if item["worktreePath"] == own).get("pullRequestNumber"))
        record = next(item for item in after["repositoryWorktrees"] if item.get("pullRequestNumber") == 751)
        self.assertEqual((str(Path(record["repositoryPath"]).resolve()), record["branch"], record["mergeTarget"], record["isPullRequestMerged"]),
                         (str(clone.resolve()), "pr-751", "main", True))
        worktree = Path(record["worktreePath"])
        self.assertEqual(self.run_git(worktree, "rev-parse", "--abbrev-ref", "@{upstream}").strip(), "origin/pr-751")
        self.assertEqual(self.run_git(worktree, "rev-parse", "HEAD").strip(), self.run_git(remote, "rev-parse", "refs/heads/pr-751").strip())

    # case-contract: test_task_todos_float_beside_the_conversation | A task's agent keeps todos, checkpoints of its work, with `task todo`: Playhouse's task instructions (the same text Claude and Codex get) tell it to break multi-step work into small todos, work them one at a time, complete each when done, cancel unneeded ones, list them before finishing and skip them for small work, and once they use todos to keep at least one open while still working, unset a todo they go back to instead of leaving everything checked, add one for new work before completing the last open one and complete the last only when the work is finished, just before reporting the outcome, expect task outcome completed to be rejected while any todo is pending or in progress, start a todo (mark it in progress) when they begin it and unset one they set aside unfinished, giving the add, start, complete, cancel, unset and list commands. A Claude agent following them adds three todos in one call, completes the first and cancels the second, and those commands show in the conversation history as timeline tool rows like any other call, while the text written before and after them still reads as one answer. `task todo add` numbers new todos after the last one (1, 2, 3…), several per call; complete and cancel set a todo's status in place (completed, cancelled), start marks a todo in progress in place until it is completed, cancelled or unset (starting a completed one moves it to the bottom, in progress), and unset makes a completed or cancelled todo pending again and moves it to the bottom of the list with its number (an in-progress one turns pending in place and a pending one stays put), a leading # being accepted; each answers with every todo, and `task todo list` and `task get` list them in order across fresh CLI reads. A blank or overlong title, more todos than a task holds (50), a todo number the task lacks or that isn't a number, a missing --title and an unknown task are rejected without changing the todos, the old `task todo reopen` is refused as undeclared, and a Done task's todos can't change. In the window, the task's conversation shows its todos as a bare, spaced list with no panel or header floating at the transcript's leading edge, centered on its height, counting done ones (completed or cancelled) against all, each row valued by its status with cancelled ones crossed out and an in-progress one's circle a spinner, and the transcript's messages make room for it instead of running under it; it stays in place while the transcript scrolls and follows todo changes the CLI makes while the task is open, showing an unset todo pending at the bottom, a started todo in progress, an unset in-progress todo pending again in place, and an in-progress todo checked once completed, and orders done todos above the rest (pending or in progress), each in list order, so a todo cancelled below pending ones moves up above them. It shows at most 12 todos: past that, done todos (never in-progress ones) drop off the top, only as many as needed, so no undone todo drops while a done one shows, and an "N more" count below the last one shown counts the rest, so completing the top todos reveals the bottom ones until none wait. It is still there after a relaunch, and a task with no todos shows no list. Board turns receive a hidden snapshot of the current todo IDs, titles and statuses. A turn without todos, a standalone chat turn and an active steer have no snapshot. An optimized queued follow-up gets the updated status and no earlier snapshot in its seed. The transcript shows the actual messages, and long lists summarize completed and cancelled todos by count while keeping the open rows.
    def test_task_todos_float_beside_the_conversation(self):
        environment = self.install_claude_fixture("claude-fixture-todos")
        task_id = self.create_task(title="Todo checkpoints", provider="claude")["id"]

        def todos(response):
            return [(todo["id"], todo["title"], todo["status"]) for todo in self.assert_success(response)["todos"]]

        def listed():
            return todos(self.call_cli("task", "todo", "list", task_id)[0])

        self.assertEqual(listed(), [], "A new task has no todos.")
        self.assertEqual(self.assert_success(self.call_cli("task", "get", task_id)[0])["todos"], [])

        # The agent keeps todos with the commands its instructions give it.
        self.assert_success(self.call_cli("conversation", "send", task_id, "--message", "Keep todo checkpoints for this work.",
                                          extra_environment=environment)[0])
        turns = json.loads(Path(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"] + ".history").read_text(encoding="utf-8"))["turns"]
        todo_tag = "<playhouse-todo-state>"
        self.assertNotIn(todo_tag, turns[0]["userText"])
        arguments = turns[0]["arguments"]
        instructions = arguments[arguments.index("--append-system-prompt") + 1]
        for phrase in ["break it up front into small, concrete todos", "work through them one at a time",
                       "mark it complete as soon as it is done", "Cross out (cancel) a todo that turns out to be unnecessary",
                       "list the todos to check what is left", "Todos are optional", "skip them for small or single-step work",
                       f"'{self.cli}' task todo add {task_id} --title", f"'{self.cli}' task todo complete {task_id} <todo-id>",
                       f"'{self.cli}' task todo cancel {task_id} <todo-id>", f"'{self.cli}' task todo unset {task_id} <todo-id>",
                       f"'{self.cli}' task todo list {task_id}", f"'{self.cli}' task todo start {task_id} <todo-id>",
                       "start a todo (mark it in progress) when you begin it",
                       "If you set a todo aside before finishing it, unset it so it no longer shows as in progress",
                       "keep at least one todo open while you are still working", "unset it instead of leaving everything checked",
                       "moves to the bottom of the list", "add a todo for it before you complete the last open one",
                       "Complete the last open todo only when the work is finished, just before you report the task's outcome",
                       "`task outcome completed` is rejected while any todo is pending or in progress"]:
            self.assertIn(phrase, instructions)
        report_outputs = [json.loads(command["output"].splitlines()[-1]) for command in turns[0]["reportCommands"]]
        self.assertTrue(all(output["ok"] for output in report_outputs), report_outputs)
        self.assertEqual(listed(), [(1, "Read the fixture", "completed"), (2, "Rewrite the parser", "cancelled"),
                                    (3, "Run the checks", "pending")], "The agent's own todo commands reach the task.")
        history = self.assert_success(self.call_cli("conversation", "history", task_id, extra_environment=environment)[0])
        # The todo calls are bookkeeping, so the agent's text before and after them reads as one answer.
        self.assertIn("Breaking the work into todos.\n\nTodo checkpoints kept.", [message["text"] for message in history["messages"]])
        self.assertNotIn(" task todo ", json.dumps(history["messages"]), "No todo command leaks into a message's text.")
        # Nothing is hidden: each todo command is a timeline row with its place, like any other call.
        todo_rows = [activity for activity in history["timelineActivities"] if " task todo " in (activity.get("input") or "")]
        self.assertEqual(sorted(" task todo add " in row["input"] for row in todo_rows).count(True), 1, todo_rows)
        self.assertTrue(len(todo_rows) >= 3 and all(row.get("afterMessageID") for row in todo_rows),
                        f"Each todo command is shown in the timeline: {todo_rows}")

        executable = Path(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        self.assert_success(self.call_cli("settings", "set-default-provider", "claude")[0])
        chat_id = self.assert_success(self.call_cli("chat", "open")[0])["id"]
        chat_text = "Say hello in the chat."
        self.assert_success(self.call_cli("conversation", "send", chat_id, "--message", chat_text,
                                          extra_environment=environment)[0])
        self.assertNotIn(todo_tag, self.claude_turn_ending(executable, chat_text)["userText"])

        self.assert_success(self.call_cli("conversation", "context-mode", task_id, "set", "optimized")[0])
        held_text = "Hold for a steer during the todo check."
        queued_text = "Long history turn 1"
        steer_text = "Keep going."
        command = ("conversation", "send", task_id, "--message", held_text)
        sender = self.start_cli(*command, extra_environment=environment)
        try:
            ready = Path(str(executable) + ".steer-ready")
            deadline = time.monotonic() + 30
            while not ready.exists() and sender.poll() is None and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue(ready.exists(), "Claude is waiting for the steer.")
            self.assert_success(self.call_cli("conversation", "queue", task_id, "--message", queued_text,
                                              extra_environment=environment)[0])
            self.assert_success(self.call_cli("task", "todo", "start", task_id, "3")[0])
            steer = self.assert_success(self.call_cli("conversation", "steer", task_id, "--message", steer_text,
                                                      extra_environment=environment)[0])
            self.assertTrue(steer["accepted"])
            self.assertFalse(steer.get("queued", False))
            self.assert_success(self.finish_cli(sender, command)[0])
        finally:
            if sender.poll() is None:
                sender.terminate()
                sender.communicate(timeout=30)

        deadline = time.monotonic() + 60
        while time.monotonic() < deadline and self.assert_success(self.call_cli("conversation", "queue-list", task_id)[0]):
            time.sleep(0.1)
        self.assertEqual(self.assert_success(self.call_cli("conversation", "queue-list", task_id)[0]), [])
        held_input = self.claude_turn_ending(executable, held_text)["userText"]
        queued_input = self.claude_turn_ending(executable, queued_text)["userText"]
        for line in ('#1 [completed] "Read the fixture"', '#2 [cancelled] "Rewrite the parser"', '#3 [pending] "Run the checks"'):
            self.assertIn(line, held_input)
        seed, current = queued_input.split("</playhouse-handoff-context>", 1)
        self.assertIn(held_text, seed)
        self.assertNotIn(todo_tag, seed)
        self.assertIn('#3 [in_progress] "Run the checks"', current)
        history = self.assert_success(self.call_cli("conversation", "history", task_id)[0])
        texts = [message["text"] for message in history["messages"]]
        for message in (held_text, steer_text, "STEERED: " + steer_text, queued_text):
            self.assertIn(message, texts)
        self.assertNotIn(todo_tag, "\n".join(texts))
        self.assert_success(self.call_cli("task", "todo", "unset", task_id, "3")[0])

        # Several per call, numbered after the last; unset, complete by #N and cancel. Unsetting a done
        # todo makes it pending and moves it to the bottom with its number; a pending one stays put.
        added = todos(self.call_cli("task", "todo", "add", task_id, "--title", "  Write the docs  ", "--title", "Ship it")[0])
        self.assertEqual(added[3:], [(4, "Write the docs", "pending"), (5, "Ship it", "pending")])
        unset = todos(self.call_cli("task", "todo", "unset", task_id, "2")[0])
        self.assertEqual([todo[0] for todo in unset], [1, 3, 4, 5, 2])
        self.assertEqual(unset[-1], (2, "Rewrite the parser", "pending"), "An unset todo is pending again, last, with its number.")
        self.assertEqual(todos(self.call_cli("task", "todo", "unset", task_id, "#4")[0]), unset, "Unsetting a pending todo moves nothing.")
        self.assertEqual(todos(self.call_cli("task", "todo", "complete", task_id, "#3")[0])[1], (3, "Run the checks", "completed"))
        self.assertEqual(todos(self.call_cli("task", "todo", "cancel", task_id, "5")[0])[3], (5, "Ship it", "cancelled"))
        self.assertEqual(listed(), [(1, "Read the fixture", "completed"), (3, "Run the checks", "completed"), (4, "Write the docs", "pending"),
                                    (5, "Ship it", "cancelled"), (2, "Rewrite the parser", "pending")])
        # Start marks a todo in progress in place, until it is completed or unset; unsetting an
        # in-progress todo makes it pending in place. Starting a done todo moves it to the bottom.
        started = todos(self.call_cli("task", "todo", "start", task_id, "4")[0])
        self.assertEqual(started[2], (4, "Write the docs", "in_progress"))
        self.assertEqual([todo[0] for todo in started], [1, 3, 4, 5, 2], "Starting a pending todo moves nothing.")
        self.assertEqual(todos(self.call_cli("task", "todo", "start", task_id, "#4")[0]), started, "Starting it again changes nothing.")
        self.assertEqual(todos(self.call_cli("task", "todo", "unset", task_id, "4")[0]),
                         [(1, "Read the fixture", "completed"), (3, "Run the checks", "completed"), (4, "Write the docs", "pending"),
                          (5, "Ship it", "cancelled"), (2, "Rewrite the parser", "pending")], "Unsetting an in-progress todo leaves it in place.")
        self.assertEqual(todos(self.call_cli("task", "todo", "start", task_id, "2")[0])[-1], (2, "Rewrite the parser", "in_progress"))
        self.assertEqual(todos(self.call_cli("task", "todo", "complete", task_id, "2")[0])[-1], (2, "Rewrite the parser", "completed"))
        self.assertEqual(todos(self.call_cli("task", "todo", "start", task_id, "1")[0]),
                         [(3, "Run the checks", "completed"), (4, "Write the docs", "pending"), (5, "Ship it", "cancelled"),
                          (2, "Rewrite the parser", "completed"), (1, "Read the fixture", "in_progress")],
                         "Starting a completed todo moves it to the bottom, in progress, with its number.")
        self.assertEqual(todos(self.call_cli("task", "todo", "start", task_id, "4")[0])[1], (4, "Write the docs", "in_progress"))
        expected = [(3, "Run the checks", "completed"), (4, "Write the docs", "in_progress"), (5, "Ship it", "cancelled"),
                    (2, "Rewrite the parser", "completed"), (1, "Read the fixture", "in_progress")]
        self.assertEqual(listed(), expected)
        self.assertEqual([(todo["id"], todo["title"], todo["status"]) for todo in
                          self.assert_success(self.call_cli("task", "get", task_id)[0])["todos"]], expected)

        # Invalid input changes nothing.
        self.assert_failure(self.call_cli("task", "todo", "add", task_id, "--title", "   ", expected_status=2)[0], "invalid_argument")
        self.assert_failure(self.call_cli("task", "todo", "complete", task_id, "99", expected_status=3)[0], "not_found")
        self.assert_failure(self.call_cli("task", "todo", "unset", task_id, "99", expected_status=3)[0], "not_found")
        self.assert_failure(self.call_cli("task", "todo", "start", task_id, "99", expected_status=3)[0], "not_found")
        self.assert_failure(self.call_cli("task", "todo", "start", task_id, "abc", expected_status=2)[0], "invalid_argument")
        self.call_cli("task", "todo", "start", task_id, expected_status=2)
        renamed = self.call_cli("task", "todo", "reopen", task_id, "1", expected_status=2)[0]
        self.assert_failure(renamed, "invalid_argument")
        self.assertIn("help", renamed["error"]["message"], "The old reopen command is undeclared now.")
        self.assert_failure(self.call_cli("task", "todo", "add", task_id, "--title", "x" * 201, expected_status=2)[0], "invalid_argument")
        def titles(count, prefix):
            return [argument for index in range(count) for argument in ("--title", f"{prefix} {index + 1}")]
        self.assert_failure(self.call_cli("task", "todo", "add", task_id, *titles(21, "Batch"), expected_status=2)[0], "invalid_argument")
        self.assert_failure(self.call_cli("task", "todo", "cancel", task_id, "abc", expected_status=2)[0], "invalid_argument")
        self.assert_failure(self.call_cli("task", "todo", "list", str(uuid.uuid4()), expected_status=3)[0], "not_found")
        self.assert_failure(self.call_cli("task", "todo", "add", str(uuid.uuid4()), "--title", "Lost", expected_status=3)[0], "not_found")
        self.call_cli("task", "todo", "add", task_id, expected_status=2)
        self.assertEqual(listed(), expected, "Rejected todo commands leave the todos as they were.")
        # A task holds at most 50 todos.
        for prefix in ["First", "Second"]:
            self.assert_success(self.call_cli("task", "todo", "add", task_id, *titles(20, prefix))[0])
        self.assertEqual(len(listed()), 45)
        self.assert_failure(self.call_cli("task", "todo", "add", task_id, *titles(6, "Third"), expected_status=2)[0], "invalid_argument")
        expected = listed()
        self.assertEqual((len(expected), expected[-1]), (45, (45, "Second 20", "pending")))

        summary_text = "Long history turn 2"
        self.assert_success(self.call_cli("conversation", "send", task_id, "--message", summary_text,
                                          extra_environment=environment)[0])
        summary_input = self.claude_turn_ending(executable, summary_text)["userText"]
        self.assertIn("Completed: 2. Cancelled: 1.", summary_input)
        self.assertIn('#45 [pending] "Second 20"', summary_input)
        self.assertNotIn('[completed]', summary_input)
        self.assertNotIn('[cancelled]', summary_input)

        # A Done task keeps its todos, which no longer change.
        self.assertEqual(self.assert_success(self.call_cli("task", "move", task_id, "Done")[0])["status"], "Done")
        self.assert_failure(self.call_cli("task", "todo", "add", task_id, "--title", "Too late", expected_status=1)[0], "invalid_transition")
        self.assert_failure(self.call_cli("task", "todo", "complete", task_id, "2", expected_status=1)[0], "invalid_transition")
        self.assert_failure(self.call_cli("task", "todo", "start", task_id, "5", expected_status=1)[0], "invalid_transition")
        self.assertEqual(listed(), expected)
