---
name: pr-reply
description: >-
  pr-check スキルの評価結果に基づき、各 PR レビューコメントに返信してスレッドを解決する。同じ会話で pr-check 実行後に使用する。
argument-hint: "[PR number]"
disable-model-invocation: true
---

Before executing, read the [Claude Code / Codex runtime instructions](../../references/runtime.md).

# PR Reply

Reply to review comments with fix details and resolve threads. Run this in the same conversation AFTER `pr-check` has been executed and fixes have been committed and pushed.

## 1. Identify the PR

If you don't understand which PR you should look into, ask user first.

## 2. Collect pr-check evaluation results from conversation context

Review the conversation history to find the `pr-check` evaluation results. Extract the following for each evaluated comment:

- **Decision**: FIX NOW / ALREADY ADDRESSED / SKIP / DEFER
- **File path and line number**
- **Author**
- **Comment body** (for matching)
- **What was fixed** (for FIX NOW items)
- **Commit hash** that addressed the fix (for FIX NOW items)
- **Evidence** that the head already fixes it: the fix commit or the code location (for ALREADY ADDRESSED items)
- **Skip/Defer reason** (for SKIP/DEFER items)
- **Issue or task URL** that tracks the follow-up (for DEFER items)
- **Parts** with their own decisions and the fields above, for a finding with mixed decisions (pr-check step 3, "Mixed decisions in one thread"), and the decision it is counted under

Also collect the findings that have no inline thread (counted in pr-check step 2.5): those listed only in a review summary (including the ones filled in from earlier summaries), those in any general comment classified as review feedback, whether a bot or a human wrote it, and the CI failures evaluated as findings. Record the comment each came from (author and heading, or a short quote for a comment without headings) and the same fields as above.

**CRITICAL**: If `pr-check` results are NOT found in the current conversation, STOP and ask the user to either:
1. Run `pr-check` first, or
2. Provide the evaluation details manually

## 3. Fetch review threads with IDs - MANDATORY EXECUTION

You MUST fetch review threads to obtain `comment_id` (for reply API) and `thread_node_id` (for resolve API), and to see what was posted after pr-check retrieved the comments.

Fetch here even when pr-check ran earlier in this conversation (pr-check step 7 enters this skill at this step). Its `summary.json` was retrieved before the fixes were pushed and the replies confirmed, and replies, comments, and re-reviews may have been posted since; the checks for existing replies below and in 5e need that later state. Fetch only once: step 5e reads this fetch instead of fetching again.

Run the pr-check scripts. The block writes to a new directory; if it runs in the same shell as pr-check's retrieval, note the path of pr-check's `summary.json` first, since `out` is set again. Resolve `../pr-check/scripts/` to an absolute path from the absolute path of this SKILL.md (the installed skill the host loaded), not relative to the target repository's working directory. For GitHub Enterprise, prefix both commands with `GH_HOST=<host>`:

```bash
out="$(mktemp -d)"
bash "<absolute-path-to-pr-check>/scripts/fetch-pr-review-data.sh" {owner} {repo} {PR_NUMBER} \
  | bash "<absolute-path-to-pr-check>/scripts/summarize-pr-review-data.sh" > "$out/summary.json" \
  && jq -f "<absolute-path-to-pr-check>/scripts/overview.jq" "$out/summary.json" > "$out/overview.json"
```

If the pipeline exits non-zero, the fetch failed; stop and report the error. The overview leaves out the bodies; read them from `summary.json` by id as "Read a large output through the overview" in pr-check step 2 describes. Use these keys of `summary.json`:

- `threads[]`: every review thread (all pages), with `thread_id` (the `thread_node_id` for the resolve API), `root_comment_id` (the `comment_id` for the reply API), `is_resolved`, `is_outdated`, `path`, `line`, `root_author` (the same login as `author` in `inline_comments.items[]`), `root_body`, and the `replies` in the thread
- `inline_comments.items[]`: the inline comments that are not minimized, with `id`, `node_id`, `in_reply_to_id`, `thread_id`, `path`, `line`, `author`, and `body`

