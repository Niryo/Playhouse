---
name: code-review
description: Inspect git status and unstaged diff including task-related untracked files.
---

Inspect git status and unstaged diff including task-related untracked files. Record scope, fingerprint, cases, timings and evidence. Run scripts/check-test-parity.py. Launch task_verifier, ui_verifier and architecture_reviewer in parallel on the same fingerprint and IDs for read-only static review. Require task and UI approval and architecture approval or documented concern before runtime. Repair and repeat affected reviews. The main agent runs scripts/test-e2e.sh for product behavior changes and focused Tart UI cases. For runner changes check syntax and affected cases. Retry failures after repairs and confirm full runs once. Recheck fingerprints and report results, skips and screenshot applicability.
