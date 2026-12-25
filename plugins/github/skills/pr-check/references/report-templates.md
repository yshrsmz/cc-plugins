# Report templates for pr-check

Templates used by [SKILL.md](../SKILL.md).

## Comment Retrieval Verification (step 2.5)

Create a summary table like this before evaluating:

```
## Comment Retrieval Verification

### PR State:
- State: open / merged / closed (merged or closed: evaluate and report only, see step 2)
- Head: [sha]

### CI on the Head:
- Checks: X (fail: X, cancel: X, pending: X, skipping: X, pass: X) / no checks
- Failed checks:
  - [name] ([url]): defect in the change → evaluated / transient or infrastructure ([cause from the log]) → not evaluated / log unreachable
- Pending: [names / none]

### Inline Comments Retrieved:
- Total count: X comments (threads: X, of which resolved: X and outdated: X; replies: X)
- Replies raising a new finding: X [list / none]
- Threads split into several findings: [thread and its points (a), (b) / none] (extra findings: X)
- Reviewers (wrote review feedback, see step 2.5): [list all reviewer names including bots, one per `reviewer`]
- Breakdown by reviewer (the reviewers above only, with their counts from `participants`; name the logins when there are several):
  - copilot-pull-request-reviewer[bot] (logins: Copilot, copilot-pull-request-reviewer[bot]): X comments
  - user1: X comments
  - etc.
- Other participants (no review feedback): [name (logins) - PR author / fixes the PR / trigger commands only / notices only - X comments / none]
- Logins merged by hand (not by the script): [logins and why / none]
- Edited (updated_at != created_at): [author and updated time / none]

### Review Summaries Retrieved (pulls/{N}/reviews):
- Total count: X reviews
- Reviewers: [list all]

### General Comments Retrieved (issues/{N}/comments):
- Total retrieved: X comments
- Authors: [list all, bots included]
- **Evaluated as review feedback: X** [author and comment / none]
- **Not evaluated: X** (with reasons)
  - Bot trigger commands: X
  - Bot trigger commands with a policy: X (the policies are listed below)
  - Outcome reports: X [author and comment URL; checked in step 3]
  - Automated notices and linkbacks: X
  - Conversation: X
- Edited (updated_at != created_at): [author with created / updated / none]

Check that total retrieved = evaluated + not evaluated (a difference means a comment was left unclassified).

### Findings Listed in Summaries:
- Total: X (duplicates of inline comments: X, only in a summary: X, of which filled in from earlier summaries: X)
- Breakdown by summary:
  - reviewer-bot (review, submitted_at): X [list headings] / count stated by the summary: N ✅/❌ matches / duplicates matched by: [`inline_root_ids` / `#discussion_r` links / reviewer, commit, and text]
  - other-bot[bot] (general comment): X [list headings] / count stated by the summary: none
  - etc.
- Omitted by the latest summary as already posted: N stated
  - Filled in from: [earlier review id or comment URL] - [headings] (matched on: [title / file / severity])
  - Found as inline comments: X
  - Omitted, not identified: X
  - Never posted by the bot (not counted): X

### Policies From Trigger Comments:
- [comment URL]: [policy, one line each] / none

### Cross-check with review summaries:
- Review summary claimed: "X comments" ✅/❌ Matches actual count
- All reviewers accounted for: ✅/❌