Then list what was posted or edited since pr-check's retrieval, comparing by id with pr-check's `summary.json` (the file pr-check step 2 wrote):

```bash
jq -n --slurpfile old "<pr-check summary.json>" --slurpfile new "$out/summary.json" \
  -f "<absolute-path-to-pr-check>/scripts/changes-since.jq" > "$out/changes.json"
```

`changes.json` has `issue_comments` and `inline_comments` (each `new` or `edited`, with `id` and `author`), `reviews` (review summaries with a body, each `new` or `edited`; an approval without a body is not listed), `threads` (new threads, and threads resolved or unresolved since), and `head` (`before`, `after`, `changed`). A comment minimized since is in neither list, as the retrieval leaves minimized comments out. Read the bodies of the new and edited comments from `$out/summary.json` by id; they are the only comments beyond pr-check's evaluation that the checks for existing replies need.

- `head.after` should be the last commit you pushed in pr-check step 6, or `head.before` when nothing was pushed. Any other head means someone else pushed after the evaluation: stop and tell the user, since the decisions may no longer hold.
- Feedback posted or edited since belongs to a review round this evaluation did not cover: a new thread, a new or edited review summary, a new or edited thread reply that raises an objection or a new finding, and a new or edited general comment that pr-check would classify as review feedback. Do not post this evaluation's outcome over it: a thread with such a reply gets no reply and is not resolved in this run, a finding that such a summary or comment raises again is left out of the PR comment in 5e, and the rest of the plan goes ahead. List the feedback in the summary and propose running pr-check again.
- If pr-check's `summary.json` is no longer available, skip only the comparison: still check `pr.head_sha` of this fetch against the head you expect (the last commit pushed in pr-check step 6, or the head pr-check evaluated), and stop if you cannot tell which that is. Then treat every general comment and thread reply as possibly new, for the checks above and for existing replies; the checks still work, at more reading.

### Check for existing replies

Use the threads and replies of this fetch, so that replies posted after pr-check's retrieval count too. A comment with a non-null `in_reply_to_id` is a reply in the thread of that comment. A thread counts as already replied only when one of its replies, by any account, reports the outcome of this evaluation: pr-check step 3 carried the outcome over from it as it was reported (see "Checking a reported outcome" there; a reply naming a fix commit that is not in the head does not count), or it states the same decision with the same fix commit, reason, or tracking URL (for example from an earlier run). A reply reporting FIX NOW whose decision is now ALREADY ADDRESSED with that same fix commit counts as the same, as in step 5e. Any other reply, such as a reviewer's follow-up question or an earlier acknowledgment, does not count, and that thread still gets the outcome reply.

Mark already-replied threads in the plan and do not reply to them again. If such a thread is still unresolved, resolve it without a new reply, unless it is a DEFER without an Issue or task URL, which stays unresolved.

## 4. Map evaluation results to threads

For each comment evaluated in `pr-check`, match it to its corresponding review thread using file path, line number, author, and comment body.

### Present the mapping as a table:

```
## Reply Plan

| # | File | Line | Author | Decision | Commit | Action |
|---|------|------|--------|----------|--------|--------|
| 1 | path/to/file.kt | 42 | reviewer1 | FIX NOW | abc1234 | Reply + Resolve |
| 2 | path/to/file.kt | 100 | reviewer1 | SKIP | - | Reply + Resolve |
| 6 | path/to/file.kt | 120 | reviewer1 | ALREADY ADDRESSED | def5678 | Reply + Resolve |
| 3 | path/to/other.kt | 15 | reviewer2 | DEFER (#123) | - | Reply + Resolve |
| 4 | path/to/other.kt | 30 | reviewer2 | DEFER (no Issue) | - | Reply only (left unresolved) |
| 7 | path/to/other.kt | 52 | reviewer2 | Mixed: FIX NOW + DEFER (#124) | ghi9012 | Reply + Resolve |
| 5 | (summary) reviewer-bot: "Heading" | - | reviewer-bot | SKIP | - | PR comment |
```

### Verify before proceeding:

