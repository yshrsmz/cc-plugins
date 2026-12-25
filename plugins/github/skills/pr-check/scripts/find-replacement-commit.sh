#!/usr/bin/env bash
# 書き換えられた履歴で、ある commit の置き換え先を探し、JSON で標準出力に出す。
# リポジトリのチェックアウトの中で実行する。GitHub には問い合わせず、git を読むだけ。
#
# 実行: bash find-replacement-commit.sh <old-commit> <target>
# （chmod はしない。bash に渡して実行する）
#
#   <old-commit>  target の履歴に無い commit（報告に書かれた修正の commit、マージ後にベースブランチが
#                 書き換えられたときのマージの commit など）
#   <target>      置き換え先を探す履歴の先端（PR の head の SHA、origin/<base_ref> など）
#
# 候補は、old と target の共通の祖先より後にある target の first-parent の commit のうち、old が触れた
# ファイルのどれかに触れたもの。書き換えられたのは共通の祖先より後なので、置き換え先はこの中にある。
# 共通の祖先が無ければ（履歴全体が書き換えられた）target の履歴全体を見る。時刻の幅では絞らない。
# rebase は committer の時刻を変えるので、時刻の幅は置き換え先を取りこぼすか、無関係な commit を拾う。
#
# 照合は各候補の first parent との差分の patch id（`git patch-id --stable`）。マージの commit も
# first parent との差分で比べるので、squash でも merge でも同じ手順で照合できる。
# match は次の順に決める。どちらも 1 件に絞れなければ null。
#   patch_id                 … patch id が一致する候補がちょうど 1 件
#   subject_and_author_date  … 件名と author の時刻（rebase でも変わらない）がともに一致する候補が
#                              ちょうど 1 件。衝突の解消で差分が変わったときに当たる。引用する前に差分を読む
#
# 出力:
#   old        … ref、exists（このチェックアウトで読めるか）、sha、subject、author_date、patch_id
#   target     … ref、sha
#   in_target  … old が target の履歴にある（置き換えを探す必要が無い）
#   fork_point … 共通の祖先。無ければ null
#   candidates … 新しい順。sha、subject、author_date、committer_date、same_patch_id、same_subject、
#                same_author_date
#   match      … 置き換え先の sha か null
#   match_basis… patch_id / subject_and_author_date / null

set -euo pipefail

usage() {
  echo "usage: bash find-replacement-commit.sh <old-commit> <target>" >&2
}

if [ "$#" -ne 2 ]; then
  usage
  exit 2
fi

old_ref="$1"
target_ref="$2"

# git の引数に入るので、空の値、- で始まる値（オプションとして読まれる）、空白や制御文字を含む値を通さない。
# ref として正しいかは rev-parse に任せる。ブランチ名には + や ASCII 以外の文字も使える。
for ref in "$old_ref" "$target_ref"; do
  if [ -z "$ref" ] || [[ "$ref" == -* ]] || [[ "$ref" =~ [[:space:][:cntrl:]] ]]; then
    echo "commit には SHA か ref を渡してください: $ref" >&2
    exit 2
  fi
done

if ! target_sha="$(git rev-parse --verify --quiet "${target_ref}^{commit}")"; then
  echo "target の commit が見つかりません: $target_ref" >&2
  exit 1
fi

# マージの commit も first parent との差分を出す。最初の commit は空の木との差分になる。
# （`git diff-tree -m --first-parent` はマージの各親との差分を並べるので使わない）
diff_of() {
  local sha="$1"
  shift
  if git rev-parse --verify --quiet "${sha}^" >/dev/null; then
    git diff "$@" "${sha}^" "$sha"
  else
    git diff-tree --root --no-commit-id -r "$@" "$sha"
  fi
}

patch_id_of() {
  diff_of "$1" -p | git patch-id --stable | awk 'NR == 1 { print $1 }'
}

