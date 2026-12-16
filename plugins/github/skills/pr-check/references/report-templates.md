# Report templates for pr-check

Templates used by [SKILL.md](../SKILL.md).

## Comment Retrieval Verification (step 2.5)

Create a summary table like this before evaluating:

```
## Comment Retrieval Verification

### Inline Comments Retrieved:
- Total count: X comments
- Reviewers: [list all reviewer names including bots]
- Breakdown by reviewer:
  - Copilot: X comments
  - user1: X comments
  - etc.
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
  - Automated notices and linkbacks: X
  - Conversation: X
- Edited (updated_at != created_at): [author with created / updated / none]

Check that total retrieved = evaluated + not evaluated (a difference means a comment was left unclassified).

### Findings Listed in Summaries:
- Total: X (duplicates of inline comments: X, only in a summary: X)
- Breakdown by summary:
  - reviewer-bot (review, submitted_at): X [list headings] / count stated by the summary: N ✅/❌ matches
  - other-bot[bot] (general comment): X [list headings] / count stated by the summary: none
  - etc.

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
- [ ] Classified general comments as review feedback or not evaluated, with counts and reasons for the excluded ones
- [ ] Counted the findings listed in summaries one by one and compared them with any count the summary states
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
