#!/usr/bin/env bash
# マージ済みのローカルブランチと、それをチェックアウトしている worktree を削除する。
#
# 実行: bash prune-merged-branches.sh [--dry-run] [--keep-worktrees]
# （chmod はしない。bash に渡して実行する）
#
# なぜスクリプトが要るか:
#   squash merge されたブランチは `git branch -d` が「マージされていない」と言って拒否し、
#   `git branch --merged` にも出ない。`git diff main <branch>` も、main が先に進んでいれば
#   差分を出すので判定に使えない。マージされたかどうかを知っているのは GitHub 側だけ。
#   このスクリプトはマージ済み PR の head SHA とローカルの先端 SHA を照合して判定する。
#   PR はブランチ名で引き、先端が head と一致するか head の祖先（PR 側に後からコミットが
#   積まれた）なら消す。見つからなければ先端 SHA を head に持つ PR を引く（ローカルと
#   別の名前で push したブランチを拾うため）。
#
# 既定で削除まで行う。消すのは次のどちらかに当たるブランチだけ。
#   - マージ済み PR の head SHA と先端が一致する（PR のブランチ名がローカルと違ってもよい）か、
#     ブランチ名で引いたマージ済み PR の head の祖先である
#   - コミットがすべてリモートにあり、worktree に未コミットの変更が無く、open な PR も無い
#     （マージ済みと確定できなくても、消して失うものが無い）。リモートに無いコミットが
#     すべて bot の作ったもので、GitHub がそれを知っている場合も、失うものが無いとみなす
#     （Renovate などがブランチを force-push で作り直す前の古い版が手元に残ったもの）
# それ以外は残し、理由と「消したら失うものの量」を、少ない順に報告する。何が消えるかを
# 先に見たいときは --dry-run。
#
# worktree について:
#   ブランチが worktree にチェックアウトされていると `git branch -D` は必ず失敗する。
#   既定ではその worktree を先に `git worktree remove`（--force は付けない）してから
#   ブランチを消す。worktree を残したいときは --keep-worktrees。
#
#   `git worktree remove` は tracked の変更・untracked ファイルがあれば拒否するが、
#   **gitignore されたファイルは拒否せず消す**（node_modules/ だけでなく .env も）。
#   復元できないので、消える ignore 済みエントリは報告に出す。
#
# 必要なもの: git, gh（認証済み）。リモート名は origin を前提にする。

set -uo pipefail

usage() {
  cat <<'USAGE'
マージ済みのローカルブランチと、それをチェックアウトしている worktree を削除する。

  bash prune-merged-branches.sh [--dry-run] [--keep-worktrees]

消すのは「マージ済み PR の head SHA と先端が一致するブランチ」（PR のブランチ名が
ローカルと違ってもよい）、「先端がマージ済み PR の head の祖先であるブランチ」と、
「コミットがすべてリモートにあり、worktree に未コミットの変更も open な PR も無い
ブランチ」だけ。リモートに無いコミットがすべて bot の作ったもので GitHub に残って
いるものは、リモートにあるものとして扱う。それ以外は残し、理由と消したら失うものの
量を報告する。既定ブランチと現在のブランチ、現在いる worktree、メインの worktree、
リモートのブランチには触らない。

  --dry-run          何も消さずに、消える対象の一覧だけ出す
  --keep-worktrees   worktree を消さない。worktree にチェックアウトされている
                     ブランチは（マージ済みでも）削除できないので残す

必要なもの: git, gh（認証済み）。リモート名は origin を前提にする。
USAGE
}

dry_run=0
keep_worktrees=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=1 ;;
    --keep-worktrees) keep_worktrees=1 ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "不明な引数: $1（使えるのは --dry-run と --keep-worktrees のみ）" >&2
      exit 2
      ;;
  esac
  shift
done

if ! git rev-parse --git-dir >/dev/null 2>&1; then
  echo "git リポジトリの中で実行してください。" >&2
  exit 1
fi

if ! gh auth status >/dev/null 2>&1; then
  echo "gh が認証されていません。gh auth login を実行してください。" >&2
  exit 1
fi