if ! old_sha="$(git rev-parse --verify --quiet "${old_ref}^{commit}")"; then
  # 読めない commit（取得していない、別のリポジトリの SHA、commit でない 16 進）は照合できない。
  jq -n --arg old "$old_ref" --arg target "$target_ref" --arg target_sha "$target_sha" '{
    old: {ref: $old, exists: false, sha: null, subject: null, author_date: null, patch_id: null},
    target: {ref: $target, sha: $target_sha},
    in_target: false, fork_point: null, candidates: [], match: null, match_basis: null
  }'
  exit 0
fi

old_subject="$(git log -1 --format=%s "$old_sha")"
old_author_date="$(git log -1 --format=%aI "$old_sha")"
old_patch_id="$(patch_id_of "$old_sha")"

emit() {
  jq -n \
    --arg old "$old_ref" --arg old_sha "$old_sha" --arg subject "$old_subject" \
    --arg author_date "$old_author_date" --arg patch_id "$old_patch_id" \
    --arg target "$target_ref" --arg target_sha "$target_sha" \
    --argjson in_target "$1" --arg fork "$2" --slurpfile candidates "$3" '
    ($candidates[0]) as $c
    | ([$c[] | select(.same_patch_id)]) as $by_patch
    | ([$c[] | select(.same_subject and .same_author_date)]) as $by_subject
    | (if ($by_patch | length) == 1 then {sha: $by_patch[0].sha, basis: "patch_id"}
       elif ($by_subject | length) == 1 then {sha: $by_subject[0].sha, basis: "subject_and_author_date"}
       else {sha: null, basis: null} end) as $m
    | {
        old: {ref: $old, exists: true, sha: $old_sha, subject: $subject, author_date: $author_date,
              patch_id: (if $patch_id == "" then null else $patch_id end)},
        target: {ref: $target, sha: $target_sha},
        in_target: $in_target,
        fork_point: (if $fork == "" then null else $fork end),
        candidates: $c,
        match: $m.sha,
        match_basis: $m.basis
      }'
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
echo '[]' > "$work/candidates.json"

if git merge-base --is-ancestor "$old_sha" "$target_sha"; then
  emit true "" "$work/candidates.json"
  exit 0
fi

fork="$(git merge-base "$old_sha" "$target_sha" || true)"
if [ -n "$fork" ]; then
  range="${fork}..${target_sha}"
else
  range="$target_sha"
fi

paths=()
# -z を付けないと、引用符や ASCII 以外の文字を含むファイル名は引用・エスケープされ、別のパスとして渡ってしまう。
while IFS= read -r -d '' path; do
  [ -n "$path" ] && paths+=("$path")
done < <(diff_of "$old_sha" --name-only -z)

# 何も変えない commit（空の commit）は触れたファイルが無いので、ファイルでは絞らない。
if [ "${#paths[@]}" -gt 0 ]; then
  # ファイル名の * や : を pathspec の記法として読ませない。
  shas="$(git --literal-pathspecs log --first-parent -m --format=%H "$range" -- "${paths[@]}")"
else
  shas="$(git log --first-parent --format=%H "$range")"
fi

: > "$work/lines.jsonl"
while IFS= read -r sha; do
  [ -n "$sha" ] || continue
  jq -n \
    --arg sha "$sha" \
    --arg subject "$(git log -1 --format=%s "$sha")" \
    --arg author_date "$(git log -1 --format=%aI "$sha")" \
    --arg committer_date "$(git log -1 --format=%cI "$sha")" \
    --arg patch_id "$(patch_id_of "$sha")" \
    --arg old_subject "$old_subject" --arg old_author_date "$old_author_date" --arg old_patch_id "$old_patch_id" '{
      sha: $sha, subject: $subject, author_date: $author_date, committer_date: $committer_date,
      # 空の patch id（差分の無い commit）どうしは一致とみなさない。
      same_patch_id: ($patch_id != "" and $patch_id == $old_patch_id),
      same_subject: ($subject == $old_subject),
      same_author_date: ($author_date == $old_author_date)
    }' >> "$work/lines.jsonl"
done <<< "$shas"
jq -s '.' "$work/lines.jsonl" > "$work/candidates.json"

emit false "$fork" "$work/candidates.json"
