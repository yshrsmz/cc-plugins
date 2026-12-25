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

Reviews are stored in three separate places, and a comment you never retrieved cannot show up later in the evaluation, so skipping one silently drops findings.

| Kind | API | What it holds |
| --- | --- | --- |
| Inline comments | `pulls/{N}/comments` | Findings on specific lines |
| Review summaries | `pulls/{N}/reviews` | The body of an Approve / Request changes / Comment review |
| General comments (issue comments) | `issues/{N}/comments` | Where many review bots post their summary |

The scripts in `scripts/` retrieve all three (every page), plus the review threads, the PR's state, and the CI results on its head, and summarize them as JSON. Resolve `scripts/` to an absolute path from the absolute path of this SKILL.md (the installed skill the host loaded), not relative to the target repository's working directory. Write the output to a file in a new temporary directory outside the repository (the host's scratch directory, if it names one), then write its overview and read the overview in full before evaluating anything:

```bash
out="$(mktemp -d)"
bash "<absolute-path-to-this-skill>/scripts/fetch-pr-review-data.sh" {owner} {repo} {PR_NUMBER} \
  | bash "<absolute-path-to-this-skill>/scripts/summarize-pr-review-data.sh" > "$out/summary.json" \
  && jq -f "<absolute-path-to-this-skill>/scripts/overview.jq" "$out/summary.json" > "$out/overview.json"
```

The host comes from gh: for GitHub Enterprise, prefix both commands of the pipeline with `GH_HOST=<host>`. If the fetch fails, the pipeline exits non-zero (the summarize script rejects empty input, so this holds without `pipefail`); stop and report the error, and do not evaluate a partial retrieval. gh may print hints on stderr (for example about `gh event listen`); they are not errors, so judge the run by the exit status. Reuse `summary.json` for the rest of the run; run the pipeline again only when you need comments posted since. Read `pr.state` in the overview before anything else: a merged or closed PR follows "Merged or closed PRs: evaluate and report only" below.

`summary.json` has these keys:

- `pr`: `owner`, `repo`, `number`, `head_sha`, `url`, `author` (the PR's author; `ghost` for a deleted account), `state` (`open` / `closed` / `merged`), `draft`, `merged_at`, `closed_at`, `base_ref` (the base branch), `merge_commit_sha` (the commit the merge created on the base branch; null unless merged)
- `participants`: one entry per author of any retrieved comment (reviewers, but also the PR author and bots that fix the PR), with the `logins` it appeared under, `is_pr_author` (one of those logins is `pr.author`), and its counts of `inline_threads`, `inline_replies`, `reviews` (including earlier ones), and `issue_comments` (see "One reviewer under several logins" below). Being listed here does not make it a reviewer in the report; see "Reviewers and other participants" in step 2.5
- `ci`: the checks on the PR head: `head_sha`, `count`, `by_result`, and `items` (failures first), each with `name`, `kind` (`check_run` or `status`), `id`, `app`, `status`, `conclusion`, `result` (`fail` / `cancel` / `pending` / `skipping` / `pass`), `url`, `started_at`, `completed_at`
- `inline_comments`: `count`, `root_count` (comments that start a thread; the rest are replies), `reviewers`, `by_reviewer`, `edited`, `replies`, `github_actions_count`, and `items` (newest first, with `author`, `reviewer`, `commit_id`, `original_commit_id`, `head_line`, `original_line`, `side`, `head_start_line` and `original_start_line` (the first line of a comment on several lines; null for one line), `review_id` (the review it was submitted with), `thread_id`, and `is_outdated`; `via_github_actions` marks comments from GitHub Actions)
- `review_states`: the approval or change request in effect for each reviewer, humans and bots alike: the latest of its `APPROVED`, `CHANGES_REQUESTED`, and `DISMISSED` reviews (a comment-only review does not change it), with `reviewer`, `logins`, `is_bot`, `state`, `commit_id`, `submitted_at`, and `at_head` (`commit_id` is the head). Approvals without a body count too, so a reviewer can be here without being in `participants` (see "Approvals and change requests: on which head?" below)
- `reviews`: `count` (reviewers with a non-empty summary), `reviewers`, `items` (the latest summary per reviewer, newest first, with `author`, `reviewer`, `commit_id`, and `inline_root_ids`: the inline comments that start a thread and were submitted with this review), and `earlier` (every older non-empty summary of each reviewer, newest first, same fields)
- `issue_comments`: `count`, `authors`, `edited`, and `items` (newest first, with `author`, `reviewer`, `edit_delay_seconds`, `by_viewer`, `looks_like_trigger`, and `trigger_with_text`)
- `threads`: review threads with `thread_id`, `root_comment_id`, `root_author`, `root_reviewer`, `path`, `line`, `head_line`, `original_line`, `side`, `head_start_line`, `original_start_line`, `original_commit_id`, `review_id`, `diff_hunk` (the diff hunk the root comment was made on; it ends with the commented lines), `is_resolved`, `is_outdated`, `comments_truncated` (the thread has more than the 100 comments retrieved), `root_body`, and the `replies` in each (with `comment_id`, `author`, `created_at`, and `body`)
- `re_review`: material for deciding whether each bot has re-reviewed (see below)

`line` (in `inline_comments.items` and `threads`) is the line GitHub reports, or `original_line` when that is null; it is for display and for matching comments to threads. A comment with `side: LEFT` is on a line the PR removes, so its lines count in the base version of the file and its `head_line` is null. To find where a comment points at the head, use `head_line` and `is_outdated` (see "Outdated threads" in step 3).

### Merged or closed PRs: evaluate and report only

When `pr.state` is `merged` or `closed`, run steps 2 to 3 (retrieval, the completeness check, and the evaluation, ending with "Merged or closed PRs: check the base branch" in step 3) and then go straight to the step 8 report. Do not fix, commit, push, reply, resolve, or create Issues: the branch no longer ships anything, and a reply on a closed PR reaches no one who will act on it. Skip the question in step 3 that confirms the decisions before fixing, and skip steps 3.5 to 7. A finding that still needs a fix goes into the report as a proposal for an Issue or a new PR, with the finding, why it still holds on the current base branch, and the change you would make; create neither without the user asking for it.

### Read a large output through the overview

The overview (`overview.jq`) keeps the counts and lists in `summary.json` but replaces each body with its first line (`first_line`, HTML comments removed) and its length (`body_chars`). Four keys differ in shape: `ci.not_passing` lists only the checks whose `result` is `fail`, `cancel`, or `pending` (instead of `ci.items`); `inline_comments` has `edited_count` instead of the `edited` list and no `items` or `replies`; each thread has `reply_count` and `reply_authors` instead of `replies`, and no `diff_hunk`; and each `re_review.bots[]` has `latest` (its newest summary, without the body) instead of `summaries`. Read those lists, and every body, from `summary.json`. Take the counts and the candidates for classification from the overview, then read the bodies by id, one item or one reviewer at a time:

```bash
jq '.threads[] | select(.thread_id == "<thread_id>")' "$out/summary.json"
jq -r '.reviews.items[], .reviews.earlier[] | select(.id == <id>) | .body' "$out/summary.json"
jq -r '.issue_comments.items[] | select(.id == <id>) | .body' "$out/summary.json"
jq -r '.inline_comments.items[] | select(.reviewer == "<reviewer>") | "\(.id) \(.path):\(.line)\n\(.body)\n"' "$out/summary.json"
```

- Read in full every body that step 2.5 and step 3 depend on. The first line only tells you where a body is; it is not enough to classify a comment or to count the findings in a summary. A one-line trigger command is the exception, because its first line is the whole text.
- When one body is too long to read at once (a summary of several thousand characters), read it in parts (`| sed -n '1,200p'`, then the next range) instead of cutting it short.
- If the tool truncated what it showed (a cut-off notice, or the output saved to a file instead of shown), the part you did not see has not been read. Read the rest before counting; never take a count from truncated output.

### One reviewer under several logins

A bot can appear under a different login in each place. Copilot writes its inline comments as `Copilot` and its reviews as `copilot-pull-request-reviewer[bot]`, and the GraphQL API drops the `[bot]` suffix. The summarize script groups these: `author` (and `root_author`, `replies[].author`) is the REST login, and `reviewer` (and `root_reviewer`, `re_review.bots[].author`) is the name it counts under. `inline_comments.reviewers` / `by_reviewer`, `reviews.items` (the latest summary per reviewer), `participants`, and `re_review.bots` all use `reviewer`, and their `logins` list the logins behind it. `re_review.bots[].logins` lists only the logins that wrote summaries, so for Copilot it holds the review login alone, while `participants` also shows `Copilot`.

- `reviewer` is the name an author is counted under, not a role. `inline_comments.reviewers` and `by_reviewer` count replies too, so they include the PR author and bots that only replied with outcomes; who counts as a reviewer in the report is decided in step 2.5.
- Count and report per `reviewer`, and name its logins in the breakdown, so that one bot is not reported as two reviewers.
- The script knows only the aliases GitHub itself creates. If another bot posts under two logins in the same role, report them as one reviewer and say which logins you merged and why; do not merge two bots just because their names look alike.

Many review bots (Greptile, for example) post their review summary as an issue comment, not as a review. Zero results under `reviews` therefore does not mean there is no review summary; do not report "no review summary" until `issue_comments` is also empty.

`gh pr view [PR_NUMBER] --comments` is fine as a human-readable overview, but it does not replace the scripts; the counts in step 2.5 come from their output.

### Check CI

`ci.items` lists the checks on the PR head: check runs (GitHub Actions and other apps on the Checks API) and commit statuses (CI that reports through the Statuses API). For every check whose `result` is `fail` or `cancel`, read why it failed before evaluating anything:

- `app: github-actions`: the check run `id` is the job ID. Read the failed steps with `gh run view --job <id> --log-failed -R <owner>/<repo>`; for GitHub Enterprise, prefix it with `GH_HOST=<host>` as in the pipeline above.
- Any other check: open its `url` (the CI's own page for the run). If the log cannot be reached, say so in the report instead of guessing the cause.

Then classify each failed check:

| Cause | Examples | In step 3 |
| --- | --- | --- |
| **Defect in the change** | A failing test, a lint or type error, a build the change broke, a policy check the change violates | ✅ Evaluate as a finding ("CI failure") |
| Transient or infrastructure failure | A lost runner, a network or registry timeout, a rate limit, a run cancelled by a newer run or a concurrency group, an outage of an external service | ❌ Not evaluated; reported in step 8 with the check URL |

When the log does not settle which it is, evaluate it. Do not rerun a check yourself (a rerun is visible to others); propose it in the report. A `pending` check is reported by name; do not wait for it. `ci.count: 0` means no check ran on the head, so report "no checks", not "CI passed".

### Classify issue comments before evaluating them

Issue comments mix review feedback with a lot of unrelated traffic. Retrieve all of them, but only the ones classified as review feedback are evaluated in step 3. Evaluating every issue comment reports unrelated text as findings and throws off both the count and the decisions.

| Class | What belongs here | In step 3 |
| --- | --- | --- |
| **Review feedback** | Review bot summaries, review-style findings or questions from humans | ✅ Evaluate |
| Bot trigger commands | `@<bot> review`, slash commands that start an agent or a review | ❌ Not evaluated, but its timestamp is the latest re-review request |
| Bot trigger commands with a policy | A trigger command on the first line followed by lines a person wrote, such as `/agent run /pr-check` followed by "do not fix the naming finding" (`trigger_with_text: true` flags the candidates) | ❌ Not evaluated as a finding, but read as a policy that the evaluation in step 3 follows |
| Outcome reports | A comment from whoever fixes the PR (an agent or a person) that reports what it did about named findings: fixed, left as is, and why, sometimes with the commits | ❌ Not evaluated as a finding, but read as a claim about those findings and checked in step 3 (see "Outcome reports" there) |
| Automated notices and linkbacks | Issue tracker links, CI / deploy notices, dependency bot announcements, and bot comments with no findings and no per-finding outcomes (a run started or finished, a review bot's status) | ❌ Not evaluated |
| Conversation | Progress updates, merge discussion, chat | ❌ Not evaluated, unless it contains a request |

How to tell the bot comments apart:

- A review bot's status comment that only says a review ran (the commit it reviewed, how many times it ran, a link to the review) is an automated notice with 0 findings, even though it comes from a reviewer. Its findings are in the review it links to. It can still be the summary that `re_review` reads the reviewed commit from.
- worker-agent's result comment (a run's status, branch, and commits, then a summary of what it changed) is an automated notice when it only lists the changes, and an outcome report when it states an outcome per finding. A statement that covers a named set as a whole ("fixed all 7 low-severity findings of the latest summary") counts as an outcome for each finding in that set. One comment is one class; when it states outcomes for named findings, classify it as an outcome report.
- A comment that answers a summary's findings one by one ("1. <finding>: fixed ...", "2. <finding>: left as is because ...") is an outcome report, whoever wrote it.
- A comment that says only that work started ("Started working on the review comments") is an automated notice from a bot and conversation from a person.

When in doubt, evaluate it; looking at one comment too many is cheaper than dropping a finding. Record the count and the reason for every excluded comment in the step 2.5 report instead of dropping them silently. `looks_like_trigger` only flags one-line comments that start with `@` or `/`, and `trigger_with_text` flags multi-line comments whose first line looks like that; classify them yourself.

### Important filtering rules:

1. **Minimized comments are automatically filtered out** - these are hidden/outdated
2. **Only the LATEST review from each reviewer is counted and evaluated** - older reviews are in `reviews.earlier` and are read only to fill in findings the latest one omits (see "Fill in findings the latest summary omits" in step 2.5)
3. **Focus on inline comments for specific actionable issues**
4. **Evaluate the findings listed in a summary the same way as inline comments** - this covers review bodies and the summaries bots post as issue comments. Do not treat a summary as one overall remark; each finding listed in it is evaluated on its own (counted in step 2.5)
5. **Comments sorted by newest first** - most recent feedback takes priority
6. **Decide whether a bot has re-reviewed by commit first** - the review's `commit_id`, then the SHA in the summary; `updated_at` is only supporting evidence; see below

What gets filtered out: comments with a `minimized_reason` field (hidden by GitHub), empty review bodies, and bot comments from GitHub Actions (unless relevant; they stay in `items` with `via_github_actions: true` so you can decide).

### Has the bot re-reviewed? Do not decide by `created_at` alone

Many review bots do not post a new comment when they have nothing new to say; they edit their existing summary in place. Only `updated_at` changes, and the comment count stays the same. So never report "no response yet" just because no new comment appeared. Equally, do not conclude "responded" just because `updated_at` moved. Decide in this order, using `re_review.bots[]`. It lists the authors that write review summaries: bots that submitted a formal review with a body, and authors whose summary carries a label or a `reviewed=` marker. Bots that only post notices (an agent's result report, linkbacks) are not listed. A bot that posts its summary as a general comment without either is not listed either; decide it by check 2 from its entries in `issue_comments` (`edited`, `edit_delay_seconds`) and `re_review.requested_at`.

#### Check 1 (preferred): match the reviewed commit against the PR HEAD

This is the only reliable check. The script compares two sources with `re_review.head_sha`, in this order of preference:

1. The `commit_id` of the bot's formal reviews (`pulls/{N}/reviews` with a body): the commit GitHub recorded when the review was submitted. It works for bots that never write a SHA, such as Copilot. Result: `review_commit_check` (`match` / `no_match` / `none`).
2. The commit the bot writes into its summary, anchored on its label: `` <label>: `<sha>` `` or `<label>: ... commit/<sha>` (Greptile writes `Last reviewed commit:` followed by a link to `.../commit/<sha>`, review-agent writes `` レビューした head: `<sha>` ``), or `reviewed=<sha>` in an HTML comment. Compared by prefix, because bots may write a short SHA. Result: `sha_check` (`match` / `no_match` / `not_stated`).

`commit_check` combines them, and `basis` names the source it rests on:

- `result: match`: a review or a summary points at HEAD → ✅ responded. An in-place edited summary can point at HEAD while the bot's last formal review is older, so a match from either source counts
- `result: no_match`: nothing points at HEAD (still an older commit) → ⏳ not yet responded (waiting for the re-review after the push)
- `result: unknown`: the bot has neither a formal review nor a labelled summary → go to check 2. An empty extraction means "no label or commit in the summary", not "no match"

Labels differ per bot. The defaults are `Last reviewed commit` (Greptile) and `レビューした head` (review-agent); for another bot, rerun the pipeline with `--label "<label>"` on the summarize script (repeatable; it replaces the defaults). If you cannot identify the label the bot uses and it has no formal review, skip check 1 and go to check 2 rather than guessing.

#### Check 2 (supporting): compare `updated_at` with the latest request

Each entry in `summaries[]` carries `created_at`, `updated_at`, `edited`, `edit_delay_seconds`, `last_activity_at`, and `after_request` (compared against `re_review.requested_at`).

- `updated_at` != `created_at` means the comment was edited.
- Compare against the latest re-review request (for example the latest `@<bot> review` comment). Comparing against an older request reports a response that never happened. `requested_at_source: detected` means the script took the latest comment flagged `looks_like_trigger`; if that is not the latest re-review request for this bot (for example it starts an agent instead), rerun with `--requested-at <time>` set to the real request.
- An `updated_at` a few seconds after `created_at` is the bot formatting its own post, not a re-review (for example `created=06:04:42, updated=06:04:43`, `edit_delay_seconds: 1`).
- `updated_at` also changes for reasons other than a re-review (edits by other users, internal formatting, unrelated events), so an `updated_at` after the request only means "probably responded".
- Also check whether the summary text reflects the latest changes (the files and findings it mentions agree with the current diff).
- If check 1 is unavailable and the text does not settle it either, do not report "responded"; ask the user with the question tool (for a merged or closed PR, report it as undecidable instead; see below).

#### Merged or closed PRs: did the bot review the final head?

A merged or closed PR gets no more pushes, so nothing is waited for; ⏳ does not apply. The same checks answer a different question: did the bot review the head that was merged (or closed)?

| `commit_check.result` | Verdict |
| --- | --- |
| `match` | ✅ Reviewed the final head |
| `no_match` | ➖ The final head was not reviewed. Name the last commit it reviewed (`last_reviewed_commit`: the commit named by the review or summary with the latest activity, whichever source it comes from) and count the commits the PR added after it: `git log --oneline --first-parent --no-merges <that commit>..<head_sha>` (`--first-parent` keeps the commits a merge from the base branch brought in out of the count, and `--no-merges` the merge itself). If that commit is not in the head's history (`git merge-base --is-ancestor` fails; the branch was rewritten after the review), say so instead of counting |
| `unknown` | Check 2 as above. If it does not settle it, report ❓ undecidable; do not ask the user, since nothing depends on it |

A ➖ is not a defect and does not change any decision in step 3; it tells the reader which commits went in without this bot's review.

Reviews from `pulls/{N}/reviews` have no `updated_at`, only `submitted_at` (`source: review`, `updated_at: null`). Detect in-place edits on issue comments and inline comments.

### Approvals and change requests: on which head?

`re_review` tells whether a review bot looked at the latest push. It does not cover people, and it skips approvals, which usually have no body. `review_states` covers both: for each reviewer, the approval or change request in effect and the commit it was given on. GitHub keeps counting an approval toward merging after later pushes, unless the repository dismisses stale approvals (the state then becomes `DISMISSED`).

| `state` | `at_head: true` | `at_head: false` |
| --- | --- | --- |
| `APPROVED` | ✅ Approved the head | ➖ Approved an earlier head: name its `commit_id` and count the commits the PR added after it, as for a bot's ➖ above |
| `CHANGES_REQUESTED` | Changes requested on the head | Changes requested on an earlier head: name its `commit_id` and count the commits after it the same way |
| `DISMISSED` | Not in effect; report it as dismissed | Same |

- None of these changes a decision in step 3. The findings of a reviewer who requested changes are in their summary and threads and are evaluated like any other; the state stays until they review again or someone dismisses it.
- Do not request a re-review, approve, or dismiss a review yourself: each is visible to others, and the call belongs to the reviewer or the PR author. For an open PR, report the ➖ approvals and the change requests in step 8, and propose asking a reviewer to look again when commits went in after their approval.
- For a merged or closed PR, a ➖ approval tells the reader which commits went in without that reviewer's approval, as ➖ does for bots.
- An empty `review_states` means no one approved or requested changes.

### Check for existing replies (avoid duplicate replies)

`threads[].replies` lists the replies in each inline thread (`inline_comments.replies` shows the same through `in_reply_to_id`). Before step 7, check which threads already have a reply that reports the outcome of this evaluation, so you do not report the same outcome twice: one step 3 carried over from as it was reported (see "Checking a reported outcome"), or one with the same decision and the same fix commit, reason, or tracking URL (for example from an earlier run). Who posted it does not matter. Any other reply, such as a reviewer's follow-up question or an earlier acknowledgment, does not count; those threads still get the outcome reply.

## 2.5. Verify completeness

Before evaluating, complete this checklist and report the results. The counts here are what step 3 is checked against. Take them from the script output (the overview carries the counts; the lists it reshapes, such as `inline_comments.edited`, come from `summary.json`): `pr.state`, `ci`, `participants`, `inline_comments.count` / `root_count` / `reviewers` / `by_reviewer` / `edited`, `threads[].is_resolved` / `is_outdated`, `reviews.count` / `reviewers`, `issue_comments.count` / `authors` / `edited`, `re_review`, and `review_states`.

### Count inline comments by thread

The unit for inline comments is the thread: `inline_comments.root_count` comments start a thread, and the others are replies in one. Read the replies together with their root. A reply counts as a finding of its own only when it raises something new (a reviewer's follow-up question or an objection to the outcome); add those to the count and name them. Replies that report an outcome or acknowledge it are not findings.

A thread is one finding even when it gets more than one decision (see "Mixed decisions in one thread" in step 3). Split it into findings only when its root raises separate problems that could each be fixed without the other (for example two numbered points about different functions); count each point as a finding, label them `<thread> (a)`, `(b)`, and name the split threads in the report. The findings of a split thread still share one thread: step 7 gives them one reply and one resolve decision, as for mixed decisions (pr-reply step 5f). Parts of one problem (the fix and the test for it, two places of the same mistake) stay one finding.

Two threads that raise the same problem (two reviewers, or one reviewer from two angles) are still two findings, each evaluated and replied to in its own thread; name them together ("same problem as thread N") in the report. Count every thread, resolved or not, so the count of threads matches `root_count` (the extra findings from split threads are reported next to it), and report how many are resolved and how many are outdated. Resolving a thread does not show that its finding was handled (bots and people resolve threads for other reasons), so step 3 evaluates resolved threads too; see "Resolved threads" there.

### Reviewers and other participants

`participants` lists everyone who wrote a retrieved comment: reviewers, but also the PR author answering in threads, bots that fix the PR and report their outcomes, and people who only posted trigger commands. In the report, list a participant as a reviewer only when it wrote review feedback: an inline thread, a reply counted as a new finding, a review summary, or a general comment classified as review feedback (a summary with 0 findings still counts, since the participant reviewed the PR). List every other participant under "Other participants" with its role (PR author, fixes the PR, trigger commands only, notices only) and its counts, so that the breakdown still accounts for every comment.

The same rule applies to the PR author (`is_pr_author: true`) and to everyone else. A PR author who raised a finding on their own PR is a reviewer; one who only replied with outcomes or acknowledgments is not, however many replies they wrote. A reviewer who only approved or requested changes without a comment is not in `participants`; report it under "Approvals and change requests" (step 2) only.

### Count the findings listed in summaries

Read every review summary and every issue comment classified as review feedback, whether a bot or a human wrote it, and count the individual findings listed in them; one heading or one bullet is one finding. Some findings never become inline comments and appear only in a summary (some review bots list their low-severity findings only in the summary, and Greptile and others list findings there too). A summary that only gives an overview or describes the change counts as 0.

- When the same finding also exists as an inline comment, evaluate it through the inline comment and record it as "duplicate of an inline comment" in the summary breakdown instead of dropping it silently.
- Match a summary's findings to inline comments by what links them, not by guessing from titles. A review summary's `inline_root_ids` are the threads submitted with that review: each is one of its findings posted inline, whether or not the summary names it, so a summary that gives only counts for its inline findings (「中 1 件」 with no heading) is matched through them. A Copilot summary links each finding to its comment (`#discussion_r<comment id>`). A summary posted as a general comment has neither; match it on the same reviewer, the commit it reviewed against the thread's `original_commit_id`, and the text, and write in the summary breakdown what you matched on.
- When a summary states its own count (for example "Low-severity findings (3)"), compare it with your count. If they differ, reread the summary for a finding you missed.

### Fill in findings the latest summary omits

A latest summary sometimes says it left out findings it had already posted, giving a count but no details (review-agent writes 「投稿済みの指摘と同じなので再掲を省いた指摘: N 件」). Reading only the latest summary drops those findings, so fill them in:

1. Take the omitted count the summary states, and the severity breakdown if it gives one (for example 「低 4 件（同 0 件）」: 4 low findings at this head, none newly posted).
2. Look for those findings, newest first, in the same reviewer's inline comments and earlier summaries: `reviews.earlier` with the same `author` (its `inline_root_ids` name the threads it posted), and older entries by the same author in `issue_comments.items`.
3. A finding found as an inline comment is evaluated through that comment and recorded as "duplicate of an inline comment". A finding found only in an earlier summary counts as a finding that appears only in a summary, marked "filled in from" the earlier summary (review `id` or comment URL), and is evaluated like the others.
4. An earlier summary may itself have omitted findings it posted before; when a candidate is only named as omitted there, repeat items 2 and 3 of this list from that summary.
5. Stop when the stated count is accounted for. When the earlier summaries hold more candidates than the count (some were fixed since), choose by what the latest summary still says exists at this head (severity counts, the files it lists, the topics its overview names), and check each candidate against the current code. If you cannot account for the whole count, record the remainder as "omitted, not identified" and do not invent findings.

Findings the summary says it never posted (for example ones its own verification step rejected) have no text anywhere; note their number, but do not count them. In the report, write how you counted the filled-in findings: the count the summary stated, which earlier summaries you read, and what you matched on.

### Report format

Read the "Comment Retrieval Verification" template in [report-templates.md](references/report-templates.md) and fill it in before evaluating. Check that total retrieved = evaluated + not evaluated for general comments, and move on to evaluation once every checkbox is marked.

## 3. Evaluate and prioritize issues

Evaluate every review comment counted in step 2.5 yourself, whatever priority the reviewer gave it. The number of findings you evaluate must match step 2.5; a mismatch means one was dropped:

- Inline comments: every thread counted in step 2.5, resolved or not (11 threads means 11 evaluated), plus each reply counted as a finding of its own and the extra findings of split threads.
- Review summaries: every one verified in step 2.5 is read, and the findings in it are evaluated one by one, as duplicates of inline comments or as findings that exist only in a summary (below). A summary is not one more item on top of its findings.
- General comments: every one classified as review feedback is read, and the findings in it are evaluated like the findings in a review summary. Do not evaluate bot trigger commands, outcome reports, or automated notices, and make sure the excluded count and reasons are in the report.
- Findings listed in summaries: the number of findings that exist only in a summary, including the ones filled in from earlier summaries. Evaluating a summary as a single item does not make the counts match.
- CI failures: the failed checks classified as a defect in the change.

**IMPORTANT**: The category (🔴 critical, ⚠️ issue, 💡 suggestion) is just a label from the reviewer. Your decision must be based ONLY on:
- Actual impact on code quality
- Actual cost to implement
- Actual alignment with project standards
- Whether the failure scenario described can actually happen

A "suggestion" with high impact and low cost should be fixed. An "issue" that's actually a false positive should be skipped. **Never defer something simply because it's labeled as a "suggestion".**

**Mapping a reviewer's severity onto the category**: reviewers use their own scales. Record the reviewer's label as written (for example 「中」 or "Medium severity"), and map it onto a category only for the count summary:

| The reviewer's label | Category |
| --- | --- |
| A level above medium, or one the reviewer marks as blocking: 高, High, Critical, 🔴, P0, and P1 when the scale has a P2 below it | 🔴 critical |
| The middle level: 中, Medium, ⚠️, 🟡 | ⚠️ issue |
| A level below medium, or one marked optional: 低, Low, 💡, nit, optional | 💡 suggestion |
| Praise with nothing to change: ✅ | Not a finding; not counted |
| No label | Unlabeled; count it as unlabeled, and do not infer a category from the text |

- A two-level scale (for example "issue" and "nit") maps onto ⚠️ issue and 💡 suggestion.
- When an inline comment carries no label but the reviewer's summary lists it with one, use the summary's. Copilot's review summary links each finding to its inline comment (`#discussion_r<comment id>`) next to an image whose alt text gives the severity (`Medium severity`); match on the comment id.
- When a summary counts its findings per severity (for example 「中 1 件、低 4 件」), compare it with your per-category count of the findings that summary covers: its own findings and the ones filled in for it (see "Fill in findings the latest summary omits"). Findings from earlier rounds that the summary no longer counts are not part of the comparison. A difference means a finding was dropped or mapped onto the wrong row.
- The mapping changes only the label. It never decides FIX NOW, DEFER, or SKIP.

**DEFERRAL RULE**: Deferring means leaving a valid finding unfixed in this PR (fix later, out of scope for this PR). You can ONLY defer a finding when its follow-up is **tracked somewhere the reviewer can see**. Before deciding to defer:
1. Check the project's task tracking (e.g. `.spec-workflow/specs/*/tasks.md`, `openspec/changes/*/tasks.md`, or open issues) for a pending task that would address the finding
2. If a future task or an open issue exists, cite it: the issue URL, or the task number with a link to the task file
3. If NO future task exists and the finding still should not be fixed in this PR, propose creating an Issue for it. Creating the Issue is visible to others, so it is part of the confirmation at the end of this step; create it only after the user approves, before replying in step 7
4. If an Issue cannot be created (no permission, the repository has issues disabled) or whether to create one needs a judgment call, do not defer silently: keep the finding in the list of deferred findings without an Issue, and report it in step 8
5. Otherwise, either **FIX NOW** or **SKIP** (with justification). "Nice-to-have" items without future tasks should be implemented if cost is low

Never end with only "will fix in a separate PR"; every deferral has either a URL to follow or an entry in the final report.

An Issue body can quote the reviewer's text, so write it to a file as "Text passed to commands" in [runtime.md](../../references/runtime.md) describes, and pass it with `gh issue create --body-file <file>`.

**ALREADY ADDRESSED**: the finding was valid for the commit it was made on, and the current head already fixes it (a later commit fixed it, or the code was rewritten). Choose it when nothing is left to change in this PR, and back it with evidence you checked yourself, not the reviewer's or the PR author's word. In a checkout of the repository that has `pr.head_sha` (if it is missing, `git fetch origin "pull/<N>/head"` fetches it, on GitHub Enterprise too), find one of:

- The commit that fixed it: look through `git log <commit>..<head_sha> -- <path>`, where `<commit>` is the inline comment's `original_commit_id`, or for a summary the review's `commit_id` or the commit the summary says it reviewed, and confirm that the diff addresses this finding.
- The place in the current code (`path:line` at `head_sha`) that shows the problem no longer exists.

If neither holds up, the finding is not addressed; decide FIX NOW, DEFER, or SKIP as usual. A finding that was wrong from the start is SKIP, not ALREADY ADDRESSED.

**When a reported commit is not in the head**: a reply or an outcome report may name a fix commit that the head does not contain. Check each one a report names with `git merge-base --is-ancestor <sha> <head_sha>` (`git rev-parse --verify '<sha>^{commit}'` first tells you whether the object exists at all and whether a short SHA is unique). When the check fails:

1. The usual causes are a rewritten branch (rebase, force push, squashing the branch's commits) and a report written before its commit was pushed. A different repository's SHA, or a hex string that is not a commit (a run id), also fails.
2. Only to cite a commit: in the checkout, run `bash "<absolute-path-to-this-skill>/scripts/find-replacement-commit.sh" <sha> <head_sha>`. It looks at the head's commits after the point the two histories share that touch the files the reported commit touched, and returns `match` with `match_basis`. A match on `patch_id` (the same diff) is the fix commit. A match on `subject_and_author_date` (same subject and author date, a different diff, as after resolving a conflict) is the fix commit once you read its diff and it addresses the finding. `old.exists: false` means the reported object cannot be read in this checkout, so there is nothing to compare.
3. Otherwise, or if `match` is null, use the code at the head (the second form of evidence above); it is always enough.
4. Cite only a commit that is in the head, or the code location. Never cite the missing SHA as the fix. In the analysis and the step 8 report, write that the reported SHA is not in the head and what you used instead.
5. If neither a replacing commit nor the code at the head shows the fix, the finding is not addressed; evaluate it as usual.

**Checking a reported outcome**: a thread reply (in a resolved thread or not) or an outcome report may already state a decision for a finding: fixed, left as is with a reason, or tracked in an Issue. Whoever posted it, carry the decision over, marked "reported earlier", once you have checked its claim against the head. How deep to check depends on the claim:

- Fixed (carried over as ALREADY ADDRESSED, since nothing is left to change in this run): one piece of evidence, as the ALREADY ADDRESSED rule asks. The code at the head showing that the problem is gone is always enough, and is the cheaper check when the code was rewritten since; you need not read the reported commit's diff. Cite a commit (in a reply or the report) only when you read its diff and it addresses the finding; otherwise cite `path:line` at the head. When the report names a commit, still check that it is in the head (`git merge-base --is-ancestor`, see "When a reported commit is not in the head"); this is cheap, and step 7 depends on it.
- Left as is (SKIP): the reason still applies to the code at the head (the code it rests on has not changed in a way that undoes it).
- Deferred (DEFER): the tracking URL exists, and the Issue or task is still open. One closed by a change that fixed the finding makes it ALREADY ADDRESSED; one closed otherwise means evaluating the finding from scratch.

If the claim does not hold, evaluate the finding from scratch. An outcome carried over as it was reported counts as already reported in step 7, whoever posted it: the reviewer reads the PR author's or a fixing bot's report as well as yours. "As it was reported" means that the decision it states holds (for every part, when it reports parts) and that a fix commit it names, if any, is in the head. A side remark the head has since overtaken (a limit it mentions that a later commit removed) does not matter. A report that names a commit missing from the head does not count, so step 7 reports the outcome again with the commit or place that is in the head; neither does one with a part whose decision changed ("left for later", now fixed), so step 7 reports every part again (see "Mixed decisions in one thread").

**Resolved threads**: evaluate them as well, because resolving a thread does not show that its finding was handled.

- A resolved thread that already has a reply reporting an outcome (a decision with its fix commit, reason, or tracking URL): carry that decision over as "Checking a reported outcome" describes. If it no longer holds, evaluate the thread from scratch.
- A resolved thread without such a reply: evaluate it like an open one. Step 7 does not reopen or reply to it unless this run fixes it (FIX NOW); every other decision on it goes only into the step 8 report.
- A resolved thread whose reply has to be reported again (it names a fix commit missing from the head, or a part's decision changed; see "Checking a reported outcome"): step 7 replies with the current outcome and leaves the thread resolved, so the thread does not keep pointing at a commit that no longer exists or an outcome that changed.

**Outdated threads** (`is_outdated: true`): the code the comment points at changed after the comment was made. That does not show the finding was handled; evaluate the thread like any other, resolved or not:

1. Read the code the comment was made on in the thread's `diff_hunk`: it ends with the commented line (a removed `-` line when `side` is `LEFT`), after the lines of the hunk above it. A comment on several lines covers the lines of the hunk from `original_start_line` to `original_line`, which are its last lines. It needs no checkout and still works when the branch was rewritten. The hunk stops at the commented line, so when you need the lines after it (or `diff_hunk` is null), read `git show <original_commit_id>:<path>` around `original_line`; with `side: LEFT`, `original_line` counts lines in the base version, so find it among the removed lines of `git diff <base>...<original_commit_id> -- <path>` (`<base>` is the PR's base branch) instead.
2. Find the same code at `pr.head_sha`. Start at `head_line` when it is not null (GitHub's mapping of the old line onto the head; the code there may have changed, so check that it is the same code); otherwise search the file at the head for it, and other files if it moved.
3. Decide on what you find at the head. Still there with the problem: evaluate as usual (FIX NOW, DEFER, SKIP). Changed so that the problem is gone, or removed: ALREADY ADDRESSED, with the commit from `git log <original_commit_id>..<head_sha> -- <path>` or the place at the head, as that rule requires.
4. Write in the analysis where the code is now (`path:line` at the head, or that it was removed), so that the reply in step 7 can point at it. Reply to and resolve an outdated thread the same way as any other thread.

**Policies in trigger comments**: general comments classified as "bot trigger commands with a policy" carry decisions a person already made about the findings (fix this one, leave that one, keep the change minimal). Apply them: when a policy settles a finding, the decision follows it and the reasoning cites the comment URL. When two policies disagree, the newer one wins. A policy that says how to fix rather than whether (keep the change minimal, fix it in the caller) does not settle a decision, which still comes from the evaluation; it shapes the fix in step 4, or for a merged or closed PR the change you propose. A policy applies only to findings evaluated in this run whose decision or fix it settles or shapes. It is not applied when it names something else (a finding from an earlier summary that the latest neither lists nor omits, or a remark that is not a finding), when its finding no longer exists at the head, or when the head already fixed its finding (ALREADY ADDRESSED: the policy settled nothing in this run, and whether the earlier fix followed it is not checked); say so. Judge each policy in a comment on its own, since one comment can hold policies of both kinds. In the step 8 report, "Policies followed" lists each policy with the findings it settled or shaped, and every other policy goes under "Policies not applied" with the reason. If a policy leaves unfixed a finding you judge to be a real defect, do not override the policy silently; raise the conflict in the question at the end of this step (for a merged or closed PR, in the step 8 report).

**Outcome reports**: general comments classified as outcome reports say what was done about named findings. Match each outcome in them to the finding it names, and check and carry it over as "Checking a reported outcome" describes, citing the comment URL. If it does not hold, evaluate the finding from scratch. An outcome report never adds a finding, and a finding it does not mention is evaluated as usual. Parts of it about findings that are not evaluated in this run (from earlier summaries that the latest one no longer lists or omits) are ignored. A report that names no commit (for example one written before its push) is checked against the code at the head; a commit named for the same change in another comment can be cited once it passes the check in "When a reported commit is not in the head" and its diff addresses the finding.

**Mixed decisions in one thread**: a single finding can end up with more than one decision, for example the reviewer's main point fixed and a secondary suggestion left by a trigger-comment policy, or part of the change fixed and the rest deferred.

- When the parts are separate problems, split the thread as step 2.5 describes and give each finding its own decision.
- Otherwise keep one finding, and record a decision for each part in the analysis ("Part 1: FIX NOW in `abc1234`; part 2: SKIP, by the policy in <comment URL>").
- For the count per decision, count the finding under the decision of what is left undone: DEFER if any part is deferred, otherwise SKIP if any part is skipped, otherwise FIX NOW if this run fixes any part, otherwise ALREADY ADDRESSED. Name the mixed findings under the count so the reader sees both parts.
- The reply in step 7 states every part with its own evidence or reason (see pr-reply step 5f). The thread is resolved unless one part is a DEFER without a tracking URL. The findings of a split thread are replied to and resolved the same way, as one thread.
- When an earlier reply already reports mixed outcomes, carry over each part separately; a part that no longer holds is evaluated from scratch.

### For EACH review comment, analyze and report:

1. **What the issue is**: Clearly describe the problem or suggestion
2. **Reviewer's category**: The reviewer's label as written, and the category it maps onto (🔴 critical, ⚠️ issue, 💡 suggestion, or unlabeled)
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
5. **Your decision**: Fix now / Already addressed (with the fix commit or the code location) / Defer to Task X or Issue #N / Defer with a new Issue / Skip entirely
6. **Reasoning**: Explain WHY based on the assessment above (never cite the category as a reason)

Read [evaluation-examples.md](references/evaluation-examples.md) for twelve example analyses in this format (fix now, defer to a task, skip a false positive, skip a scenario that cannot happen, defer with a new Issue, already addressed, an outdated thread whose problem is still at the head, a reported commit missing from the head, mixed decisions in one thread, and an outcome report checked at the head).

### Merged or closed PRs: check the base branch

For a merged or closed PR (see "Merged or closed PRs: evaluate and report only" in step 2), evaluate every finding at `pr.head_sha` as for an open PR. Their evidence stays at the head: cite the fix commit or `path:line` at `pr.head_sha` even when the head's commits are not on the base branch (a squash merge, or a base branch rewritten after the merge). Do not look for each fix commit's counterpart on the base branch; the merge commit (item 2) tells the reader which commit brought the head's changes there.

1. Fetch the base branch: `git fetch origin <pr.base_ref>`. Read its current tip (`origin/<base_ref>`), not the base the PR started from.
2. For a merged PR, always find the merge commit on the base branch, whatever the findings, for the report's "Merge commit on the base branch" line. Check that it is there: `git merge-base --is-ancestor <pr.merge_commit_sha> origin/<base_ref>`. If the base branch was rewritten after the merge, it is not: find the commit that took its place with `bash "<absolute-path-to-this-skill>/scripts/find-replacement-commit.sh" <pr.merge_commit_sha> origin/<base_ref>` (when it reports `old.exists: false`, try `git fetch origin <pr.merge_commit_sha>` first) and use its `match`. The script matches on the diff against the first parent, then on subject and author date; it does not use a time window, because a rewrite changes committer dates, so there is no tolerance to choose. If `match` is null, report the merge commit as not found.

Then check the base branch only for the findings still needing a fix there (FIX NOW, or DEFER without an existing Issue or task); ALREADY ADDRESSED and SKIP at the head need no check on the base branch:

3. Find the code the finding points at on the base branch the same way as for an outdated thread ("Outdated threads", item 2): the file may have moved or changed since.
4. For a merged PR, look for commits that touched it after the merge: `git log <merge commit>..origin/<base_ref> -- <path>`, starting at the merge commit found in item 2. If one of them fixed the finding, it needs no proposal; name that commit in the report. If item 2 found no merge commit, skip this item and rely on the code at the base tip (item 6); say so in the report.
5. For a closed PR that was not merged, its changes never reached the base branch. Propose a finding only when the problem exists on the base branch on its own (code the PR did not add); otherwise report it as not applicable.
6. If the problem is still there, write the proposal with the place: `path:line` at `origin/<base_ref>`, and the SHA it pointed at when you read it (`git rev-parse origin/<base_ref>`).

### Present your analysis BEFORE making changes

After evaluating all comments, present your complete analysis to the user with:
- **Count summary**: "Evaluated X findings: Y critical, Z issues, W suggestions, U unlabeled, C CI failures" (mapped as in "Mapping a reviewer's severity onto the category"); also give the number per decision (FIX NOW, ALREADY ADDRESSED, DEFER, SKIP). Use the "Count summary" template in [report-templates.md](references/report-templates.md). X counts each finding once:
  - Included: inline threads (resolved or not, outdated or not), the extra findings of split threads, replies raising a new finding, findings that appear only in a summary or a general comment classified as review feedback (including the ones filled in from earlier summaries), and CI failures evaluated as findings
  - Not included: duplicates of inline comments (they are counted through the inline thread), the summaries and general comments themselves (only the findings in them count), findings recorded as "omitted, not identified" or never posted, praise, and every comment not evaluated (trigger commands, policies, outcome reports, notices, conversation)
  - Both breakdowns add up to X: Y + Z + W + U + C = X, and the four decisions add up to X
- Summary table of all issues with your decisions
- Which fixes you'll implement
- Which you'll defer or skip and why, and the Issues you propose to create

**Verification before proceeding**:
- Confirm: "I have evaluated all [count] inline threads ([count] resolved, [count] extra findings from split threads) and [count] replies raising new findings, [count] review summaries, [count] general comments classified as review feedback ([count] not evaluated), [count] findings that appear only in summaries ([count] filled in from earlier summaries), and [count] CI failures, as verified in step 2.5"
- If counts don't match, stop and go back to retrieve missing comments

For a merged or closed PR, stop here and go to step 8 (see "Merged or closed PRs: evaluate and report only" in step 2). Otherwise, **ask the user to confirm the decisions with the question tool before proceeding with fixes** (`AskUserQuestion` in Claude Code; see [runtime.md](../../references/runtime.md)). Text written earlier in the same turn may not be shown while the question is open, so put the count summary, each finding's proposed decision, and the Issues you propose to create in the question and the option descriptions. Do not end the turn with a question in prose.

## 3.5. Propose preventive updates

For each comment decided **FIX NOW** in step 3, assess whether a project rule / skill / doc update could prevent the same mistake from recurring on future edits.

- Only **FIX NOW** comments are considered. **SKIP** = false positive, **DEFER** = planned work — neither implies a recurring pattern worth preventing. Exclude both.
- Propose an entry only when **all three** are true. If any of the three is "no", skip that comment:
  1. The fix revealed a **non-obvious fact** (config schema, library quirk, framework default, project convention).
  2. The same oversight would **plausibly recur** when editing a similar file or pattern.
  3. There is a **concise rule** that would have steered the AI away from the mistake.
- Pick the location that best matches the nature of the rule, using the host-specific destinations in [runtime.md](../../references/runtime.md). The `.claude/` locations below apply to Claude Code; in Codex, use `AGENTS.md` or `.agents/skills/<name>/SKILL.md`:
  - `.claude/rules/*.md` — reference knowledge loaded automatically via globs (use when the rule applies to a specific file pattern)
  - `.claude/skills/*.md` — workflow / procedure that can be invoked (use when the rule is a multi-step process)
  - `CLAUDE.md` — project-wide always-on guidance (use sparingly; only for rules that apply everywhere)
  - `AGENTS.md` — shared project guidance for Codex and other agents; also use it when CLAUDE.md imports it
  - Other project-specific standards files (e.g. `CONTRIBUTING.md`, style guides)
- Present a table of all proposed entries, or the "No preventive updates identified." report when none qualify, using the "Preventive Update Proposals" templates in [report-templates.md](references/report-templates.md). Then proceed to step 4.
- Ask the user **per-row** whether to add each proposal with the question tool, the same way as the decision in step 3: **ADD** (include this preventive update) or **SKIP** (don't add this entry).
- Proposed updates MUST be **concise and specific**, not generic best-practice dumps. If the rule cannot be expressed in 1–3 sentences, it is too vague to be useful.
- Approved entries land as **separate commits** scoped `docs(claude): ...` (or the project equivalent, e.g. `docs(rules): ...`). Do NOT bundle preventive updates with code fixes — they belong to different concerns and reviewers may want to evaluate them independently.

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

After the push, report the outcome of every finding evaluated in step 3 back on the PR. Replies and resolves are visible to others, so confirm the full list of reply texts with the question tool before posting anything; when there is nothing to post or resolve, there is nothing to confirm (pr-reply step 4).

Both parts below follow the [pr-reply skill](../pr-reply/SKILL.md), starting at its step 3. That step fetches once more, because replies, comments, and re-reviews may have arrived after this run's retrieval, and compares the result with this run's `summary.json` (keep its path) to read only what changed. It is the only fetch pr-reply makes; it does not repeat this run's evaluation.

### Inline comment threads

Reply to each evaluated inline comment thread with its decision and then resolve it by following steps 3–6 of the [pr-reply skill](../pr-reply/SKILL.md), using the evaluation from step 3 of this run. Threads you did not fix in this run (ALREADY ADDRESSED with its fix commit or code location, SKIP, and DEFER with the URL of the Issue or task that tracks it) are resolved too, after a reply that gives the evidence or the reason. A DEFER without such a URL (step 3, rule 4) gets a reply with the reason but stays unresolved, and goes into the step 8 report. Do not reply again to threads that already have a reply reporting this evaluation's outcome (see "Check for existing replies"); resolve them if they are still unresolved, except a DEFER without a tracking URL. A thread whose only replies are questions or acknowledgments still gets the outcome reply. Threads that were already resolved get a reply only when this run fixed them, or when their earlier reply has to be reported again; they stay resolved (see "Resolved threads" in step 3).

### Findings without an inline thread

Review summaries, general comments, and CI failures have no reply thread and cannot be resolved. Report the outcome of every finding that appears only in a summary or a general comment, and of every CI failure evaluated as a finding (counted in step 2.5), including the ones you did not fix, in **a single PR comment** by following step 5e of the [pr-reply skill](../pr-reply/SKILL.md). That step leaves out outcomes already on the PR, whoever reported them (see "Checking a reported outcome" in step 3), so rerunning pr-check, or running pr-reply after it, does not post them again. Confirm the comment body with the question tool before posting, together with the thread replies.

## 8. Final report

Fill in the "Final report" template in [report-templates.md](references/report-templates.md). Report to the user what was fixed (with commit SHAs), what was already addressed (with the fix commit or code location), what was skipped and why, and what was deferred with its Issue or task URL. List separately every deferred finding without an Issue (step 3, rule 4), with its thread URL (left unresolved), the reason it was deferred, and why no Issue was created, so that nothing deferred is left untracked.

Also report:

- CI: failed checks not evaluated because the failure was transient or in the infrastructure, with each check's URL and the cause you read in the log (propose a rerun; do not rerun), and checks still pending.
- How you counted the findings filled in from earlier summaries (step 2.5), and the policies from trigger comments, followed or not applied, with their URLs (step 3, "Policies in trigger comments").
- For an open PR: decisions on threads that were already resolved and were not replied to (step 3, "Resolved threads").
- Approvals and change requests and the head each was given on (step 2, "Approvals and change requests: on which head?"); for an open PR, the re-reviews you propose to ask for.
- Reported commits not in the head, and what you cited instead (step 3, "When a reported commit is not in the head"). List every one you checked, including those you did not need as evidence: step 7 reports those outcomes again.
- For a merged or closed PR (step 2): the evaluation only, whether each review bot reviewed the final head, and the findings that still need a fix as proposals for an Issue or a new PR, each with the place on the base branch and the SHA you read. Findings fixed on the base branch after the merge are listed with that commit. Nothing was changed or posted.
