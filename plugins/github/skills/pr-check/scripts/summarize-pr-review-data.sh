#!/usr/bin/env bash
# fetch-pr-review-data.sh の出力を stdin から読み、PR の状態・CI の結果・件数・レビュアー・編集状態・
# スレッドと既存の返信・ボットの再レビュー判定の材料を JSON で標準出力に出す。GitHub には問い合わせない。
#
# 実行:
#   bash fetch-pr-review-data.sh <owner> <repo> <pr-number> | bash summarize-pr-review-data.sh [options]
# （chmod はしない。bash に渡して実行する）
#
# options:
#   --label <text>         ボットがサマリーに書く「レビューしたコミット」のラベル。繰り返して
#                          指定でき、指定すると既定を置き換える。既定は "Last reviewed commit"
#                          （Greptile）と "レビューした head"（review-agent）。`<label>: `<sha>`` か
#                          `<label>: ... commit/<sha>` の形から SHA を取り出す。HTML コメントの
#                          `reviewed=<sha>` はラベルに関係なく読む
#   --requested-at <time>  最新の再レビュー依頼の時刻（例: 2026-01-02T03:04:05Z）。
#                          省略すると、1 行で @ か / で始まる一般コメントのうち最新のものを使う

set -euo pipefail

labels=()
requested_at=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --label)
      [ "$#" -ge 2 ] || { echo "--label には値が要ります" >&2; exit 2; }
      labels+=("$2")
      shift
      ;;
    --requested-at)
      [ "$#" -ge 2 ] || { echo "--requested-at には値が要ります" >&2; exit 2; }
      requested_at="$2"
      shift
      ;;
    -h|--help)
      sed -n '2,17p' "${BASH_SOURCE[0]}"
      exit 0
      ;;
    *)
      echo "不明な引数: $1" >&2
      exit 2
      ;;
  esac
  shift
done

if [ "${#labels[@]}" -eq 0 ]; then
  labels=("Last reviewed commit" "レビューした head")
fi

# 空のラベルは本文のどこにでも一致し、無関係な commit URL を拾う。
for label in "${labels[@]}"; do
  if [ -z "$label" ]; then
    echo "--label に空文字は使えません" >&2
    exit 2
  fi
done

if [ -n "$requested_at" ] && ! [[ "$requested_at" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then
  echo "--requested-at は 2026-01-02T03:04:05Z の形で渡してください: $requested_at" >&2
  exit 2
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

labels_json="$(jq -n '$ARGS.positional' --args "${labels[@]}")"

# fetch が失敗すると stdin は空になる。jq は空の入力では何も出さずに成功するので、
# そのままだとパイプライン全体が成功に見える（呼び出し側が pipefail を付けていない限り）。
# 入力が JSON のオブジェクトであることを先に確かめ、そうでなければ失敗にする。
# -e はこの確認にだけ使う。整形の出力（false や null は出さない）には付けない。
input="$(mktemp)"
trap 'rm -f "$input"' EXIT
cat > "$input"
if ! jq -e 'type == "object"' "$input" >/dev/null 2>&1; then
  echo "入力が空か、JSON のオブジェクトではありません。fetch-pr-review-data.sh が失敗していないか確認してください" >&2
  exit 1
fi

jq --argjson labels "$labels_json" --arg requested_at "$requested_at" -f "$script_dir/summarize-pr-review-data.jq" "$input"
