# fetch-pr-review-data.sh の出力を、pr-check / pr-reply が読む形に整える。
# 呼び出しは summarize-pr-review-data.sh から。引数:
#   $labels       … ボットがサマリーに書く「レビューしたコミット」のラベルの配列
#   $requested_at … 最新の再レビュー依頼の時刻（空文字なら一般コメントから候補を拾う）
#
# 分類（一般コメントがレビュー指摘か通知か）や、サマリーにある指摘の数え上げはしない。
# それは SKILL.md の手順でモデルが判断する。ここは材料と機械的に決まる値だけを返す。

def ts: fromdateiso8601;

def edit_delay:
  if .created_at == null or .updated_at == null then null
  else (.updated_at | ts) - (.created_at | ts) end;

def has_body: (.body // "") != "";

# 自分の pending review は本文があっても submitted_at が null で、他の人には見えない。
# 集計にも再レビュー判定にも入れない。
def submitted: .submitted_at != null and (.state // "") != "PENDING";

# 削除されたアカウントのコメントは user が null になる。GitHub の画面と同じく ghost と呼ぶ。
def login: .user.login // "ghost";

def is_bot: (.user.type // "") == "Bot" or (login | endswith("[bot]"));

# 同じボットが場所によって別の login で現れるものを、1 つのレビュアー名に束ねる。
# Copilot はインラインコメントでは `Copilot`、レビューでは `copilot-pull-request-reviewer[bot]` になる。
# レビュアー別の件数と再レビューの判定は、この名前（reviewer）で数える。author は API の login のまま残す。
def reviewer_aliases: {"Copilot": "copilot-pull-request-reviewer[bot]"};
def reviewer_of: . as $l | reviewer_aliases[$l] // $l;
def reviewer: login | reviewer_of;

def regex_escape: gsub("(?<c>[\\\\.^$|?*+()\\[\\]{}])"; "\\\(.c)");

# サマリー本文から「レビューしたコミット」を取り出す。次の順に試す。
#   - ラベルの直後の SHA。`<label>: `<sha>``（バッククォート）か `<label>: ... commit/<sha>`（URL）
#   - HTML コメントの `reviewed=<sha>`（同じコメントにある `head=<sha>` などは拾わない）
# ラベルでアンカーするのは、本文の他の commit URL（関連 PR や過去の修正へのリンク）を位置で
# 拾うと、無関係な SHA を取ってどちら向きにも誤るため。バッククォートを先に試すのは、
# `.*?commit/` が同じ行の後ろにある別の commit URL まで読み進めてしまうため。
# `.*?` は最短一致。`[^)]*?` だと `fix(github): ...` のように括弧を含むコミットタイトルで外れる。
def reviewed_sha($label_re):
  ([capture("(?:" + $label_re + "):\\s*(?:`|.*?commit/)(?<sha>[0-9a-f]{7,40})")] | first | .sha)
  // ([capture("<!--[^>]*?\\breviewed=(?<sha>[0-9a-f]{7,40})")] | first | .sha)
  // null;

def tally: group_by(.) | map({key: .[0], value: length}) | from_entries;

# 1 行で、@ か / で始まるコメント。`@<bot> review` やスラッシュコマンドの候補。
# 本当に再レビューの依頼かはモデルが確かめる。
def looks_like_trigger:
  (.body // "" | gsub("^\\s+|\\s+$"; "")) as $b
  | ($b | test("\n") | not) and ($b | test("^[@/][A-Za-z0-9]"));

# 1 行目がトリガーコマンドの形で、2 行目以降にも本文があるコメント。
# `/agent run /pr-check` の後に人が方針を書いたものなど。方針として読むかはモデルが決める。
def trigger_with_text:
  (.body // "" | gsub("^\\s+|\\s+$"; "")) as $b
  | ($b | test("\n")) and ($b | test("^[@/][A-Za-z0-9]"));

# CI の結果を 5 つの区分にまとめる。
#   pending … 完了していない（check run の status が completed 以外、commit status の pending）
#   pass    … success、neutral
#   skipping… skipped
#   cancel  … cancelled
#   fail    … それ以外の結論（failure、timed_out、action_required、startup_failure、stale、error）
def ci_bucket($status; $conclusion):
  if $status != "completed" then "pending"
  elif $conclusion == "success" or $conclusion == "neutral" then "pass"
  elif $conclusion == "skipped" then "skipping"
  elif $conclusion == "cancelled" then "cancel"
  else "fail" end;

(.pr.head_sha // "") as $head
| if $head == "" then error("pr.head_sha is empty; cannot match reviewed commits against HEAD") else . end
| .viewer as $viewer
| (.pr.author // null) as $pr_author
| ($labels | map(regex_escape) | join("|")) as $label_re

# --- スレッドとインラインコメントの対応 ---
# GraphQL の author.login はボットの `[bot]` を落とす（`copilot-pull-request-reviewer`）。
# スレッドの作者は、同じコメントの REST の login（インラインコメントと同じ名前）で書く。
| ([.inline_comments[] | {key: (.id | tostring), value: .}] | from_entries) as $rest_inline
| ([.review_threads[] | .id as $tid | .isOutdated as $o | .comments.nodes[]
    | {key: (.databaseId | tostring), value: {thread_id: $tid, is_outdated: $o}}] | from_entries) as $thread_of

# --- インラインコメント（minimized を除く） ---
| [.inline_comments[] | select(has("minimized_reason") | not)] as $inline
| ($inline
   # スレッドのコメントは 100 件までしか取らない。それより後の返信は、起点（in_reply_to_id）のスレッドに属する。
   | map(($thread_of[.id | tostring] // $thread_of[(.in_reply_to_id // "") | tostring]) as $thread
     | {
       id, node_id, created_at, updated_at,
       edited: (.updated_at != .created_at),
       edit_delay_seconds: edit_delay,
       path,
       # line は head の行が無ければ original_line で埋めた値（表示と照合用）。
       # head_line は head での行で、GitHub が head の差分に位置を付けられないと null。
       # side が LEFT（削除された行へのコメント）なら line はベース側の行なので、head_line は null。
       line: (.line // .original_line),
       head_line: (if .side == "LEFT" then null else .line end),
       original_line,
       side: (.side // null),
       # 複数行への指摘の始まりの行。1 行への指摘では null。
       head_start_line: (if .start_side == "LEFT" then null else (.start_line // null) end),
       original_start_line: (.original_start_line // null),
       commit_id,
       original_commit_id,
       # 一緒に出されたレビュー（pulls/{N}/reviews の id）。サマリーとそのインラインの指摘を結び付ける。
       review_id: (.pull_request_review_id // null),
       thread_id: $thread.thread_id,
       is_outdated: $thread.is_outdated,
       author: login,
       reviewer: reviewer,
       author_type: .user.type,
       in_reply_to_id,
       via_github_actions: (.performed_via_github_app.name == "GitHub Actions"),
       body
     })
   | sort_by(.created_at) | reverse) as $inline_items

# --- レビューサマリー（本文のあるもの。レビュアーごとに最新の 1 件と、それより前のもの） ---
# 最新のサマリーが「投稿済みの指摘と同じなので再掲を省いた」として詳細を載せないことがある。
# そのときに同じレビュアーの以前のサマリーから補えるよう、古いものも earlier に残す。
# inline_root_ids は、そのレビューと一緒に出されたスレッドの起点のコメント。サマリーが指摘の見出しを
# 載せないとき、どのインラインの指摘がそのサマリーのものかをこれで決める。
| ([$inline[] | select(.in_reply_to_id == null and .pull_request_review_id != null)]
   | group_by(.pull_request_review_id)
   | map({key: (.[0].pull_request_review_id | tostring), value: (map(.id) | sort)})
   | from_entries) as $roots_by_review
| [.reviews[] | select(submitted and has_body)] as $reviews_all
| ($reviews_all
   | group_by(reviewer)
   | map(sort_by(.submitted_at) | reverse
         | map({id, submitted_at, author: login, reviewer: reviewer, author_type: .user.type, state, commit_id,
                inline_root_ids: ($roots_by_review[.id | tostring] // []), body}))) as $reviews_by_author
| ([$reviews_by_author[] | .[0]] | sort_by(.submitted_at) | reverse) as $review_items
| ([$reviews_by_author[] | .[1:][]] | sort_by(.submitted_at) | reverse) as $review_earlier

# --- 承認と変更の要求（レビュアーごとに、効いている最新の状態） ---
# GitHub と同じく、COMMENTED は状態を変えないので飛ばし、APPROVED / CHANGES_REQUESTED / DISMISSED の
# 最新の 1 件を取る。承認は本文が空のことが多いので、本文の有無では絞らない。
# at_head は、その状態がどの commit に対するものかを head と比べた結果。
| ([.reviews[] | select(submitted and (.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED"))]
   | group_by(reviewer)
   | map((map(login) | unique) as $logins
         | sort_by(.submitted_at) | last
         | {reviewer: reviewer, logins: $logins, is_bot: is_bot, state, commit_id, submitted_at,
            at_head: (.commit_id != null and .commit_id == $head)})
   | sort_by(.submitted_at) | reverse) as $review_states

# --- 一般コメント（本文のあるもの） ---
| [.issue_comments[] | select(has_body)] as $issue_all
| ($issue_all
   | map({
       id, created_at, updated_at,
       edited: (.updated_at != .created_at),
       edit_delay_seconds: edit_delay,
       author: login,
       reviewer: reviewer,
       author_type: .user.type,
       by_viewer: (login == $viewer),
       looks_like_trigger: looks_like_trigger,
       trigger_with_text: trigger_with_text,
       url: .html_url,
       body
     })
   | sort_by(.created_at) | reverse) as $issue_items

# --- 再レビュー依頼の時刻 ---
| ([$issue_items[] | select(.looks_like_trigger) | .created_at] | max) as $detected_request
| (if $requested_at != "" then {at: $requested_at, source: "argument"}
   elif $detected_request != null then {at: $detected_request, source: "detected"}
   else {at: null, source: "none"} end) as $request

# --- ボットのサマリーと、レビューしたコミットの照合 ---
# 材料は 2 つ。formal review の commit_id（GitHub がレビューの時点の commit を記録する。
# 本文に SHA を書かない Copilot でも使える）と、サマリー本文に書かれた SHA。
#
# 載せるのは、レビューのサマリーを書く作者だけ。次のどちらかに当たる作者とする。
#   - 本文のある formal review を出したボット（本文の無いレビューはスレッドへの返信で、
#     worker-agent のような修正担当のボットも出す）
#   - ラベルか `reviewed=` の印を含むサマリーを書いた作者
# ボットであるだけでは載せない。結果通知や linkback を書くボットが紛れ込み、
# 「再レビュー済みか」の判定対象を取り違えるため。
| ([$issue_all[] | {source: "issue_comment", raw: .}]
   + [$reviews_all[] | {source: "review", raw: .}]
   | map(
       .raw as $c
       | ($c.body | reviewed_sha($label_re)) as $sha
       | (if .source == "review" then ($c.commit_id // null) else null end) as $commit_id
       | ($c.updated_at // $c.submitted_at) as $last
       | {
           author: ($c | reviewer),
           login: ($c | login),
           source,
           id: $c.id,
           created_at: ($c.created_at // $c.submitted_at),
           updated_at: ($c.updated_at // null),
           edited: ($c.updated_at != null and $c.updated_at != $c.created_at),
           edit_delay_seconds: ($c | edit_delay),
           reviewed_sha: $sha,
           # ボットは 7〜12 桁の短い SHA を書くことがあるので、等値でなく前方一致で比べる。
           # 取り出すのは 16 進の部分だけなので `/commit/` などの接頭辞は残らない。
           # 空の SHA は `startswith("")` で何にでも一致してしまう。空は照合に使わない。
           points_at_head: ($sha != null and ($sha | length) > 0 and ($head | startswith($sha))),
           review_commit_id: $commit_id,
           review_points_at_head: ($commit_id != null and $commit_id == $head),
           last_activity_at: $last,
           # 時刻の無いものは比べない。null を fromdateiso8601 に渡すと全体が落ちる。
           after_request: (if $request.at == null or $last == null then null else ($last | ts) > ($request.at | ts) end),
           _reviewer: (.source == "review" and ($c | is_bot)),
           _marked: ($c.body | test("(?:" + $label_re + ")|<!--[^>]*?\\breviewed="))
         })
   | group_by(.author)
   | map(select(any(.[]; ._reviewer or ._marked)))
   | map(map(del(._reviewer, ._marked)))
   | map(
       (sort_by(.last_activity_at) | reverse) as $s
       | ([$s[] | .reviewed_sha | select(. != null)]) as $shas
       | ([$s[] | .review_commit_id | select(. != null)]) as $commit_ids
       # どれか 1 つが HEAD を指していれば対応済み。並び順に依存しない。
       | (if any($s[]; .review_points_at_head) then "match"
          elif ($commit_ids | length) > 0 then "no_match"
          else "none" end) as $review_check
       | (if any($s[]; .points_at_head) then "match"
          elif ($shas | length) > 0 then "no_match"
          else "not_stated" end) as $sha_check
       | {
           author: $s[0].author,
           logins: ([$s[] | .login] | unique),
           # commit_id を優先し、無ければ本文の SHA。どちらも無ければ unknown（時刻で判断する）。
           # 一致は根拠を問わず一致とする。その場で編集されたサマリーだけが HEAD を指し、
           # formal review は古い commit のまま、ということがあるため。
           commit_check: (
             if $review_check == "match" then {result: "match", basis: "review_commit_id"}
             elif $sha_check == "match" then {result: "match", basis: "summary_sha"}
             elif $review_check == "no_match" then {result: "no_match", basis: "review_commit_id"}
             elif $sha_check == "no_match" then {result: "no_match", basis: "summary_sha"}
             else {result: "unknown", basis: "none"} end),
           # 最後にレビューした commit。最終の head をレビューしていないとき、その後の commit を数える起点にする。
           # formal review の commit_id と本文の SHA を区別せず、最後に動いたものから取る。
           # その場で編集されたサマリーが、より前の formal review より新しい commit を指すことがあるため。
           last_reviewed_commit: ([$s[] | (.review_commit_id // .reviewed_sha) | select(. != null)] | first),
           review_commit_check: $review_check,
           review_commit_ids: $commit_ids,
           sha_check: $sha_check,
           reviewed_shas: $shas,
           summaries: [$s[] | del(.author)]
         })) as $bots

# --- CI（head の check run と commit status） ---
| ([.check_runs[] | {
      name,
      kind: "check_run",
      id,
      app: (.app.slug // null),
      status,
      conclusion,
      result: ci_bucket(.status; .conclusion),
      url: (.details_url // .html_url),
      started_at,
      completed_at
    }]
   + [.statuses[] | {
      name: .context,
      kind: "status",
      id,
      app: null,
      status: (if .state == "pending" then "pending" else "completed" end),
      conclusion: (if .state == "pending" then null else .state end),
      result: ci_bucket(if .state == "pending" then "pending" else "completed" end; .state),
      url: .target_url,
      started_at: .created_at,
      completed_at: (if .state == "pending" then null else .updated_at end)
    }]
   # 失敗を先に並べる。同じ区分の中は名前順。
   | sort_by(({fail: 0, cancel: 1, pending: 2, skipping: 3, pass: 4}[.result]), .name)) as $ci_items

| {
    pr: .pr,
    viewer: $viewer,
    ci: {
      head_sha: $head,
      count: ($ci_items | length),
      by_result: ([$ci_items[] | .result] | tally),
      items: $ci_items
    },
    # レビュアー（束ねた名前）ごとの件数。報告の「レビュアー別の内訳」に使う。
    participants: (
      [($inline[] | {r: reviewer, l: login, k: (if .in_reply_to_id == null then "thread" else "reply" end)}),
       ($review_items[] | {r: .reviewer, l: .author, k: "review"}),
       ($review_earlier[] | {r: .reviewer, l: .author, k: "earlier_review"}),
       ($issue_items[] | {r: .reviewer, l: .author, k: "issue_comment"})]
      | group_by(.r)
      | map((map(.l) | unique) as $logins | {
          reviewer: .[0].r,
          logins: $logins,
          # PR の作者。指摘を出していなければレビュアーとして数えない（SKILL.md の step 2.5）。
          is_pr_author: ($pr_author != null and ($logins | index($pr_author)) != null),
          inline_threads: (map(select(.k == "thread")) | length),
          inline_replies: (map(select(.k == "reply")) | length),
          reviews: (map(select(.k == "review" or .k == "earlier_review")) | length),
          issue_comments: (map(select(.k == "issue_comment")) | length)
        })),
    inline_comments: {
      count: ($inline | length),
      root_count: ([$inline[] | select(.in_reply_to_id == null)] | length),
      reviewers: ([$inline[] | reviewer] | unique),
      by_reviewer: ([$inline[] | reviewer] | tally),
      github_actions_count: ([$inline_items[] | select(.via_github_actions)] | length),
      edited: [$inline_items[] | select(.edited) | {id, author, created_at, updated_at, edit_delay_seconds}],
      replies: [$inline_items[] | select(.in_reply_to_id != null) | {id, author, in_reply_to_id}],
      items: $inline_items
    },
    review_states: $review_states,
    reviews: {
      count: ($review_items | length),
      reviewers: ([$reviews_all[] | reviewer] | unique),
      items: $review_items,
      earlier: $review_earlier
    },
    issue_comments: {
      count: ($issue_items | length),
      authors: ([$issue_items[] | .author] | unique),
      edited: [$issue_items[] | select(.edited) | {id, author, created_at, updated_at, edit_delay_seconds}],
      items: $issue_items
    },
    threads: [
      .review_threads[]
      | .comments.nodes as $c
      | $rest_inline[$c[0].databaseId | tostring] as $root
      | (($root | if . == null then null else login end) // $c[0].author.login // "ghost") as $root_author
      | ($root.side // .diffSide // null) as $side
      | {
          thread_id: .id,
          is_resolved: .isResolved,
          is_outdated: .isOutdated,
          path,
          line: (.line // .originalLine),
          head_line: (if $side == "LEFT" then null else .line end),
          original_line: .originalLine,
          side: $side,
          head_start_line: (if $root.start_side == "LEFT" then null else ($root.start_line // null) end),
          original_start_line: ($root.original_start_line // null),
          original_commit_id: ($root.original_commit_id // null),
          review_id: ($root.pull_request_review_id // null),
          # 起点のコメントが付いた差分のハンク。末尾の行が指摘した行（複数行なら original_start_line からの範囲）で、
          # outdated でも指摘時のコードが読める。
          diff_hunk: ($root.diff_hunk // null),
          root_comment_id: $c[0].databaseId,
          root_author: $root_author,
          root_reviewer: ($root_author | reviewer_of),
          root_body: $c[0].body,
          comments_truncated: (.comments.totalCount > ($c | length)),
          replies: [$c[1:][] | {
            comment_id: .databaseId,
            author: (($rest_inline[.databaseId | tostring] | if . == null then null else login end) // .author.login // "ghost"),
            created_at: .createdAt,
            body
          }]
        }
    ],
    re_review: {
      head_sha: $head,
      labels: $labels,
      requested_at: $request.at,
      requested_at_source: $request.source,
      bots: $bots
    }
  }
