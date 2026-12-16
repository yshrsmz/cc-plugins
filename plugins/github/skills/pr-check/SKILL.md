---
name: pr-check
description: >-
  Retrieve and classify every review comment on a PR (inline comments, review summaries, and the summaries bots post as general comments) plus its CI status, evaluate each finding independently, commit and push the fixes one by one, then reply to and resolve the review threads. Takes a PR number as the argument.
argument-hint: "[PR number]"
disable-model-invocation: true
---

Before executing, read the [Claude Code / Codex runtime instructions](../../references/runtime.md).

# PR Check

Check a PR's review comments and CI status, fix what should be fixed, and report back on every finding.

## 1. Identify the PR

If you don't understand which PR you should look into, ask user first.

## 2. Get review comments

Run all of these commands and show their raw output before evaluating anything. Reviews are stored in three separate places, and a comment you never retrieved cannot show up later in the evaluation, so skipping one silently drops findings.

| Kind | API | What it holds |
| --- | --- | --- |
| Inline comments | `pulls/{N}/comments` | Findings on specific lines |
| Review summaries | `pulls/{N}/reviews` | The body of an Approve / Request changes / Comment review |
| General comments (issue comments) | `issues/{N}/comments` | Where many review bots post their summary |

Aggregations that sort, group, count, or deduplicate (`sort_by` / `group_by` / `length` / `unique`) must see every page at once, so pipe `--paginate --slurp` into `jq 'add | ...'`. `--paginate --jq` runs jq once per page, so on a PR with more than 30 comments the order and counts are split per page. Commands that only print one line per item can keep `--paginate --jq`.

### To get active inline code review comments (excluding minimized):

```bash
gh api repos/{owner}/{repo}/pulls/{PR_NUMBER}/comments --paginate --slurp | jq -r 'add
  | [.[] | select(.performed_via_github_app == null or (.performed_via_github_app.name == "GitHub Actions" | not)) | select(has("minimized_reason") | not)]
  | sort_by(.created_at) | reverse
  | .[]
  | "Created: \(.created_at)\nUpdated: \(.updated_at)\nFile: \(.path)\nLine: \(.line // .original_line)\nAuthor: \(.user.login)\nCommentID: \(.id)\nInReplyTo: \(.in_reply_to_id // "-")\nComment: \(.body)\n---"
'
```

### To get active review summaries (excluding minimized):

```bash
gh api repos/{owner}/{repo}/pulls/{PR_NUMBER}/reviews --paginate --slurp | jq -r 'add
  | [.[] | select((.body // "") != "")]
  | group_by(.user.login)
  | map(sort_by(.submitted_at) | reverse | .[0])
  | sort_by(.submitted_at) | reverse
  | .[]
  | "Submitted: \(.submitted_at)\nReviewer: \(.user.login)\nState: \(.state)\nBody: \(.body)\n---"
'
```

### To get general PR comments (issue comments):

```bash
gh api repos/{owner}/{repo}/issues/{PR_NUMBER}/comments --paginate --slurp | jq -r 'add
  | [.[] | select((.body // "") != "")]
  | sort_by(.created_at) | reverse
  | .[]
  | "Created: \(.created_at)\nUpdated: \(.updated_at)\nAuthor: \(.user.login)\nComment: \(.body)\n---"
'
```

Many review bots (Greptile, for example) post their review summary as an issue comment, not as a review. Zero results from `pulls/{N}/reviews` therefore does not mean there is no review summary; do not report "no review summary" until this command also returns nothing.

`gh pr view [PR_NUMBER] --comments` is fine as a human-readable overview, but it does not replace these three commands; the counts in step 2.5 come from the API output.

#### Classify issue comments before evaluating them

Issue comments mix review feedback with a lot of unrelated traffic. Retrieve all of them, but only the ones classified as review feedback are evaluated in step 3. Evaluating every issue comment reports unrelated text as findings and throws off both the count and the decisions.

| Class | What belongs here | In step 3 |
| --- | --- | --- |
| **Review feedback** | Review bot summaries, review-style findings or questions from humans | ✅ Evaluate |
| Bot trigger commands | `@<bot> review`, slash commands that start an agent or a review | ❌ Not evaluated, but its timestamp is the latest re-review request |
| Automated notices and linkbacks | Issue tracker links, CI / deploy notices, dependency bot announcements | ❌ Not evaluated |
| Conversation | Progress updates, merge discussion, chat | ❌ Not evaluated, unless it contains a request |

