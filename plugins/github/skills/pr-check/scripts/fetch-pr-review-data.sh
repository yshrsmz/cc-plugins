#!/usr/bin/env bash
# PR のレビューに関する材料を GitHub から取得し、1 つの JSON にまとめて標準出力に出す。
# 整形と判定はしない。summarize-pr-review-data.sh に stdin で渡す。
#
# 実行: bash fetch-pr-review-data.sh <owner> <repo> <pr-number>
# （chmod はしない。bash に渡して実行する）
#
# 取得するもの:
#   - pulls/{N}             … head SHA、URL、作者、状態（open / closed / merged）、ベースブランチ、マージのコミット
#   - pulls/{N}/comments    … インラインコメント
#   - pulls/{N}/reviews     … レビューサマリー
#   - issues/{N}/comments   … 一般コメント（多くのレビューボットがサマリーをここに書く）
#   - reviewThreads（GraphQL）… スレッドの node ID（resolve 用）と、スレッド内の全コメント
#   - user                  … 実行しているアカウントの login（報告済みの結果を探すため）
#   - commits/{head}/check-runs … head の check run（GitHub Actions などの Checks API）
#   - commits/{head}/status     … head の commit status（Checks API を使わない外部の CI）
#
# ホストは gh の設定に従う。GitHub Enterprise では GH_HOST=<host> を付けて実行する。
#
# ページングについて:
#   REST は `--paginate --slurp` でページごとの配列を外側の配列に包んで受け取り、ここで
#   1 つの配列に平らにする。`--paginate --jq` は jq をページごとに走らせるので、30 件を
#   超える PR では並べ替え・件数・重複除去がページごとに分かれてしまう。
#   GraphQL の `--paginate` は、クエリの変数名が `$endCursor` で、`pageInfo { hasNextPage endCursor }`
#   を取っているときだけ次のページを取りに行く。別の名前（`$cursor` など）にすると黙って
#   最初の 100 件で止まる。
#
# 書き込み系の API は呼ばない。

set -euo pipefail

usage() {
  echo "usage: bash fetch-pr-review-data.sh <owner> <repo> <pr-number>" >&2
}

if [ "$#" -ne 3 ]; then
  usage
  exit 2
fi

owner="$1"
repo="$2"
pr="$3"

# URL のパスと GraphQL の変数に入るので、GitHub の名前に使える文字だけを通す。
if ! [[ "$owner" =~ ^[A-Za-z0-9._-]+$ && "$repo" =~ ^[A-Za-z0-9._-]+$ && "$pr" =~ ^[0-9]+$ ]]; then
  echo "owner / repo は英数字と . _ - だけ、PR 番号は数字だけを受け付けます: $owner $repo $pr" >&2
  exit 2
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

base="repos/${owner}/${repo}"

gh api "${base}/pulls/${pr}" > "$work/pull.json"
gh api "${base}/pulls/${pr}/comments?per_page=100" --paginate --slurp > "$work/inline.json"
gh api "${base}/pulls/${pr}/reviews?per_page=100" --paginate --slurp > "$work/reviews.json"
gh api "${base}/issues/${pr}/comments?per_page=100" --paginate --slurp > "$work/issue.json"
gh api user > "$work/viewer.json"

# CI は PR の head に対する結果を取る。check-runs は既定（filter=latest）で名前ごとに最新の 1 件を返す。
head_sha="$(jq -r '.head.sha // ""' "$work/pull.json")"
if ! [[ "$head_sha" =~ ^[0-9a-f]{40}$ ]]; then
  echo "PR の head SHA を取得できませんでした: ${head_sha:-（空）}" >&2
  exit 1
fi
gh api "${base}/commits/${head_sha}/check-runs?per_page=100" --paginate --slurp > "$work/check_runs.json"
gh api "${base}/commits/${head_sha}/status?per_page=100" --paginate --slurp > "$work/status.json"

# スレッド内のコメントは 100 件まで取る。それを超えたスレッドは totalCount で分かるので、
# summarize 側で comments_truncated を立てる。
gh api graphql --paginate --slurp \
  -f owner="$owner" -f repo="$repo" -F pr="$pr" \
  -f query='
    query($owner: String!, $repo: String!, $pr: Int!, $endCursor: String) {
      repository(owner: $owner, name: $repo) {
        pullRequest(number: $pr) {
          reviewThreads(first: 100, after: $endCursor) {
            pageInfo { hasNextPage endCursor }
            nodes {
              id
              isResolved
              isOutdated
              path
              line
              originalLine
              diffSide
              comments(first: 100) {
                totalCount
                nodes {
                  id
                  databaseId
                  createdAt
                  author { login }
                  body
                }
              }
            }
          }
        }
      }
    }' > "$work/threads.json"

jq -n \
  --arg owner "$owner" --arg repo "$repo" --argjson number "$pr" \
  --slurpfile pull "$work/pull.json" \
  --slurpfile inline "$work/inline.json" \
  --slurpfile reviews "$work/reviews.json" \
  --slurpfile issue "$work/issue.json" \
  --slurpfile threads "$work/threads.json" \
  --slurpfile viewer "$work/viewer.json" \
  --slurpfile check_runs "$work/check_runs.json" \
  --slurpfile status "$work/status.json" \
  '{
    pr: {
      owner: $owner,
      repo: $repo,
      number: $number,
      head_sha: ($pull[0].head.sha // ""),
      url: $pull[0].html_url,
      # 削除されたアカウントは user が null になる。summarize と同じく ghost と呼ぶ。
      author: ($pull[0].user.login // "ghost"),
      state: (if $pull[0].merged_at != null then "merged" else $pull[0].state end),
      draft: ($pull[0].draft // false),
      merged_at: $pull[0].merged_at,
      closed_at: $pull[0].closed_at,
      base_ref: ($pull[0].base.ref // null),
      # 開いている PR の merge_commit_sha は GitHub が試しに作ったマージの結果で、ベースブランチには無い。
      # マージ済みのときだけ渡す。
      merge_commit_sha: (if $pull[0].merged_at != null then $pull[0].merge_commit_sha else null end)
    },
    viewer: $viewer[0].login,
    inline_comments: ($inline[0] | add // []),
    reviews: ($reviews[0] | add // []),
    issue_comments: ($issue[0] | add // []),
    review_threads: [$threads[0][].data.repository.pullRequest.reviewThreads.nodes[]],
    check_runs: [$check_runs[0][].check_runs[]],
    statuses: [$status[0][].statuses[]]
  }'
