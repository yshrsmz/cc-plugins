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
```