### Approvals and Change Requests (`review_states`):
- [reviewer] - APPROVED / CHANGES_REQUESTED / DISMISSED - ✅ on the head / on an earlier head ([commit_id], commits the PR added after it: X / not in the head's history) / none

### Bot Response Status:
- PR HEAD SHA: [sha]
- Commit reviewed by the bot: [review commit_id / sha from the summary / neither]
- Commit match: ✅ match (responded) / ❌ no match (not yet responded) / N/A (unknown)
- Latest re-review request: [time / none]
- updated_at of the bot's summary: [time]
- Verdict (open PR): ✅ responded / ⏳ not yet responded / ❓ undecidable (ask the user) / N/A
- Verdict (merged or closed PR): ✅ reviewed the final head / ➖ final head not reviewed (last reviewed: [sha], commits the PR added after it: X / not in the head's history) / ❓ undecidable (reported, not asked) / N/A
- Based on: [review commit_id / summary SHA / updated_at plus summary content]

### Verification Status:
- [ ] Retrieved all inline comments
- [ ] Retrieved all review summaries (`pulls/{N}/reviews`)
- [ ] Retrieved all general comments (`issues/{N}/comments`) - bot review summaries land here
- [ ] Checked the PR state and read the log of every failed check (a log that could not be reached counts when the report names the check and says the log was unreachable)
- [ ] Classified general comments as review feedback or not evaluated, with counts and reasons for the excluded ones
- [ ] Counted the findings listed in summaries one by one and compared them with any count the summary states
- [ ] Filled in the findings the latest summary omitted, from the same reviewer's earlier summaries (a remainder that could not be identified counts when it is recorded as "omitted, not identified" with its count)
- [ ] Counted and verified comment counts
- [ ] Listed every participant (humans AND bots) as a reviewer or another participant
- [ ] Checked on which head each approval and change request was given
- [ ] Checked `updated_at` on each comment to spot in-place re-reviews
- [ ] Cross-checked claimed vs actual comment counts
- [ ] Ready to proceed to evaluation

Move on to evaluation once every checkbox is marked.
```

## Count summary (step 3)

Present this with the analysis, before the question that confirms the decisions:

```
## Count Summary

Evaluated X findings: Y critical, Z issues, W suggestions, U unlabeled, C CI failures

- Inline threads: X (resolved: X, outdated: X; extra findings from split threads: X)
- Replies raising a new finding: X
- Findings only in a summary or a general comment: X (filled in from earlier summaries: X)
- CI failures evaluated as findings: X
- Not counted: duplicates of inline comments: X, omitted and not identified: X, never posted: X

Decisions: FIX NOW X, ALREADY ADDRESSED X (reported earlier: X), DEFER X (without an Issue: X), SKIP X
Mixed decisions: [finding - its parts and their decisions / none]
```

The first two lines and the decisions each add up to X. "Reported earlier" counts decisions carried over from a reply or an outcome report.

## Final report (step 8)

```
## PR Check Report

- PR: [url] (open / merged / closed), head [sha]
- Count summary: [the "Evaluated X findings" line and the decisions line from step 3]

### Fixed
- [finding] - [commit sha] - [thread URL / summary it came from]

### Already Addressed
- [finding] - [fix commit / path:line at the head] - [reported earlier: comment URL (for a thread reply, `<PR url>#discussion_r<comment_id>`) / none]

### Skipped
- [finding] - [reason] (policy: [comment URL] / none)

### Deferred
- [finding] - [Issue or task URL]

### Deferred Without an Issue
- [finding] - [thread URL, left unresolved / no thread] - [why it was deferred] - [why no Issue was created] / none

### Mixed Decisions
- [finding] - [each part and its decision] / none

### Reported Commits Not in the Head
- [reply or comment URL] - [reported sha] - [cited instead: commit / path:line] - [reported again in step 7 (open PR only)] / none

### CI
- Not evaluated (transient or infrastructure): [name] ([url]) - [cause from the log] - rerun proposed / none
- Pending: [names / none]

### Approvals and Change Requests
- [reviewer] - [APPROVED / CHANGES_REQUESTED / DISMISSED] - [on the head / on an earlier head: sha, commits after it: X] - [re-review proposed (open PR only) / -] / none

### Counting and Policies
- Filled in from earlier summaries: [stated count, summaries read, matched on] / none
- Policies followed: [comment URL - policy (one line per policy in the comment) - the findings it settled or shaped] / none
- Policies not applied: [comment URL - policy - why: names no finding evaluated in this run / the finding is gone at the head / already addressed at the head / overridden by a newer policy] / none
- Already resolved, not replied to (open PR only): [finding - decision] / none

### Merged or Closed PR Only
- Nothing was changed or posted.
- Review bots on the final head: [bot - ✅ / ➖ (last reviewed sha, commits the PR added after it) / ❓]
- Base branch: [base_ref] at [sha read] / not checked (closed without merging, and no finding needed it)
- Merge commit on the base branch: [merge_commit_sha] / replaced by [sha] (the base branch was rewritten; matched on: patch id / subject and author date) / not found / not merged
- Proposals for an Issue or a new PR:
  - [finding] - [path:line on the base branch] - [why it still holds] - [the change you would make]
- Fixed on the base branch after the merge: [finding - commit] / none
- Not applicable to the base branch (closed without merging): [finding] / none
```

Leave out the "Merged or Closed PR Only" section for an open PR. Write "none" for an empty section rather than dropping it.

## Preventive Update Proposals (step 3.5)

Present a table of all proposed entries:

```
## Preventive Update Proposals

| # | Review comment summary | Where to record | What to record | Rationale |
|---|---|---|---|---|
| 1 | Global `TooManyFunctions` bump instead of local suppress | `.claude/rules/detekt.md` (globs `detekt-config.yml`, `**/*ViewModel.kt`) | "Suppress TooManyFunctions locally on ViewModels; don't bump the global threshold" | Prevents future contributors from re-bumping the global config |
```

If no comments meet all three heuristics, report:

```
## Preventive Update Proposals

No preventive updates identified.
```