- [ ] All FIX NOW comments are mapped to a commit hash, and all ALREADY ADDRESSED comments to a fix commit or a code location
- [ ] All threads have valid thread IDs for resolve operations
- [ ] Already-resolved threads are identified (will be skipped, except those this run fixed, which get the fix reply, and those whose earlier reply has to be reported again, which get the current outcome), and threads that already have a reply are identified (no new reply; resolve only if still unresolved and not a DEFER without an Issue or task URL)
- [ ] Every DEFER item has an Issue or task URL, or is listed as deferred without an Issue for the summary
- [ ] Comment count matches the pr-check evaluation count

When the plan has nothing to post or resolve (every thread already replied and resolved, and no finding left for the PR comment), skip the question and go to step 6.

**Ask the user to confirm with the question tool before proceeding** (`AskUserQuestion` in Claude Code; see [runtime.md](../../references/runtime.md)). Put the replies to be posted, the threads to be resolved, and the PR comment for findings without an inline thread (after leaving out outcomes already reported) in the question, because text written earlier in the same turn may not be shown while it is open. Do not end the turn with a question in prose.

## 5. Execute replies and resolve - MANDATORY EXECUTION

Process each comment one at a time based on its decision.

Every evaluated thread gets a reply that states the decision. It is then resolved, whether or not it was fixed, with one exception: a DEFER without an Issue or task URL stays unresolved, because the open thread is the only place the follow-up remains visible. The reply carries the reasoning, so a reviewer who disagrees can still answer in the thread or reopen it.

A reason or summary can quote the reviewer's text, so write each reply body, and the PR comment in e, to a file as "Text passed to commands" in [runtime.md](../../references/runtime.md) describes, and pass the file to `gh`.

### a. FIX NOW — Reply:

Body:

```
Fixed in {commit_short_hash}.

{1-line summary of what was fixed}
```

```bash
gh api repos/{owner}/{repo}/pulls/{PR_NUMBER}/comments/{comment_id}/replies -F body=@<file containing the reply>
```

### a2. ALREADY ADDRESSED — Reply with the evidence:

Body: `Already addressed in {commit_short_hash}.` followed by a 1-line summary of how that commit fixes it, or, when no single commit fixed it, `Already addressed at the head: {path}:{line} {1-line summary}.` Posted with the same command as a.

### b. SKIP — Reply with reason:

Body: `Skipped: {reason why this was skipped}`, posted with the same command as a.

### c. DEFER — Reply with reason and tracking URL:

Body: `Deferred: {reason}. Tracked in {Issue or task URL}.`, posted with the same command as a.

If the finding has no Issue or task URL (one could not be created, or creating one needed a judgment call), write the reason without the "Tracked in" sentence, do not resolve the thread, and list the finding under "Deferred without an Issue" in the summary.

### d. Resolve the thread (after a, a2, b, or c with a tracking URL):

```bash
gh api graphql -f query='
  mutation($threadId: ID!) {
    resolveReviewThread(input: {threadId: $threadId}) {
      thread { isResolved }
    }
  }
' -f threadId='{thread_node_id}'
```

### e. Findings without an inline thread — one PR comment:

Summaries and general comments have no reply thread and cannot be resolved, so report the outcome of every finding collected in step 2 without an inline thread in a single PR comment, including the ones that were not fixed. For each finding, name the comment it came from (author and heading) and write what the rules below prescribe for its decision. For a finding with mixed decisions, write each part as in f.

Before writing the comment, check whether an outcome is already on the PR, so that rerunning this skill or running it after pr-check does not post the same report twice. Two kinds of general comments count, whoever posted them:

- An outcome report that pr-check step 3 carried the finding's outcome over from as it was reported (see "Checking a reported outcome" there). A report that names no commit counts when the decision it states holds. A report naming a fix commit that is not in the head does not count, so the finding is reported again with the commit or place that is in the head.
- A comment posted or edited since pr-check retrieved the comments, such as this step's own comment from an earlier run: the `issue_comments` entries of `changes.json` from step 3 (read each `body` from step 3's `summary.json` by id; `by_viewer: true` marks the ones from the account you are using). One counts when it reports the same decision and the same fix commit, reason, or tracking URL.

