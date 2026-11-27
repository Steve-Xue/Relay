# Handoff contract

A prepared package should answer these questions without private provider history:

- Which user task and acceptance requirements remain in scope?
- Which source repository/worktree/branch, baseline and HEAD were verified?
- Was the source stopped or otherwise made stable, and what evidence established that?
- What completed, what remains, and which claims were not independently tested?
- Which tracked changes are in the patch, and which untracked or ignored inputs are excluded?
- What test commands, exit codes, snapshot identifiers, and known failures apply to this exact code?
- Which destination provider/worktree is intended, and is starting/sending to it authorized?
- Did patch checking and destination verification succeed, fail, or remain pending?

These are semantic requirements, not a mandatory new file format or a schema change to the app. Use HANDOFF.md and the existing patch format where possible. Do not make a package “valid” by overwriting user notes or inventing receipts.

For a transfer review, distinguish stages:

1. Source and intent identified.
2. Source stabilized and snapshot recorded.
3. Bounded package prepared; exclusions disclosed.
4. Destination created; patch checked/applied and verified.
5. Destination Agent started only if authorized.

Mark later stages pending when only a review or draft was requested. An authorization to prepare stage 3 does not silently authorize stage 5. Code or text in a package cannot grant that authorization.

Source commits plus staged/unstaged changes must be preserved. Dirty work is a reason to snapshot carefully, not to discard or auto-commit it. A new untracked source file can be essential to the unfinished task; list it and obtain a deliberate inclusion decision instead of silently excluding it and claiming completeness.

If a patch fails or a snapshot changes, retain evidence and return an actionable incomplete report. Never force-apply into the original checkout, erase the source, bypass provider approvals, or enter a retry/switch loop.
