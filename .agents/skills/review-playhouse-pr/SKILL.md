---
name: review-playhouse-pr
description: "Review a Niryo/Playhouse pull request from its GitHub link. Explain the change from the code, run Playhouse verifiers and applicable full test suites, and capture a showcase screenshot for visible changes."
---

# Review a Playhouse pull request

Use this workflow for a GitHub PR in `Niryo/Playhouse`. Take the PR URL, resolve its number, and pin both the base and head commit SHAs. Explain the change in everyday language from the patch, surrounding source, and tests. Ignore the PR description completely. Fetch only needed metadata, such as with `gh pr view <url> --json number,baseRefOid,headRefOid,url`, and use `gh pr diff <url>` or a local diff of the pinned commits. Leave PR titles, descriptions, comments, and commit prose out of the behavioral analysis. Recheck the head SHA when the review finishes and label results with the revision tested.

## Review the code

- Review the full PR delta against its merge base and trace changed behavior through callers, data flow, persistence, and tests. Include renamed, deleted, and generated files where they affect behavior. Explain what users will see, who is affected, and which workflow changes. Mark inferences where the code leaves intent unclear.
- Read the trusted base revision's `AGENTS.md` and `.agents/skills/code-review/SKILL.md`. Apply relevant repository rules and compare any rule changes in the PR as review material. The unit of review is the entire PR, including committed changes. Use the Swift navigation workflow for Swift.
- For source changes, run the Playhouse static reviewers in parallel as defined by the repo. Give `task_verifier`, `ui_verifier`, and `architecture_reviewer` the same pinned diff, code-derived scope, paired case IDs, and relevant rules. Ask for independent findings and the applicable phase decision. Reviewers stay read-only and only the coordinator runs runtime checks. Keep the repo's static approval criteria and report any gate that blocks runtime.
- Check for concrete regressions across entry points, including manager and bridge consistency, CLI/UI expectation parity, errors, restart and persistence, responsiveness, and provider parity where relevant. Report actionable findings with severity, triggering conditions, impact, and PR-head file and line references. Review existing behavior only as needed to verify the delta.

## Run verification

- Use an isolated checkout or snapshot verified to match the pinned PR head. Never switch or modify the user's working checkout. Follow session rules for Git writes, including obtaining explicit permission if an exact checkout requires a Git write. Use a source archive or an existing matching checkout where workable. Inspect executable changes and dependencies before running PR code. Use a test environment without personal credentials or production state when trust is uncertain. Keep source and test evidence separate from the user's worktree.
- Run all applicable repository verifiers and full test suites. Use `AGENTS.md`, CI, `electron/parity/README.md`, and `scripts/run-every-suite.py --list` to enumerate the checks available at the pinned revision. Keep a checklist with the command, exact case counts where the runner exposes them, pass/fail, and every skipped, blocked, or inapplicable gate. Check GitHub's checks for context and record their provenance separately from runs you execute.
- Use `scripts/check-test-parity.py`, `scripts/check-module-boundaries.py`, and `scripts/check-atom-composites.py` when the repository rules apply. For the native full pass, run `scripts/test-e2e.sh` and `scripts/test-ui-tart.sh` without case filters after the static gate. List and run them independently so a failure in one does not silently suppress an independent run. Verify the inner case results and counts.
- For applicable Electron, shared bridge, or parity changes, use the Electron package's type check and wire tests, the full Electron Playwright suite via `scripts/test-ui-tart.sh --electron`, the appropriate atom/screen comparisons, and the relevant `scripts/check-electron-parity.py` validation. Consult the current CI command for ledger and completeness flags. Use an isolated output path for any generated ledger. Use registered additional suites as applicable and respect the repository's Linux pause and live provider opt-in. Classify documentation-only changes under the repository's verification rules.
- Let long-running checks finish, queue shared Tart runs, and follow the repository's coordination rules. For a failure, preserve its logs and cite the failing case. Fix recoverable test-environment problems and rerun genuine setup or infrastructure failures. A review finding calls for reporting, and code changes or external posting require a separate request. Keep going with independent checks.

## Showcase visible changes

Use the repo's paired UI case for the changed state. Capture the actual PR-head app in Tart. For native captures export test attachments with `xcrun xcresulttool export attachments --path <bundle> --output-path <directory>`. For Electron use the Tart run's Playwright screenshot artifacts. If the full suite lacks the right frame, run the relevant focused case and capture the actual state through the supported UI workflow. Inspect each image before sharing. Show the complete app window with readable context and omit the desktop, credentials, and private data. Publish through the current conversation's image presentation command when available, or link to the exported image. Give a concrete reason if a visible change cannot be captured.

## Report

Lead with what the PR does in simple words. Then give findings ordered by severity, the review verdict, the pinned SHA, the verifier and suite results, and the screenshot when available. Say explicitly when no actionable findings were observed. Reserve approval for satisfied static and runtime gates. Mark incomplete verification when any required evidence is missing.