When in doubt, evaluate it; looking at one comment too many is cheaper than dropping a finding. Record the count and the reason for every excluded comment in the step 2.5 report instead of dropping them silently.

### Important filtering rules:

1. **Minimized comments are automatically filtered out** - these are hidden/outdated
2. **Only the LATEST review from each reviewer is shown** - older reviews are ignored
3. **Focus on inline comments for specific actionable issues**
4. **Evaluate the findings listed in a summary the same way as inline comments** - this covers review bodies and the summaries bots post as issue comments. Do not treat a summary as one overall remark; each finding listed in it is evaluated on its own (counted in step 2.5)
5. **Comments sorted by newest first** - most recent feedback takes priority
6. **Decide whether a bot has re-reviewed by commit SHA first** - `updated_at` is only supporting evidence; see below

### Has the bot re-reviewed? Do not decide by `created_at` alone

Many review bots do not post a new comment when they have nothing new to say; they edit their existing summary in place. Only `updated_at` changes, and the comment count stays the same. So never report "no response yet" just because no new comment appeared. Equally, do not conclude "responded" just because `updated_at` moved. Decide in this order.

#### Check 1 (preferred): match the reviewed commit SHA against the PR HEAD

This is the only reliable check. Many bots write the commit they reviewed into the summary (Greptile writes `Last reviewed commit: <sha>`). If it matches the PR HEAD, the bot has reviewed the latest code.

```bash
head=$(gh pr view {PR_NUMBER} --json headRefOid --jq '.headRefOid')

# Extract the reviewed commit from each of the bot's summaries (Greptile shown here;
# replace the login and the label with the ones the bot actually uses)
shas=$(gh api repos/{owner}/{repo}/issues/{PR_NUMBER}/comments --paginate --slurp | jq -r 'add
  | [.[] | select(.user.login == "greptile-apps[bot]")
         | select(.body | test("Last reviewed commit"))]
  | sort_by(.updated_at) | reverse
  | .[] | .body
  | capture("Last reviewed commit:.*?commit/(?<sha>[0-9a-f]{7,40})").sha
')

# Responded if ANY summary points at HEAD, so the order of summaries does not matter.
# Compare by prefix, because bots may write a short SHA.
# The empty-string guard matters: an empty $sha would make the pattern `*` and match everything.
matched=no
while IFS= read -r sha; do
  [ -n "$sha" ] || continue
  case "$head" in "$sha"*) matched=yes; break ;; esac
done <<EOF
$shas
EOF

if [ -z "$shas" ]; then
  echo "No labelled summary -> go to check 2"
elif [ "$matched" = yes ]; then
  echo "Match (responded)"
else
  echo "No match (not yet responded) head=$head latest reviewed=$(printf '%s\n' "$shas" | head -1)"
fi
```

- A summary points at HEAD → ✅ responded
- No summary points at HEAD (still an older commit) → ⏳ not yet responded (waiting for the re-review after the push)
- The bot has no labelled summary at all → go to check 2

When extracting:

- Anchor the match on the bot's label. A summary often contains other commit URLs (links to related PRs or earlier fixes); picking one by position (`head -1` / `tail -1` on the whole body) takes an unrelated SHA and gets the answer wrong in either direction.
- Extract per comment in jq, then check whether any extracted SHA matches HEAD. A PR can carry several labelled summaries (new posts mixed with in-place edits); concatenating the bodies first and picking one line selects the oldest or an unrelated SHA.
- Labels differ per bot. If you cannot identify the label the bot uses, skip check 1 and go to check 2 rather than guessing.
- Use the lazy `.*?` in the jq regex. `[^)]*?` fails on commit titles that contain parentheses, such as `fix(github): ...`.

When comparing:

- `headRefOid` is the bare SHA. Make sure the extracted value has no leftover prefix such as `/commit/`, or the same commit will not match.
- Do not compare for equality; compare by prefix (`case` as above, or `[[ "$head" == "$reviewed"* ]]`), because bots may write a 7–12 character SHA.
- An empty extraction means "no label or commit in the summary", not "no match". Go to check 2.

#### Check 2 (supporting): compare `updated_at` with the latest request