# GitHub のリポジトリとして解決できるか。ここを確かめないと、GitLab や自前ホストの
# origin でも fetch は通ってしまい、全ブランチが「PR が見つからない」と報告される。
#
# ホストもここで控える。`gh pr list` は remote からホストを選ぶが、`gh api` は
# `{owner}/{repo}` しか埋めず、ホストは GH_HOST が無ければ github.com になる。
# GitHub Enterprise（<tenant>.ghe.com）では 404 になり、全ブランチが照会失敗で残る。
# GH_HOST が設定されていれば `gh repo view` はそのホストの remote だけを見る（合わなければ
# 失敗する）ので、ここで得たホストは `gh pr list` の向き先と常に一致する。
if ! gh_host="$(gh repo view --json url --jq '.url | split("/")[2]' 2>/dev/null)" || [ -z "$gh_host" ]; then
  echo "GitHub のリポジトリとして解決できません（origin が GitHub か確認してください）。" >&2
  exit 1
fi

# 消えたリモート追跡ブランチを片付ける。判定自体はローカルの ref と gh だけで足りるので、
# ここが失敗しても止めない（一時的にネットワークが無いだけで判定はできる）。
if ! git fetch origin --prune; then
  echo "警告: git fetch origin --prune に失敗しました。判定は続けます。" >&2
fi

# 既定ブランチ。origin/HEAD が無いリポジトリもあるので gh に聞き直す。
default_branch="$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||')"
if [ -z "$default_branch" ]; then
  default_branch="$(gh repo view --json defaultBranchRef --jq .defaultBranchRef.name 2>/dev/null)"
fi
if [ -z "$default_branch" ]; then
  echo "既定ブランチを特定できませんでした。" >&2
  exit 1
fi

# detached HEAD では空になる。空文字と比較しないよう番兵を置く。
current_branch="$(git branch --show-current)"
if [ -z "$current_branch" ]; then
  current_branch=$'\n(detached)'
fi

# ディレクトリごと手で消された worktree の管理情報を片付ける。これが残っていると
# ブランチが「使用中」のままになり `git branch -D` が通らない。ディレクトリが実在する
# worktree には触らないので、ここでユーザーの作業が消えることはない。
if [ "$keep_worktrees" -eq 0 ] && [ "$dry_run" -eq 0 ]; then
  git worktree prune
fi

# ブランチ名 → worktree のパス。`git worktree list --porcelain` は 1 worktree ごとに
# `worktree <path>` / `HEAD <sha>` / `branch <ref>` を出す（detached には branch 行が無い）。
# パスに空白が入りうるのでタブ区切りにする。
worktree_index="$(git worktree list --porcelain | awk '
  /^worktree /  { path = substr($0, 10) }
  /^branch /    { print substr($0, 8) "\t" path }
')"

# 一覧の先頭がメインの worktree。`git worktree remove` はここを消せないので、
# 判定を待たずに除外して理由を分けて報告する。
main_worktree="$(git worktree list --porcelain | awk '/^worktree /{ print substr($0, 10); exit }')"

# 自分がいる worktree。1 つのブランチは 1 つの worktree にしか出せないので、ここは
# current_branch として先に除外されるはずで、下の判定は通常あたらない。それでも見るのは
# `git worktree remove` が「自分がいる worktree」を平然と消すため（拒否せず、cwd ごと
# 消えて以降の git がすべて失敗する）。取りこぼしたときの被害が大きいので歯止めを残す。
current_worktree="$(git rev-parse --show-toplevel 2>/dev/null)"

# ref に対応する worktree のパスを返す（無ければ空）。
worktree_path_for() {
  printf '%s\n' "$worktree_index" | awk -F'\t' -v ref="$1" '$1 == ref { print $2; exit }'
}

