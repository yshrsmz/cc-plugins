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

- **Decision**: FIX NOW / SKIP / DEFER
- **File path and line number**
- **Author**
- **Comment body** (for matching)
- **What was fixed** (for FIX NOW items)
- **Commit hash** that addressed the fix (for FIX NOW items)
- **Skip/Defer reason** (for SKIP/DEFER items)
- **Issue or task URL** that tracks the follow-up (for DEFER items)

Also collect the findings that appear only in a review summary or in a bot's general comment (counted in pr-check step 2.5), with the summary each came from (reviewer and heading) and the same fields as above.

**CRITICAL**: If `pr-check` results are NOT found in the current conversation, STOP and ask the user to either:
1. Run `pr-check` first, or
2. Provide the evaluation details manually

## 3. Fetch review threads with IDs - MANDATORY EXECUTION

You MUST fetch review threads to obtain `comment_id` (for reply API) and `thread_node_id` (for resolve API).

### Fetch review threads via GraphQL:

```bash
gh api graphql --paginate -f query='
  query($owner: String!, $repo: String!, $pr: Int!, $cursor: String) {
    repository(owner: $owner, name: $repo) {
      pullRequest(number: $pr) {
        reviewThreads(first: 100, after: $cursor) {
          pageInfo { hasNextPage endCursor }
          nodes {
            id
            isResolved
            isOutdated
            comments(first: 1) {
              nodes {
                id
                databaseId
                body
                path
                line
                author { login }
              }
            }
          }
        }
      }
    }
  }
' -f owner='{owner}' -f repo='{repo}' -F pr={PR_NUMBER}
```

### Also fetch inline comments with IDs (for reply API):

```bash
gh api repos/{owner}/{repo}/pulls/{PR_NUMBER}/comments --paginate --jq '
  [.[] | select(has("minimized_reason") | not)]
  | .[]
  | {id, node_id, in_reply_to_id, path, line: (.line // .original_line), author: .user.login, body: .body[0:100]}
'
```

### Check for existing replies

A comment with a non-null `in_reply_to_id` is a reply in the thread of that comment. If a thread already has a reply that reports the outcome of this evaluation (for example from an earlier run), do not reply to it again; mark it as already replied in the plan. If that thread is still unresolved, resolve it without a new reply, unless it is a DEFER without an Issue or task URL, which stays unresolved.

## 4. Map evaluation results to threads

For each comment evaluated in `pr-check`, match it to its corresponding review thread using file path, line number, author, and comment body.

### Present the mapping as a table:

```
## Reply Plan

| # | File | Line | Author | Decision | Commit | Action |
|---|------|------|--------|----------|--------|--------|
| 1 | path/to/file.kt | 42 | reviewer1 | FIX NOW | abc1234 | Reply + Resolve |
| 2 | path/to/file.kt | 100 | reviewer1 | SKIP | - | Reply + Resolve |
| 3 | path/to/other.kt | 15 | reviewer2 | DEFER (#123) | - | Reply + Resolve |
| 4 | path/to/other.kt | 30 | reviewer2 | DEFER (no Issue) | - | Reply only (left unresolved) |
| 5 | (summary) reviewer-bot: "Heading" | - | reviewer-bot | SKIP | - | PR comment |
```

### Verify before proceeding:

- [ ] All FIX NOW comments are mapped to a commit hash
- [ ] All threads have valid thread IDs for resolve operations
- [ ] Already-resolved threads are identified (will be skipped), and threads that already have a reply are identified (no new reply; resolve only if still unresolved and not a DEFER without an Issue or task URL)
- [ ] Every DEFER item has an Issue or task URL, or is listed as deferred without an Issue for the summary
- [ ] Comment count matches the pr-check evaluation count

**Ask the user to confirm with the question tool before proceeding** (`AskUserQuestion` in Claude Code; see [runtime.md](../../references/runtime.md)). Put the replies to be posted, the threads to be resolved, and the PR comment for summary-only findings in the question, because text written earlier in the same turn may not be shown while it is open. Do not end the turn with a question in prose.

## 5. Execute replies and resolve - MANDATORY EXECUTION

Process each comment one at a time based on its decision.

Every evaluated thread gets a reply that states the decision. It is then resolved, whether or not it was fixed, with one exception: a DEFER without an Issue or task URL stays unresolved, because the open thread is the only place the follow-up remains visible. The reply carries the reasoning, so a reviewer who disagrees can still answer in the thread or reopen it.

### a. FIX NOW — Reply:

```bash
gh api repos/{owner}/{repo}/pulls/{PR_NUMBER}/comments/{comment_id}/replies \
  -f body='Fixed in {commit_short_hash}.

{1-line summary of what was fixed}'
```

### b. SKIP — Reply with reason:

```bash
gh api repos/{owner}/{repo}/pulls/{PR_NUMBER}/comments/{comment_id}/replies \
  -f body='Skipped: {reason why this was skipped}'
```

### c. DEFER — Reply with reason and tracking URL:

```bash
gh api repos/{owner}/{repo}/pulls/{PR_NUMBER}/comments/{comment_id}/replies \
  -f body='Deferred: {reason}. Tracked in {Issue or task URL}.'
```

If the finding has no Issue or task URL (one could not be created, or creating one needed a judgment call), write the reason without the "Tracked in" sentence, do not resolve the thread, and list the finding under "Deferred without an Issue" in the summary.

### d. Resolve the thread (after a, b, or c with a tracking URL):

```bash
gh api graphql -f query='
  mutation($threadId: ID!) {
    resolveReviewThread(input: {threadId: $threadId}) {
      thread { isResolved }
    }
  }
' -f threadId='{thread_node_id}'
```

### e. Findings that appear only in a summary — one PR comment:

Summaries have no reply thread and cannot be resolved, so report the outcome of every summary-only finding in a single PR comment, including the ones that were not fixed. For each finding, name the summary (reviewer and heading) and write what the rules below prescribe for its decision. Skip this when there are no summary-only findings.

```bash
gh pr comment {PR_NUMBER} --body-file <file containing the comment>
```

### Rules:

- **FIX NOW**: Reply with commit hash and fix summary, then resolve the thread
- **SKIP**: Reply with skip reason, then resolve the thread
- **DEFER with a tracking URL**: Reply with defer reason and the URL of the Issue or task that tracks it, then resolve the thread. Never reply only "will fix in a separate PR"
- **DEFER without a tracking URL**: Reply with defer reason and why no Issue was created. Do NOT resolve; list it under "Deferred without an Issue"
- **Already resolved**: Skip entirely (note in summary)
- **Already replied**: Do not reply again; resolve the thread if it is still unresolved, except a DEFER without a tracking URL (note in summary)
- **Execution order**: Process one comment at a time (reply first, then resolve unless it is a DEFER without a tracking URL)
- **Error handling**: Report failures but continue with remaining comments

## 6. Summary

After all operations complete, present a summary:

```
## Reply & Resolve Summary

- Replied and resolved: X comments (FIX NOW: A, SKIP: B, DEFER with a tracking URL: C)
- Replied and left unresolved: U comments (DEFER without a tracking URL)
- Already replied, resolved without a new reply: Y comments
- Already resolved: Z comments (skipped)
- Summary-only findings reported in a PR comment: V findings
- Failed: W comments (list details if any)

### Deferred without an Issue (threads left unresolved)
- [finding] - [thread URL] - [why it was deferred] - [why no Issue was created]
```

List every deferred finding that has no Issue or task URL under "Deferred without an Issue", or write "none". Each inline one is a thread you left unresolved, so the count matches "Replied and left unresolved"; summary-only ones have no thread and are listed without a thread URL.