- `updated_at` != `created_at` means the comment was edited.
- Compare against the latest re-review request (for example the latest `@<bot> review` comment). Comparing against an older request reports a response that never happened.
- An `updated_at` a few seconds after `created_at` is the bot formatting its own post, not a re-review (for example `created=06:04:42, updated=06:04:43`).
- `updated_at` also changes for reasons other than a re-review (edits by other users, internal formatting, unrelated events), so an `updated_at` after the request only means "probably responded".
- Also check whether the summary text reflects the latest changes (the files and findings it mentions agree with the current diff).
- If check 1 is unavailable and the text does not settle it either, do not report "responded"; ask the user with the question tool.

Reviews from `pulls/{N}/reviews` have no `updated_at`, only `submitted_at`. Detect in-place edits on issue comments and inline comments.

### Check for existing replies (avoid duplicate replies)

`in_reply_to_id` tells which inline comments are replies in a thread. A comment whose `InReplyTo` in the inline output above is not `-` is a reply to an existing comment. Before step 7, check which threads already have a reply that reports the outcome of this evaluation (the same decision, with its fix commit, reason, or tracking URL), so you do not report the same outcome twice. Any other reply, such as a reviewer's follow-up question or an earlier acknowledgment, does not count; those threads still get the outcome reply:

```bash
gh api repos/{owner}/{repo}/pulls/{PR_NUMBER}/comments --paginate --jq '
  .[] | "id=\(.id) author=\(.user.login) in_reply_to=\(.in_reply_to_id // "-")"
'
```

### What gets filtered out:

- ✅ Comments with `minimized_reason` field (hidden by GitHub)
- ✅ Old reviews superseded by newer ones from same reviewer
- ✅ Bot comments from GitHub Actions (unless relevant)
- ✅ Empty review bodies

## 2.5. Verify completeness

Before evaluating, complete this checklist and report the results. The counts here are what step 3 is checked against:

### Verification Checklist:

Run these verification commands and report the counts:

```bash
# Count inline comments (non-minimized)
gh api repos/{owner}/{repo}/pulls/{PR_NUMBER}/comments --paginate --slurp | jq 'add | [.[] | select(has("minimized_reason") | not)] | length'

# List all reviewers who left inline comments
gh api repos/{owner}/{repo}/pulls/{PR_NUMBER}/comments --paginate --slurp | jq 'add | [.[] | select(has("minimized_reason") | not) | .user.login] | unique'

# Count review summaries
gh api repos/{owner}/{repo}/pulls/{PR_NUMBER}/reviews --paginate --slurp | jq 'add | [.[] | select((.body // "") != "")] | group_by(.user.login) | length'

# List all reviewers who left review summaries
gh api repos/{owner}/{repo}/pulls/{PR_NUMBER}/reviews --paginate --slurp | jq 'add | [.[] | select((.body // "") != "") | .user.login] | unique'

# Count general comments (issue comments) - bot review summaries land here
gh api repos/{owner}/{repo}/issues/{PR_NUMBER}/comments --paginate --slurp | jq 'add | [.[] | select((.body // "") != "")] | length'

# List all authors of general comments, bots included
gh api repos/{owner}/{repo}/issues/{PR_NUMBER}/comments --paginate --slurp | jq 'add | [.[] | select((.body // "") != "") | .user.login] | unique'

# Edit status of general comments - edited=yes may be an in-place re-review
gh api repos/{owner}/{repo}/issues/{PR_NUMBER}/comments --paginate --jq '
  .[] | "\(.user.login) created=\(.created_at) updated=\(.updated_at) edited=\(if .updated_at != .created_at then "yes" else "no" end)"
'

# Edit and reply status of inline comments
gh api repos/{owner}/{repo}/pulls/{PR_NUMBER}/comments --paginate --jq '
  .[] | "\(.user.login) created=\(.created_at) updated=\(.updated_at) edited=\(if .updated_at != .created_at then "yes" else "no" end) in_reply_to=\(.in_reply_to_id // "-")"
'
```

### Count the findings listed in summaries

Read every review summary and every issue comment classified as review feedback, whether a bot or a human wrote it, and count the individual findings listed in them; one heading or one bullet is one finding. Some findings never become inline comments and appear only in a summary (some review bots list their low-severity findings only in the summary, and Greptile and others list findings there too). A summary that only gives an overview or describes the change counts as 0.