# worktree を消したときに一緒に消える gitignore 済みエントリ。`--directory` が
# 丸ごと ignore されたディレクトリを 1 行に畳むので `node_modules/ .env` のように短くなる。
#
# 長い一覧は畳むが、件数は必ず出す。「これで全部」と読めるところで黙って打ち切ると、
# 報告の目的（何が復旧できなくなるかを見せる）が崩れる。
ignored_entries_in() {
  local all shown count limit=8
  all="$( cd "$1" 2>/dev/null && git ls-files --others --ignored --exclude-standard --directory )"
  if [ -z "$all" ]; then
    return 0
  fi

  count="$(printf '%s\n' "$all" | wc -l | tr -d ' ')"
  shown="$(printf '%s\n' "$all" | head -"$limit" | tr '\n' ' ' | sed 's/ $//')"

  if [ "$count" -gt "$limit" ]; then
    printf '%s ほか %d 件' "$shown" "$((count - limit))"
  else
    printf '%s' "$shown"
  fi
}

# 未コミットの変更（tracked の変更と untracked ファイル）の件数。1 以上なら
# `git worktree remove` が拒否する。判定条件は remove と同じで、`git status --porcelain` は
# ignore 済みを出さないので一致する。--dry-run がこれを見ないと、実行時に必ず残るものを
# 削除対象として予告してしまう。
worktree_dirty_count() {
  ( cd "$1" 2>/dev/null && git status --porcelain ) | wc -l | tr -d ' '
}

# リモートのどのブランチからも辿れないコミットの数。0 ならブランチを消してもコミットは失われない。
unpushed_count() {
  git rev-list --count "$1" --not --remotes 2>/dev/null || echo "?"
}

# SHA をそのまま head に持つマージ済み PR の番号を出す（無ければ何も出さない）。
# 照会に失敗したら 1 を返す。
#
# この API が返すのは「その commit に関連する PR」で、squash merge の merge commit や
# PR 途中のコミットでも PR が返る。head.sha が一致するものだけを数える。fork からの
# PR も base のリポジトリから引ける。
merged_pr_with_head() {
  local oid="$1" out
  if out="$(gh api "repos/{owner}/{repo}/commits/${oid}/pulls?per_page=100" \
        --hostname "$gh_host" --jq ".[] | select(.merged_at != null and .head.sha == \"${oid}\") | .number" 2>/dev/null)"; then
    printf '%s\n' "$out" | head -1
    return 0
  fi
  # GitHub が知らないコミット（一度も push していない）は 422 になる。PR が無いのと同じ。
  # 失敗時の stdout にはエラーの本文が出る（--jq は適用されない）。
  case "$out" in
    *"No commit found for SHA"*) return 0 ;;
  esac
  return 1
}

# ローカルの先端 $1 が PR head $2 の祖先（同一を含む）なら yes、そうでなければ no を出す。
# 照会に失敗したら 1 を返す（祖先でないと誤判定しない）。
#
# PR head がローカルに無いことはよくある。PR ブランチに別の場所（別の worktree、GitHub 上）で
# レビュー修正が積まれ、それを pull しないまま squash merge されてリモートのブランチが
# 消えると、PR head はどのリモート追跡ブランチにも残らない。そのときは GitHub の compare で見る。
is_ancestor_of() {
  local oid="$1" head="$2" out rc
  if git cat-file -e "${head}^{commit}" 2>/dev/null; then
    git merge-base --is-ancestor "$oid" "$head"
    rc=$?
    case "$rc" in
      0) echo yes ;;
      1) echo no ;;
      *) return 1 ;;
    esac
    return 0
  fi

  if out="$(gh api "repos/{owner}/{repo}/compare/${oid}...${head}" --hostname "$gh_host" \
        --jq 'if .behind_by == 0 and (.status == "ahead" or .status == "identical") then "yes" else "no" end' 2>/dev/null)"; then
    printf '%s\n' "$out"
    return 0
  fi
  case "$out" in
    *"No commit found for SHA"*)
      echo no
      return 0
      ;;
    *'"status":"404"'*) ;;
    *) return 1 ;;
  esac

  # compare は GitHub が知らないコミットを 404 で返す。ホストやリポジトリの取り違えも 404 に
  # なるので、ローカルの先端を GitHub が知らない（422）と確かめられたときだけ「祖先でない」とする。
  if ! out="$(github_knows_commit "$oid")" || [ "$out" = "yes" ]; then
    return 1
  fi
  echo no
}

