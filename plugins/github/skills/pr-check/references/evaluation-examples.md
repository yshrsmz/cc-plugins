# Example analyses for pr-check step 3

Each example follows the analysis format in step 3 of [SKILL.md](../SKILL.md). The decision comes from the assessment, never from the reviewer's category.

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

## Review Comment #8: Retry loop never gives up on a 4xx response (on an older commit)
- **Category**: ⚠️ Issue
- **Impact**: N/A - already fixed at the head. The comment was made on `1a2b3c4`; `git log 1a2b3c4..<head> -- src/client.py` shows `5d6e7f8` "fix(client): stop retrying on 4xx", whose diff returns early for 4xx in the same loop
- **Cost**: N/A - nothing left to change
- **Alignment**: N/A
- **Future task**: N/A
- **Decision**: ✔️ ALREADY ADDRESSED in `5d6e7f8`
- **Reasoning**: The finding was valid for the commit it was made on, and the fix commit is in the head and covers it; the reply cites the commit so the reviewer can check it

## Review Comment #9: Unescaped value in a shell command (outdated thread)
- **Category**: 「中」 → ⚠️ Issue
- **Impact**: High - the thread is outdated (`head_line: null`), but `git show 1a2b3c4:scripts/run.sh` shows the unquoted `$name` at `original_line` 12, and the same line moved to `scripts/run.sh:30` at the head, still unquoted; no commit in `git log 1a2b3c4..<head> -- scripts/run.sh` touches it
- **Cost**: Low - quote the variable
- **Alignment**: Follows the project's shell rules
- **Future task**: No
- **Decision**: ✅ FIX NOW
- **Reasoning**: Outdated only means the surrounding lines changed; the problem is still at `scripts/run.sh:30` at the head, so the thread is evaluated and fixed like any other

## Review Comment #10: Cache key ignores the locale (resolved; the reply names a commit missing from the head)
- **Category**: ⚠️ Issue
- **Impact**: N/A - already fixed at the head. worker-agent replied "Fixed in `3c4d5e6`", but `git merge-base --is-ancestor 3c4d5e6 <head>` fails: the branch was rebased after the reply. `git log --format='%h %s' 1a2b3c4..<head> -- src/cache.py` shows `7f8a9b0` "fix(cache): include the locale in the key", with the same patch id as `3c4d5e6`
- **Cost**: N/A - nothing left to change
- **Alignment**: N/A
- **Future task**: N/A
- **Decision**: ✔️ ALREADY ADDRESSED in `7f8a9b0` (reported earlier as `3c4d5e6`, which is not in the head)
- **Reasoning**: The fix is in the head under a new SHA; the analysis and the report cite `7f8a9b0` and note that the reported SHA is missing, so nobody looks for a commit that no longer exists

## Review Comment #11: Off-by-one in the last page, and add a regression test for it (mixed decisions)
- **Category**: 「中」 → ⚠️ Issue
- **Impact**: Part 1 (the off-by-one) High - the last item of every page is dropped; part 2 (the test) Medium - keeps it from coming back
- **Cost**: Part 1 Low; part 2 Medium - the pagination tests need a fixture that a later task adds
- **Alignment**: Follows the project's testing rules
- **Future task**: Part 2: yes - task 5.1 "Add the pagination fixture and tests" in the change's tasks.md
- **Decision**: Part 1 ✅ FIX NOW; part 2 ⏭️ DEFER to task 5.1. Counted under DEFER, listed as a mixed finding
- **Reasoning**: The test belongs to the same problem as the fix, so the thread stays one finding rather than being split. The reply states both parts: the fix commit for part 1 and the task link for part 2. The thread is resolved, since the deferred part has a tracking URL

## Review Comment #12: Retry loop has no upper bound (only in a summary; an outcome report says it was fixed)
- **Category**: 「低」 → 💡 Suggestion
- **Impact**: N/A - already fixed at the head. worker-agent's result comment says "fixed all low-severity findings of the latest summary in `5d6e7f8`". `git merge-base --is-ancestor 5d6e7f8 <head>` succeeds, and `src/retry.py:18` at the head stops after `MAX_ATTEMPTS`; the diff of `5d6e7f8` was not read, since the code at the head settles it
- **Cost**: N/A - nothing left to change
- **Alignment**: N/A
- **Future task**: N/A
- **Decision**: ✔️ ALREADY ADDRESSED at `src/retry.py:18` (reported earlier: <comment URL>)
- **Reasoning**: The code at the head is enough evidence, so the analysis cites the place rather than a commit whose diff was not read. The report states a commit that is in the head and nothing in it is wrong, so it counts as already reported: step 7 does not post this finding again, even though another account wrote the report
```
