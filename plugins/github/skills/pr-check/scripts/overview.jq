# summarize-pr-review-data.sh の出力から本文を落とし、件数・一覧・判定の材料だけを残す。
# 出力が大きい PR で、全体を読む前に何がどこにあるかを掴むためのもの。本文は id を指定して別に読む。
#
# 実行: jq -f overview.jq <summary.json>
#
# 本文の代わりに、先頭の 1 行（HTML コメントと空行を除く。160 文字まで）と文字数を載せる。
# 件数は summarize の値をそのまま写す。ここで数え直さない。

def first_line:
  (. // "")
  | gsub("<!--[\\s\\S]*?-->"; "")
  | [splits("\n") | select(test("\\S"))]
  | (first // "")
  | gsub("^\\s+|\\s+$"; "")
  | .[0:160];

def chars: (. // "") | length;

def review_entry: {id, author, reviewer, submitted_at, state, commit_id, inline_root_ids, body_chars: (.body | chars), first_line: (.body | first_line)};

{
  pr,
  viewer,
  ci: {
    head_sha: .ci.head_sha,
    count: .ci.count,
    by_result: .ci.by_result,
    not_passing: [.ci.items[] | select(.result == "fail" or .result == "cancel" or .result == "pending") | {name, kind, id, app, result, url}]
  },
  participants,
  review_states,
  inline_comments: {
    count: .inline_comments.count,
    root_count: .inline_comments.root_count,
    reviewers: .inline_comments.reviewers,
    by_reviewer: .inline_comments.by_reviewer,
    github_actions_count: .inline_comments.github_actions_count,
    edited_count: (.inline_comments.edited | length)
  },
  threads: [.threads[] | {
    thread_id,
    root_comment_id,
    root_reviewer,
    path,
    head_line,
    original_line,
    side,
    head_start_line,
    original_start_line,
    original_commit_id,
    review_id,
    is_resolved,
    is_outdated,
    reply_count: (.replies | length),
    reply_authors: ([.replies[] | .author] | unique),
    comments_truncated,
    body_chars: (.root_body | chars),
    first_line: (.root_body | first_line)
  }],
  reviews: {
    count: .reviews.count,
    reviewers: .reviews.reviewers,
    items: [.reviews.items[] | review_entry],
    earlier: [.reviews.earlier[] | review_entry]
  },
  issue_comments: {
    count: .issue_comments.count,
    authors: .issue_comments.authors,
    items: [.issue_comments.items[] | {
      id, author, reviewer, created_at, updated_at, edit_delay_seconds,
      by_viewer, looks_like_trigger, trigger_with_text, url,
      body_chars: (.body | chars),
      first_line: (.body | first_line)
    }]
  },
  re_review: {
    head_sha: .re_review.head_sha,
    labels: .re_review.labels,
    requested_at: .re_review.requested_at,
    requested_at_source: .re_review.requested_at_source,
    bots: [.re_review.bots[] | {
      author, logins, commit_check, last_reviewed_commit, review_commit_check, review_commit_ids, sha_check, reviewed_shas,
      latest: (.summaries[0] | {source, id, updated_at, edited, edit_delay_seconds, after_request})
    }]
  }
}