# GitHub がコミット $1 を知っていれば yes、知らなければ（422）no を出す。
# 照会に失敗したら 1 を返す。
github_knows_commit() {
  local oid="$1" out
  if out="$(gh api "repos/{owner}/{repo}/commits/${oid}" --hostname "$gh_host" --jq .sha 2>/dev/null)"; then
    echo yes
    return 0
  fi
  # 失敗時の stdout にはエラーの本文が出る（--jq は適用されない）。
  case "$out" in
    *"No commit found for SHA"*)
      echo no
      return 0
      ;;
  esac
  return 1
}

# リモートに無いコミット（`--not --remotes`）の author がすべて bot（名前が `[bot]` で終わる）なら
# 0 を返す。1 件も無いときや、git が失敗したときは 1 を返す。
only_bot_commits() {
  local authors
  if ! authors="$(git log --format='%an' "$1" --not --remotes 2>/dev/null)" || [ -z "$authors" ]; then
    return 1
  fi
  ! printf '%s\n' "$authors" | grep -qv '\[bot\]$'
}

# 「番号 head SHA」の行の並びから、ローカルの先端 $1 を head の祖先に持つ PR の番号を出す
# （無ければ何も出さない）。どれかの照会に失敗し、ほかに祖先と分かった PR も無ければ 1 を返す。
merged_pr_containing() {
  local oid="$1" prs="$2" number head answer failed=0
  # 読み込みは fd 3 から。gh がループの stdin を食わないようにする。
  while read -r number head <&3; do
    if ! answer="$(is_ancestor_of "$oid" "$head")"; then
      failed=1
      continue
    fi
    if [ "$answer" = "yes" ]; then
      printf '%s\n' "$number"
      return 0
    fi
  done 3<<<"$prs"
  return "$failed"
}

deleted=""
# 残したブランチは「失うものの量<TAB>行」で貯め、最後に少ない順に並べる。
# 失うものが少ないものから判断できるようにするため。
kept=""

# 残す理由を 1 行足す。第 1 引数は並べ替えの重み（失うものの量）。
keep() {
  kept="${kept}$1"$'\t'"  $2"$'\n'
}

# 残す理由に、消したら失うものの量を添える。
loss_note() {
  local unpushed="$1" dirty="$2"
  if [ "$dirty" = "-" ]; then
    printf '（リモートに無いコミット %s 件）' "$unpushed"
  else
    printf '（リモートに無いコミット %s 件 / 未コミットの変更 %s 件）' "$unpushed" "$dirty"
  fi
}

# ブランチと、それをチェックアウトしている worktree を消す。消したら deleted に、
# 消せなかったら kept に足す。第 3 引数は削除の理由（報告に添える。空でもよい）。
remove_branch() {
  local branch="$1" ref="$2" why="$3" local_oid wt_path wt_note="" ignored wt_error
  local_oid="$(git rev-parse "$ref")"
  wt_path="$(worktree_path_for "$ref")"

  if [ -n "$wt_path" ]; then
    # 消えてしまう ignore 済みエントリは、消す前に控える。remove 後には読めない。
    ignored="$(ignored_entries_in "$wt_path")"
    wt_note=" + worktree $wt_path"
    if [ -n "$ignored" ]; then
      wt_note="${wt_note}（ignore 済みも消える: ${ignored}）"
    fi

    if [ "$dry_run" -eq 0 ]; then
      # --force は付けない。事前判定を潜り抜けた状態（判定と remove の間に
      # ファイルが増えた等）でも、git が拒否してブランチを道連れにせず止まる。
      if ! wt_error="$(git worktree remove "$wt_path" 2>&1)"; then
        keep 0 "$branch — worktree を消せなかった（${wt_path}）: $wt_error"
        return
      fi
    fi
  fi

  if [ "$dry_run" -eq 1 ] || git branch -D "$branch" >/dev/null 2>&1; then
    deleted="${deleted}  $branch (${local_oid:0:7})${why}${wt_note}"$'\n'
  else
    keep 0 "$branch — 削除できなかった（別の worktree で使われている可能性）"
  fi
}