Leave out every finding whose outcome one of those comments already reports. A finding reported as FIX NOW whose decision is now ALREADY ADDRESSED with that same fix commit counts as already reported (the next run sees the earlier fix as already addressed). Any other finding whose decision or details changed since then is reported again. Post only the remaining findings, and skip the comment when none remain (note the skipped findings in the summary). Skip this step entirely when there are no findings without an inline thread.

```bash
gh pr comment {PR_NUMBER} --body-file <file containing the comment>
```

### f. Mixed decisions or split findings in one thread — one reply that states every part:

A finding with mixed decisions, and the findings of a split thread (`<thread> (a)`, `(b)`, which share one thread ID), are handled as one thread: never reply to or resolve the findings of a split thread one by one, or resolving after the first one hides an untracked deferral in another. Post a single reply in the thread, with one line per part or finding in the forms of a to c (label each line `Part 1`, `Part 2`, … or `(a)`, `(b)`, …):

```
Part 1: Fixed in {commit_short_hash}. {1-line summary}
Part 2: Deferred: {reason}. Tracked in {Issue or task URL}.
```

Then resolve the thread as in d, unless one part or finding is a DEFER without a tracking URL; that thread stays unresolved and the part goes under "Deferred without an Issue". For the already-replied check, the thread counts as replied only when an earlier reply, by any account, reports every part or finding with the same decision and details (or pr-check step 3 carried every part over from it, as in step 3 of this skill), where a part reported as FIX NOW whose decision is now ALREADY ADDRESSED with that same fix commit counts as the same (as in e).

### Rules:

- **FIX NOW**: Reply with commit hash and fix summary, then resolve the thread
- **ALREADY ADDRESSED**: Reply with the fix commit or the code location, then resolve the thread
- **SKIP**: Reply with skip reason, then resolve the thread
- **DEFER with a tracking URL**: Reply with defer reason and the URL of the Issue or task that tracks it, then resolve the thread. Never reply only "will fix in a separate PR"
- **DEFER without a tracking URL**: Reply with defer reason and why no Issue was created. Do NOT resolve; list it under "Deferred without an Issue"
- **Mixed decisions and split threads**: One reply with every part or finding (f); resolve unless one of them is a DEFER without a tracking URL
- **Already resolved**: Skip entirely (note in summary), unless this run fixed it (FIX NOW), or its earlier reply has to be reported again (pr-check step 3, "Resolved threads"): then reply with the fix commit or the current outcome and leave it resolved
- **Already replied**: Do not reply again; resolve the thread if it is still unresolved, except a DEFER without a tracking URL (note in summary)
- **Execution order**: Process one comment at a time (reply first, then resolve unless it is a DEFER without a tracking URL)
- **Error handling**: Report failures but continue with remaining comments

## 6. Summary

After all operations complete, present a summary:

```
## Reply & Resolve Summary

- Replied and resolved: X comments (FIX NOW: A, ALREADY ADDRESSED: D, SKIP: B, DEFER with a tracking URL: C; mixed decisions are counted under the decision pr-check counted them under, and listed: [finding - parts / none])
- Replied and left unresolved: U comments (DEFER without a tracking URL)
- Already replied, resolved without a new reply: Y comments
- Already resolved: Z comments (skipped; replied with the fix commit because this run fixed them: F; replied again because the earlier reply had to be reported again: G)
- Findings without an inline thread reported in a PR comment: V findings (already reported earlier, not posted again: R)
- Posted or edited after pr-check's retrieval and not covered by this evaluation: [new threads, new or edited review summaries, objections and new findings in replies and general comments, with URLs and the threads left without a reply; propose running pr-check again / none]
- Failed: W comments (list details if any)

### Deferred without an Issue (threads left unresolved)
- [finding] - [thread URL] - [why it was deferred] - [why no Issue was created]
```

List every deferred finding that has no Issue or task URL under "Deferred without an Issue", or write "none". Each inline one is a thread you left unresolved, so the count matches "Replied and left unresolved"; findings without an inline thread have none and are listed without a thread URL.
