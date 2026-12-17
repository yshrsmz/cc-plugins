# Report templates for pr-check

Templates used by [SKILL.md](../SKILL.md).

## Comment Retrieval Verification (step 2.5)

Create a summary table like this before evaluating:

```
## Comment Retrieval Verification

### PR State:
- State: open / merged / closed (merged or closed: evaluate and report only, see step 1)
- Head: [sha]

### CI on the Head:
- Checks: X (fail: X, cancel: X, pending: X, skipping: X, pass: X) / no checks
- Failed checks:
  - [name] ([url]): defect in the change → evaluated / transient or infrastructure ([cause from the log]) → not evaluated / log unreachable
- Pending: [names / none]

### Inline Comments Retrieved:
- Total count: X comments (threads: X, of which resolved: X and outdated: X; replies: X)
- Replies raising a new finding: X [list / none]
- Reviewers: [list all reviewer names including bots, one per `reviewer`]
- Breakdown by reviewer (from `participants`; name the logins when there are several):
  - copilot-pull-request-reviewer[bot] (logins: Copilot, copilot-pull-request-reviewer[bot]): X comments
  - user1: X comments
  - etc.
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
  - Automated notices and linkbacks: X
  - Conversation: X
- Edited (updated_at != created_at): [author with created / updated / none]

Check that total retrieved = evaluated + not evaluated (a difference means a comment was left unclassified).

### Findings Listed in Summaries:
- Total: X (duplicates of inline comments: X, only in a summary: X, of which filled in from earlier summaries: X)
- Breakdown by summary:
  - reviewer-bot (review, submitted_at): X [list headings] / count stated by the summary: N ✅/❌ matches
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

### Bot Response Status:
- PR HEAD SHA: [sha]
- Commit reviewed by the bot: [review commit_id / sha from the summary / neither]
- Commit match: ✅ match (responded) / ❌ no match (not yet responded) / N/A (unknown)
- Latest re-review request: [time / none]
- updated_at of the bot's summary: [time]
- Verdict: ✅ responded / ⏳ not yet responded / ❓ undecidable (ask the user) / N/A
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
- [ ] Listed all reviewers (humans AND bots)
- [ ] Checked `updated_at` on each comment to spot in-place re-reviews
- [ ] Cross-checked claimed vs actual comment counts
- [ ] Ready to proceed to evaluation

Move on to evaluation once every checkbox is marked.
```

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