# ブランチ名に空白は入らないので、そのまま単語分割してよい。while read だと
# ループの中の git / gh がループ自身の stdin を食う。
#
# `%(refname:short)` ではなく完全な ref を取る。short は「曖昧でないところまで」しか
# 縮めないので、同名のタグがあるブランチは `heads/foo` という中途半端な名前で出てくる。
for ref in $(git for-each-ref --format='%(refname)' refs/heads/); do
  branch="${ref#refs/heads/}"

  if [ "$branch" = "$default_branch" ] || [ "$branch" = "$current_branch" ]; then
    continue
  fi

  # 完全な ref で引く。ブランチ名だけで引くと、同名のタグがあるときにそちらが
  # 優先され（`git rev-parse` は tag を先に解決する）、実在しない不一致を報告する。
  local_oid="$(git rev-parse "$ref")"

  # 消せない場所の worktree は、マージ済みかどうかに関わらず先に除く。
  wt_path="$(worktree_path_for "$ref")"
  if [ -n "$wt_path" ]; then
    if [ "$wt_path" = "$main_worktree" ]; then
      keep 0 "$branch — メインの worktree でチェックアウト中（${wt_path}）"
      continue
    fi
    if [ "$wt_path" = "$current_worktree" ]; then
      keep 0 "$branch — いま自分がいる worktree（${wt_path}）"
      continue
    fi
    if [ "$keep_worktrees" -eq 1 ]; then
      keep 0 "$branch — worktree でチェックアウト中（$wt_path / --keep-worktrees 指定）"
      continue
    fi
  fi

  # そのブランチを head とするマージ済み PR をすべて挙げ、ローカルの先端がその中に
  # あるかを見る。ブランチ名は使い回されることがあるので、最新の 1 件だけ見ない。
  #
  # ブランチ 1 本につき 1 回 API を叩く。`--limit 200` の 1 回にまとめると速いが、
  # 上限を超えた古い PR が黙って落ちて「PR が無い」と誤判定する。正しさを取る。
  if ! merged_prs="$(gh pr list --head "$branch" --state merged --limit 50 \
        --json number,headRefOid --jq '.[] | "\(.number) \(.headRefOid)"' 2>/dev/null)"; then
    # 空の結果と失敗を混同しない。混同すると、認証切れやリポジトリ解決の失敗が
    # 「PR が見つからない（= push していない作業ブランチ）」と報告される。
    keep 0 "$branch — gh の照会に失敗した（マージ済みか判定できていない）"
    continue
  fi

  dirty="-"
  if [ -n "$wt_path" ]; then
    dirty="$(worktree_dirty_count "$wt_path")"
  fi

  merged=0
  merged_why=""
  if [ -n "$merged_prs" ] && printf '%s\n' "$merged_prs" | awk -v oid="$local_oid" '$2 == oid { found = 1 } END { exit !found }'; then
    merged=1
  elif [ -n "$merged_prs" ]; then
    # 先端が PR head の祖先なら、PR 側に後からコミットが積まれてマージされただけで、
    # ローカルにしか無い変更は無い。
    if ! ancestor_pr="$(merged_pr_containing "$local_oid" "$merged_prs")"; then
      keep 0 "$branch — gh の照会に失敗した（マージ済みか判定できていない）"
      continue
    fi
    if [ -n "$ancestor_pr" ]; then
      merged=1
      merged_why="（PR #${ancestor_pr} の head の祖先。PR 側に後からコミットが積まれてマージ済み）"
    fi
  fi

  if [ "$merged" -eq 0 ]; then
    # ブランチ名で見つからなくても、先端をそのまま head に持つマージ済み PR があれば
    # マージ済み。ローカルとは別の名前で push した（`git push origin foo:bar`）ブランチは
    # ブランチ名では引けず、マージ後にリモートのブランチも消えるので、下の
    # 「コミットはすべてリモートにある」にも当たらない。
    if ! sha_pr="$(merged_pr_with_head "$local_oid")"; then
      keep 0 "$branch — gh の照会に失敗した（マージ済みか判定できていない）"
      continue
    fi
    if [ -n "$sha_pr" ]; then
      merged=1
      merged_why="（PR #${sha_pr} の head と一致。PR のブランチ名はローカルと異なる）"
    fi
  fi

  if [ "$merged" -eq 1 ]; then
    # マージ済みが確定。worktree が git に拒否される状態なら、--dry-run でも
    # 削除対象として予告しない。
    if [ "$dirty" != "-" ] && [ "$dirty" -gt 0 ]; then
      keep "$dirty" "$branch — worktree に変更が残っている（${wt_path}）$(loss_note 0 "$dirty")"
      continue
    fi
    remove_branch "$branch" "$ref" "$merged_why"
    continue
  fi

  # マージ済みと確定できないブランチでも、コミットがすべてリモートにあり、worktree に
  # 未コミットの変更も無ければ、消して失うものは無い。サブエージェント用の worktree や、
  # PR を手元で見るために作ったブランチは、ほとんどがこれに当たる。
  #
  # リモートに無いコミットがすべて bot のもので、GitHub がそれを知っているときも同じ。
  # Renovate などはブランチを force-push で作り直すので、以前に fetch した古い版が手元に
  # 残り、どのリモート追跡ブランチからも辿れなくなる。ユーザーの作業ではなく、GitHub にも
  # 残っている。手元で作ったコミット（amend・rebase・cherry-pick を含む）は SHA が新しく
  # なるので GitHub は知らない。先端を GitHub が知っていれば、その祖先もすべて知っている
  # ので、照会は先端の 1 回で足りる。
  unpushed="$(unpushed_count "$ref")"
  lossless_why=""
  if [ "$dirty" = "-" ] || [ "$dirty" -eq 0 ]; then
    if [ "$unpushed" = "0" ]; then
      lossless_why="（マージ済みと確定できないが、コミットはすべてリモートにある）"
    elif only_bot_commits "$ref"; then
      if ! known="$(github_knows_commit "$local_oid")"; then
        keep 0 "$branch — gh の照会に失敗した（bot のコミットが GitHub にあるか判定できていない）"
        continue
      fi
      if [ "$known" = "yes" ]; then
        lossless_why="（リモートに無いコミット ${unpushed} 件はすべて bot のもので、GitHub に残っている）"
      fi
    fi
  fi

  if [ -n "$lossless_why" ]; then
    # open な PR のブランチは、失うものが無くても作業中なので消さない。
    if ! open_count="$(gh pr list --head "$branch" --state open --limit 1 \
          --json number --jq 'length' 2>/dev/null)"; then
      keep 0 "$branch — gh の照会に失敗した（open な PR があるか判定できていない）"
      continue
    fi
    if [ "$open_count" != "0" ]; then
      keep 0 "$branch — open な PR がある"
      continue
    fi
    remove_branch "$branch" "$ref" "$lossless_why"
    continue
  fi

  weight=$(( ${unpushed//\?/1} + ${dirty//-/0} ))
  note="$(loss_note "$unpushed" "$dirty")"

  if [ -z "$merged_prs" ]; then
    keep "$weight" "$branch — マージ済み PR が見つからない${note}"
    continue
  fi

  # PR の head SHA も出す。上位がブランチの中身を見るとき、この SHA を起点にしないと
  # squash merge では「ブランチの全履歴が未マージ」に見える。
  pr_oid="$(printf '%s\n' "$merged_prs" | awk 'NR == 1 { print $2 }')"
  keep "$weight" "$branch — マージ済み PR はあるが先端 SHA が一致しない（PR head の祖先でもない。ローカル ${local_oid:0:7} / PR head ${pr_oid:0:7}）${note}"
done

if [ "$dry_run" -eq 1 ]; then
  echo "=== 削除対象（--dry-run なので消していない） ==="
else
  # ブランチは SHA から戻せるが、worktree のディレクトリは戻せない。同じ場所へ
  # `git worktree add <path> <branch>` で作り直しても、ignore されていたファイルは復元されない。
  echo "=== 削除した（ブランチは git branch <name> <sha> で戻せる。worktree は戻せない） ==="
fi
if [ -n "$deleted" ]; then printf '%s' "$deleted"; else echo "  (なし)"; fi

echo "=== 残した（消したら失うものが少ない順） ==="
if [ -n "$kept" ]; then
  printf '%s' "$kept" | sort -t $'\t' -k1,1n -s | cut -f2-
else
  echo "  (なし)"
fi
