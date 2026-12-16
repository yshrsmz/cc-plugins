#!/usr/bin/env bash
# fetch-pr-review-data.sh の出力を stdin から読み、件数・レビュアー・編集状態・スレッドと
# 既存の返信・ボットの再レビュー判定の材料を JSON で標準出力に出す。GitHub には問い合わせない。
#
# 実行:
#   bash fetch-pr-review-data.sh <owner> <repo> <pr-number> | bash summarize-pr-review-data.sh [options]
# （chmod はしない。bash に渡して実行する）
#
# options:
#   --label <text>         ボットがサマリーに書く「レビューしたコミット」のラベル。
#                          既定は Greptile の "Last reviewed commit"。`<label>: ... commit/<sha>` の
#                          形から SHA を取り出す
#   --requested-at <time>  最新の再レビュー依頼の時刻（例: 2026-01-02T03:04:05Z）。
#                          省略すると、1 行で @ か / で始まる一般コメントのうち最新のものを使う

set -euo pipefail

label="Last reviewed commit"
requested_at=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --label)
      [ "$#" -ge 2 ] || { echo "--label には値が要ります" >&2; exit 2; }
      label="$2"
      shift
      ;;
    --requested-at)
      [ "$#" -ge 2 ] || { echo "--requested-at には値が要ります" >&2; exit 2; }
      requested_at="$2"
      shift
      ;;
    -h|--help)
      sed -n '2,15p' "${BASH_SOURCE[0]}"
      exit 0
      ;;
    *)
      echo "不明な引数: $1" >&2
      exit 2
      ;;
  esac
  shift
done

# 空のラベルは本文のどこにでも一致し、無関係な commit URL を拾う。
if [ -z "$label" ]; then
  echo "--label に空文字は使えません" >&2
  exit 2
fi

if [ -n "$requested_at" ] && ! [[ "$requested_at" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then
  echo "--requested-at は 2026-01-02T03:04:05Z の形で渡してください: $requested_at" >&2
  exit 2
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

jq --arg label "$label" --arg requested_at "$requested_at" -f "$script_dir/summarize-pr-review-data.jq"
