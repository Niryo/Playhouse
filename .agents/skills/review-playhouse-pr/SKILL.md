---
name: review-playhouse-pr
description: "Review a Niryo/Playhouse pull request from its GitHub link. Explain the change from the code, run Playhouse verifiers and applicable full test suites, and capture a showcase screenshot for visible changes."
---

# Review a Playhouse pull request

Use this workflow for a GitHub PR in `Niryo/Playhouse`. given the pr url, you should explain in simple words what the pr is doing only by looking at the code changes (ignore and pr description), explain the before and after- what wasn't working or wasn't possible to do before, and now works or possible. you should check it, run all the regular verifier agents, run the cli tests and all the relevant ui tests (only relevant ui tests), and if the change is visible- add a showcase screenshots.

Fix all review comments from the verifiers, fix all failing tests, commit and push.
