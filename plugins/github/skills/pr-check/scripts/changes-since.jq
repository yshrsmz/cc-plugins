# summarize-pr-review-data.sh の出力を 2 つ比べ、前の取得の後に投稿・編集されたものを返す。
# pr-check の取得の後に、pr-reply が取り直したときに使う。新しいもの・編集されたものだけを読めば足りる。
#
# 実行: jq -n --slurpfile old <前の summary.json> --slurpfile new <後の summary.json> -f changes-since.jq
#
# id で突き合わせるので、手元の時計と GitHub の時刻のずれに左右されない。
#   issue_comments  … 一般コメント。change は new（前に無い id）か edited（updated_at が変わった）
#   inline_comments … インラインコメント（返信を含む）。change は new か edited
#   reviews         … 前に無いレビューのサマリー（本文のあるもの。レビューは編集の時刻を持たない。本文の無い承認は出ない）
#   threads         … 前に無いスレッド（new）と、resolve の状態が変わったスレッド（resolved / unresolved）
#   head            … 前後の head の SHA と、変わったか
# minimized のコメントは summarize が除くので、前の取得の後に minimized にされたものはどこにも出ない。

($old[0]) as $o
| ($new[0]) as $n
| def by_id(f): [f | {key: (.id | tostring), value: .}] | from_entries;
  def changes(f; fields):
    by_id($o | f) as $before
    | [$n | f
       | ($before[.id | tostring]) as $b
       | if $b == null then . + {change: "new"}
         elif $b.updated_at != .updated_at then . + {change: "edited"}
         else empty end
       | fields + {change}];
  ([$o.threads[] | {key: .thread_id, value: .is_resolved}] | from_entries) as $resolved_before
  | {
      head: {before: $o.pr.head_sha, after: $n.pr.head_sha, changed: ($o.pr.head_sha != $n.pr.head_sha)},
      issue_comments: changes(.issue_comments.items[]; {id, author, url, by_viewer, created_at, updated_at}),
      inline_comments: changes(.inline_comments.items[]; {id, author, thread_id, in_reply_to_id, path, created_at, updated_at}),
      reviews: (by_id($o | .reviews.items[], .reviews.earlier[]) as $before
                | [$n | .reviews.items[], .reviews.earlier[]
                   | select($before[.id | tostring] == null)
                   | {id, author, reviewer, state, commit_id, submitted_at}]),
      threads: [$n.threads[]
                | ($resolved_before[.thread_id]) as $b
                | if $b == null then {thread_id, change: "new"}
                  elif $b != .is_resolved then {thread_id, change: (if .is_resolved then "resolved" else "unresolved" end)}
                  else empty end]
    }