- When the same finding also exists as an inline comment, evaluate it through the inline comment and record it as "duplicate of an inline comment" in the summary breakdown instead of dropping it silently.
- When a summary states its own count (for example "Low-severity findings (3)"), compare it with your count. If they differ, reread the summary for a finding you missed.

### Report format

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
- Commit reviewed by the bot: [sha / not stated in the summary]
- SHA match: ✅ match (responded) / ❌ no match (not yet responded) / N/A (not stated)
- Latest re-review request: [time / none]
- updated_at of the bot's summary: [time]
- Verdict: ✅ responded / ⏳ not yet responded / ❓ undecidable (ask the user) / N/A
- Based on: [SHA match / updated_at plus summary content]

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

## 3. Evaluate and prioritize issues

Evaluate every review comment counted in step 2.5 yourself, whatever priority the reviewer gave it. The number of findings you evaluate must match step 2.5; a mismatch means one was dropped:

- Inline comments and review summaries: every one verified in step 2.5 (11 inline comments verified means 11 evaluated).
- General comments: the number classified as review feedback. Do not evaluate bot trigger commands or automated notices, and make sure the excluded count and reasons are in the report.
- Findings listed in summaries: the number of findings that exist only in a summary. Evaluating a summary as a single item does not make the counts match.

**IMPORTANT**: The category (🔴 critical, ⚠️ issue, 💡 suggestion) is just a label from the reviewer. Your decision must be based ONLY on:
- Actual impact on code quality
- Actual cost to implement
- Actual alignment with project standards
- Whether the failure scenario described can actually happen

A "suggestion" with high impact and low cost should be fixed. An "issue" that's actually a false positive should be skipped. **Never defer something simply because it's labeled as a "suggestion".**

**DEFERRAL RULE**: Deferring means leaving a valid finding unfixed in this PR (fix later, out of scope for this PR). You can ONLY defer a finding when its follow-up is **tracked somewhere the reviewer can see**. Before deciding to defer:
1. Check the project's task tracking (e.g. `.spec-workflow/specs/*/tasks.md`, `openspec/changes/*/tasks.md`, or open issues) for a pending task that would address the finding
2. If a future task or an open issue exists, cite it: the issue URL, or the task number with a link to the task file
3. If NO future task exists and the finding still should not be fixed in this PR, propose creating an Issue for it. Creating the Issue is visible to others, so it is part of the confirmation at the end of this step; create it only after the user approves, before replying in step 7
4. If an Issue cannot be created (no permission, the repository has issues disabled) or whether to create one needs a judgment call, do not defer silently: keep the finding in the list of deferred findings without an Issue, and report it in step 8
5. Otherwise, either **FIX NOW** or **SKIP** (with justification). "Nice-to-have" items without future tasks should be implemented if cost is low

Never end with only "will fix in a separate PR"; every deferral has either a URL to follow or an entry in the final report.

### For EACH review comment, analyze and report:

1. **What the issue is**: Clearly describe the problem or suggestion
2. **Reviewer's category**: What label was assigned (✅ well done, ⚠️ issue, 💡 suggestion, 🔴 critical)
3. **Your independent assessment** (this determines your decision, NOT the category):
  - Code quality impact (readability, maintainability, correctness)
  - Alignment with project patterns and standards (CLAUDE.md, AGENTS.md)
  - Cost vs benefit (effort required vs value gained)
  - Risk of regression or breaking changes
  - Whether the failure scenario can actually happen. For findings from humans and bots alike, separate the facts from the conclusion:
    - Check the facts ("this input passes this check") against the code or a primary source
    - Judge the conclusion ("so the token leaks") by where the value at issue comes from, and whether any untrusted party among those who can set it (end users, external services, whoever changes the configuration, the PR author, model output) can reach it
    - If the facts are right but the scenario cannot happen, the decision is SKIP, and the reason goes into the reply in step 7
4. **Future task check** (required for deferral): Is there a pending task or open issue that addresses this? If not, should an Issue be created?
5. **Your decision**: Fix now / Defer to Task X or Issue #N / Defer with a new Issue / Skip entirely
6. **Reasoning**: Explain WHY based on the assessment above (never cite the category as a reason)

### Example analysis format:

```
## Review Comment #1: Missing test coverage for error states
- **Category**: 🔴 Critical
- **Impact**: High - ensures error handling works correctly
- **Cost**: Medium - need to add 2-3 test cases
- **Alignment**: Follows the project's testing rules
- **Future task**: No
- **Decision**: ✅ FIX NOW
- **Reasoning**: High impact on correctness, aligns with project standards, reasonable effort

## Review Comment #2: Extract a long function into smaller ones
- **Category**: 💡 Suggestion
- **Impact**: Medium - improves readability and reusability
- **Cost**: Low - straightforward refactoring
- **Alignment**: Matches the project's style rules
- **Future task**: No
- **Decision**: ✅ FIX NOW
- **Reasoning**: Good impact/cost ratio, aligns with project patterns, low cost = do it now

## Review Comment #3: Wire up the missing implementation of an interface
- **Category**: 🔴 Critical
- **Impact**: High - required at runtime
- **Cost**: Low - stub implementation needed
- **Alignment**: Required for runtime
- **Future task**: Yes - task 4.2 "Implement the interface" in the change's tasks.md
- **Decision**: ⏭️ DEFER to task 4.2
- **Reasoning**: Explicitly planned in task 4.2, and nothing calls it until a later task

## Review Comment #4: Use named parameters for Java API call
- **Category**: ⚠️ Issue
- **Impact**: N/A - not applicable to Java interop
- **Cost**: N/A - cannot be implemented
- **Alignment**: Named parameters rule applies to Kotlin code only
- **Future task**: N/A
- **Decision**: ❌ SKIP (False Positive)
- **Reasoning**: Java APIs don't support named parameters; this is expected behavior

## Review Comment #5: Add logging for debugging
- **Category**: 💡 Suggestion
- **Impact**: Medium - helps with production debugging
- **Cost**: Low - add a few debug log calls
- **Alignment**: Good practice for observability
- **Future task**: No
- **Decision**: ✅ FIX NOW
- **Reasoning**: Low cost, practical value, no future task = implement now

## Review Comment #6: A token-shaped id makes a redacted token appear in plain text in a marker
- **Category**: 🔴 Critical
- **Impact**: N/A - cannot happen. A token-shaped string does pass the id format check, but ids only come from the config file on the default branch
- **Cost**: N/A
- **Alignment**: N/A
- **Future task**: N/A
- **Decision**: ❌ SKIP (cannot happen)
- **Reasoning**: Only people who change the config file on the default branch (trusted configuration owners) can set an id; end users, PR authors, and model output cannot reach it

## Review Comment #7: Rename the module to match the new naming scheme
- **Category**: 💡 Suggestion
- **Impact**: Medium - consistency across modules
- **Cost**: High - touches every caller, outside this PR's scope
- **Alignment**: Matches the naming rules
- **Future task**: No - propose creating an Issue
- **Decision**: ⏭️ DEFER with a new Issue
- **Reasoning**: Valid but out of scope for this PR; the Issue URL goes into the reply so the follow-up is tracked
```

### Present your analysis BEFORE making changes

After evaluating all comments, present your complete analysis to the user with:
- **Count summary**: "Evaluated X findings: Y critical, Z issues, W suggestions"
- Summary table of all issues with your decisions
- Which fixes you'll implement
- Which you'll defer or skip and why, and the Issues you propose to create

**Verification before proceeding**:
- Confirm: "I have evaluated all [count] inline comments, [count] review summaries, [count] general comments classified as review feedback ([count] not evaluated), and [count] findings that appear only in summaries, as verified in step 2.5"
- If counts don't match, stop and go back to retrieve missing comments

**Then ask the user to confirm the decisions with the question tool before proceeding with fixes** (`AskUserQuestion` in Claude Code; see [runtime.md](../../references/runtime.md)). Text written earlier in the same turn may not be shown while the question is open, so put the count summary, each finding's proposed decision, and the Issues you propose to create in the question and the option descriptions. Do not end the turn with a question in prose.

## 3.5. Propose preventive updates

For each comment decided **FIX NOW** in step 3, assess whether a project rule / skill / doc update could prevent the same mistake from recurring on future edits.

### Scope

- Only **FIX NOW** comments are considered.
- **SKIP** = false positive, **DEFER** = planned work — neither implies a recurring pattern worth preventing. Exclude both.

### Heuristics for proposing an update

Propose an entry only when **all three** are true:

1. The fix revealed a **non-obvious fact** (config schema, library quirk, framework default, project convention).
2. The same oversight would **plausibly recur** when editing a similar file or pattern.
3. There is a **concise rule** that would have steered the AI away from the mistake.

If any of the three is "no", skip that comment.

### Target files

Pick the location that best matches the nature of the rule, using the host-specific destinations in [runtime.md](../../references/runtime.md). The `.claude/` locations below apply to Claude Code; in Codex, use `AGENTS.md` or `.agents/skills/<name>/SKILL.md`:

- `.claude/rules/*.md` — reference knowledge loaded automatically via globs (use when the rule applies to a specific file pattern)
- `.claude/skills/*.md` — workflow / procedure that can be invoked (use when the rule is a multi-step process)
- `CLAUDE.md` — project-wide always-on guidance (use sparingly; only for rules that apply everywhere)
- `AGENTS.md` — shared project guidance for Codex and other agents; also use it when CLAUDE.md imports it
- Other project-specific standards files (e.g. `CONTRIBUTING.md`, style guides)

### Proposal table format

Present a table of all proposed entries:

```
## Preventive Update Proposals

| # | Review comment summary | Where to record | What to record | Rationale |
|---|---|---|---|---|
| 1 | Global `TooManyFunctions` bump instead of local suppress | `.claude/rules/detekt.md` (globs `detekt-config.yml`, `**/*ViewModel.kt`) | "Suppress TooManyFunctions locally on ViewModels; don't bump the global threshold" | Prevents future contributors from re-bumping the global config |
```

### Decision flow

Ask the user **per-row** whether to add each proposal with the question tool, the same way as the decision in step 3.

- **ADD** — include this preventive update
- **SKIP** — don't add this entry

Proposed updates MUST be **concise and specific**, not generic best-practice dumps. If the rule cannot be expressed in 1–3 sentences, it is too vague to be useful.

### When no updates are proposed

If no comments meet all three heuristics, report:

```
## Preventive Update Proposals

No preventive updates identified.
```

Then proceed to step 4.

### Commit handling

Approved entries land as **separate commits** scoped `docs(claude): ...` (or the project equivalent, e.g. `docs(rules): ...`). Do NOT bundle preventive updates with code fixes — they belong to different concerns and reviewers may want to evaluate them independently.

## 4. Create commits

Create one commit for each problem you fix, unless the repository's conventions say otherwise.

## 5. Verify changes

Once you finish fixing, run the build, tests, and lint that the project's instructions name (AGENTS.md, CLAUDE.md, rule files, CI config). For example, in an Android project:

```bash
./gradlew assembleDebug testDebugUnitTest lint
```

## 6. Push changes

When it's ok, commit the fix and push.

## 7. Reply to the reviews and resolve threads

After the push, report the outcome of every finding evaluated in step 3 back on the PR. Replies and resolves are visible to others, so confirm the full list of reply texts with the question tool before posting anything.

### Inline comment threads

Reply to each evaluated inline comment thread with its decision and then resolve it by following steps 3–6 of the [pr-reply skill](../pr-reply/SKILL.md), using the evaluation from step 3 of this run. Threads you decided not to fix (SKIP, and DEFER with the URL of the Issue or task that tracks it) are resolved too, after a reply that gives the reason. A DEFER without such a URL (step 3, rule 4) gets a reply with the reason but stays unresolved, and goes into the step 8 report. Do not reply again to threads that already have a reply reporting this evaluation's outcome (see "Check for existing replies"); resolve them if they are still unresolved, except a DEFER without a tracking URL. A thread whose only replies are questions or acknowledgments still gets the outcome reply.

### Findings without an inline thread

Review summaries and general comments have no reply thread and cannot be resolved. Report the outcome of every finding that appears only in a summary or a general comment (counted in step 2.5), including the ones you did not fix, in **a single PR comment** by following step 5e of the [pr-reply skill](../pr-reply/SKILL.md). That step checks the PR for outcomes already reported, so rerunning pr-check, or running pr-reply after it, does not post them again. Confirm the comment body with the question tool before posting, together with the thread replies.

## 8. Final report

Report to the user what was fixed (with commit SHAs), what was skipped and why, and what was deferred with its Issue or task URL. List separately every deferred finding without an Issue (step 3, rule 4), with its thread URL (left unresolved), the reason it was deferred, and why no Issue was created, so that nothing deferred is left untracked.
