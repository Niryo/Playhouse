---
name: review-playhouse-pr
description: "Review a Niryo/Playhouse pull request from its GitHub link. Explain the change from the code, run Playhouse verifiers and the CLI suite and relevant UI cases, and capture a showcase screenshot for visible changes."
---

# Review a Playhouse pull request

For a pull request in `Niryo/Playhouse`, read the code changes and explain in plain language what users could do before and what changes for them. Base the explanation on the diff and ignore the PR description.

Run the regular verifier agents and the CLI suite. Run only the UI cases relevant to the change. Include showcase screenshots for visible changes.

Fix verifier findings and failing tests, then commit and push the fixes on the original pr, don't create a separate pr.
