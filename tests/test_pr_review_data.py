"""Regression tests for the pr-check scripts that collect and summarize review data."""

import copy
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "plugins/github/skills/pr-check/scripts"
FETCH = SCRIPTS / "fetch-pr-review-data.sh"
SUMMARIZE = SCRIPTS / "summarize-pr-review-data.sh"
OVERVIEW = SCRIPTS / "overview.jq"
CHANGES_SINCE = SCRIPTS / "changes-since.jq"
FIND_REPLACEMENT = SCRIPTS / "find-replacement-commit.sh"
BUNDLE = json.loads((ROOT / "tests/fixtures/pr-review-data/bundle.json").read_text())
HEAD = BUNDLE["pr"]["head_sha"]

# `gh api` を PR_PAGES（{endpoint: [page, ...]}）から答える。--paginate --slurp ならページの配列を、
# そうでなければ先頭ページを出す。graphql は実際の gh と同じく、クエリが `$endCursor` を
# 受け取るときだけ 2 ページ目以降を取りに行く。呼ばれた endpoint は GH_CALLS に追記する。
FAKE_GH = """#!/usr/bin/env bash
set -euo pipefail
printf '%s\\n' "$*" >> "$GH_CALLS"
python3 - "$@" <<'PY'
import json, os, sys
args = sys.argv[1:]
pages = json.loads(os.environ["PR_PAGES"])
assert args[0] == "api", args
endpoint = args[1]
if endpoint == "graphql":
    query = next(a for a in args if a.startswith("query="))
    found = pages["graphql"]
    if "$endCursor" not in query:
        found = found[:1]
else:
    found = pages[endpoint.split("?")[0]]
if "--paginate" in args and "--slurp" in args:
    print(json.dumps(found))
else:
    print(json.dumps(found[0]))
PY
"""


def thread(node_id, *comments):
    return {
        "id": node_id, "isResolved": False, "isOutdated": False,
        "path": "a.py", "line": 1, "originalLine": 1,
        "comments": {"totalCount": len(comments), "nodes": [
            {"id": f"C{c}", "databaseId": c, "createdAt": "2026-01-01T00:00:00Z",
             "author": {"login": "u"}, "body": "b"} for c in comments]},
    }


def graphql_page(*threads):
    return {"data": {"repository": {"pullRequest": {"reviewThreads": {
        "pageInfo": {"hasNextPage": False, "endCursor": None}, "nodes": list(threads)}}}}}


def run(cmd, stdin=None, env=None):
    return subprocess.run(cmd, input=stdin, env=env, capture_output=True, text=True, check=False)


class SummarizeTests(unittest.TestCase):
    def summarize(self, bundle=None, *args):
        result = run(["bash", str(SUMMARIZE), *args], stdin=json.dumps(bundle or BUNDLE))
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def bot(self, out, author):
        return next(b for b in out["re_review"]["bots"] if b["author"] == author)

    def test_counts_inline_comments_without_minimized_ones(self):
        inline = self.summarize()["inline_comments"]

        self.assertEqual(inline["count"], 4)
        self.assertNotIn(102, [c["id"] for c in inline["items"]])
        self.assertEqual(inline["reviewers"], ["alice", "github-actions[bot]", "me", "reviewer-bot[bot]"])
        self.assertEqual(inline["by_reviewer"], {"alice": 1, "github-actions[bot]": 1, "me": 1, "reviewer-bot[bot]": 1})
        self.assertEqual(inline["github_actions_count"], 1)
        # 新しい順。line が null なら original_line。
        self.assertEqual([c["id"] for c in inline["items"]], [103, 101, 104, 105])
        self.assertEqual(inline["items"][0]["line"], 10)
        self.assertEqual(inline["replies"], [{"id": 103, "author": "me", "in_reply_to_id": 101}])
        self.assertEqual({e["id"]: e["edit_delay_seconds"] for e in inline["edited"]}, {101: 1, 105: 14400})

    def test_keeps_only_the_latest_review_with_a_body_per_reviewer(self):
        reviews = self.summarize()["reviews"]

        self.assertEqual(reviews["count"], 4)
        self.assertEqual(reviews["reviewers"], ["alice", "copilot-pull-request-reviewer[bot]", "review-agent[bot]", "reviewer-bot[bot]"])
        # 本文の無い 203（APPROVED）と null の 205 は数えず、alice は 202 が最新。
        self.assertEqual([r["id"] for r in reviews["items"]], [207, 206, 202, 204])
        self.assertEqual(reviews["items"][0]["commit_id"], "2" * 40)

    def test_keeps_earlier_summaries_of_each_reviewer(self):
        # 最新のサマリーが再掲を省いたときに補えるよう、古いサマリーも本文ごと残す。件数には入れない。
        reviews = self.summarize()["reviews"]

        self.assertEqual([(r["id"], r["author"]) for r in reviews["earlier"]], [(201, "alice")])
        self.assertEqual(reviews["earlier"][0]["body"], "Old review.")
        self.assertEqual(reviews["count"], 4)

    def test_lists_earlier_summaries_newest_first_across_reviewers(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["reviews"].append({"id": 211, "submitted_at": "2026-01-01T08:00:00Z", "commit_id": "1" * 40,
                                  "user": {"login": "reviewer-bot[bot]", "type": "Bot"}, "state": "COMMENTED",
                                  "body": "Even older summary."})
        bundle["reviews"].append({"id": 212, "submitted_at": "2026-01-01T06:00:00Z", "commit_id": "1" * 40,
                                  "user": {"login": "alice", "type": "User"}, "state": "COMMENTED",
                                  "body": "Oldest review."})

        reviews = self.summarize(bundle)["reviews"]

        self.assertEqual([r["id"] for r in reviews["earlier"]], [211, 201, 212])
        self.assertEqual([r["id"] for r in reviews["items"]], [207, 206, 202, 204])

    def test_lists_general_comments_with_a_body(self):
        issue = self.summarize()["issue_comments"]

        self.assertEqual(issue["count"], 8)
        self.assertNotIn(305, [c["id"] for c in issue["items"]])
        self.assertEqual(issue["authors"], ["greptile-apps[bot]", "linear[bot]", "me", "review-agent[bot]", "worker-agent[bot]"])
        by_id = {c["id"]: c for c in issue["items"]}
        self.assertTrue(by_id[306]["by_viewer"])
        self.assertFalse(by_id[301]["by_viewer"])
        self.assertTrue(by_id[303]["looks_like_trigger"])
        self.assertFalse(by_id[306]["looks_like_trigger"])
        self.assertEqual(by_id[302]["edit_delay_seconds"], 2)
        self.assertEqual([e["id"] for e in issue["edited"]], [302, 308, 301])

    def test_flags_a_trigger_command_followed_by_a_policy(self):
        # 1 行目がトリガーで 2 行目以降に人の方針があるコメント。1 行だけのトリガーとは分け、
        # 再レビュー依頼の時刻の候補にもしない。
        out = self.summarize()
        by_id = {c["id"]: c for c in out["issue_comments"]["items"]}

        self.assertTrue(by_id[310]["trigger_with_text"])
        self.assertFalse(by_id[310]["looks_like_trigger"])
        self.assertFalse(by_id[303]["trigger_with_text"])
        self.assertFalse(by_id[306]["trigger_with_text"])
        self.assertEqual(out["re_review"]["requested_at"], "2026-01-01T14:30:00Z")

    def test_any_summary_pointing_at_head_counts_as_responded(self):
        # 新しいサマリー（302）は古いコミットを指し、古いサマリー（301）がその場で編集されて
        # HEAD を指している。並び順に関係なく対応済み。
        greptile = self.bot(self.summarize(), "greptile-apps[bot]")

        self.assertEqual(greptile["sha_check"], "match")
        self.assertEqual(greptile["reviewed_shas"], ["1111111aaaa", HEAD])

    def test_extracts_the_sha_after_the_label_not_other_commit_urls(self):
        # 301 はラベルより前に無関係な commit URL を含み、コミットタイトルに括弧がある。
        summary = next(s for s in self.bot(self.summarize(), "greptile-apps[bot]")["summaries"] if s["id"] == 301)

        self.assertEqual(summary["reviewed_sha"], HEAD)
        self.assertTrue(summary["points_at_head"])

    def test_lists_only_authors_that_write_review_summaries(self):
        # worker-agent の結果通知と本文の無いレビュー（スレッドへの返信）、linear の linkback は載せない。
        # 人のレビュー（alice）も、ラベルを書かない限り載せない。
        authors = {b["author"] for b in self.summarize()["re_review"]["bots"]}

        self.assertEqual(authors, {"greptile-apps[bot]", "reviewer-bot[bot]",
                                   "copilot-pull-request-reviewer[bot]", "review-agent[bot]"})

    def test_lists_a_human_whose_summary_carries_the_label(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["reviews"][1]["body"] = f"Last reviewed commit: [x](https://github.com/octo/widgets/commit/{HEAD})"

        alice = self.bot(self.summarize(bundle), "alice")

        self.assertEqual(alice["sha_check"], "match")

    def test_uses_the_review_commit_id_when_the_body_has_no_sha(self):
        # Copilot は本文に SHA を書かない。GitHub が記録した commit_id で判定する。
        copilot = self.bot(self.summarize(), "copilot-pull-request-reviewer[bot]")

        self.assertEqual(copilot["commit_check"], {"result": "match", "basis": "review_commit_id"})
        self.assertEqual(copilot["review_commit_check"], "match")
        self.assertEqual(copilot["sha_check"], "not_stated")
        self.assertEqual(copilot["review_commit_ids"], [HEAD])

    def test_reports_no_match_from_an_old_review_commit_id(self):
        bot = self.bot(self.summarize(), "reviewer-bot[bot]")

        self.assertEqual(bot["commit_check"], {"result": "no_match", "basis": "review_commit_id"})

    def test_reports_unknown_without_a_commit_id_or_sha(self):
        bundle = copy.deepcopy(BUNDLE)
        for r in bundle["reviews"]:
            r.pop("commit_id")

        bot = self.bot(self.summarize(bundle), "reviewer-bot[bot]")

        self.assertEqual(bot["commit_check"], {"result": "unknown", "basis": "none"})
        self.assertEqual(bot["review_commit_check"], "none")
        self.assertIsNone(bot["last_reviewed_commit"])

    def test_reads_the_reviewed_sha_from_an_html_comment_not_head(self):
        # 同じ HTML コメントの head= は拾わず、reviewed= を読む。
        summary = next(s for s in self.bot(self.summarize(), "review-agent[bot]")["summaries"] if s["id"] == 308)

        self.assertEqual(summary["reviewed_sha"], HEAD)

    def test_reads_a_backquoted_sha_after_the_label_before_later_commit_urls(self):
        # 同じ行の後ろにある commit URL ではなく、ラベル直後のバッククォートの SHA。
        summary = next(s for s in self.bot(self.summarize(), "review-agent[bot]")["summaries"] if s["id"] == 207)

        self.assertEqual(summary["reviewed_sha"], "2" * 40)
        self.assertFalse(summary["points_at_head"])

    def test_an_in_place_summary_at_head_counts_even_if_the_review_is_older(self):
        # formal review（207）は古い commit のまま、その場で編集された一般コメント（308）が HEAD を指す。
        review = self.bot(self.summarize(), "review-agent[bot]")

        self.assertEqual(review["review_commit_check"], "no_match")
        self.assertEqual(review["sha_check"], "match")
        self.assertEqual(review["commit_check"], {"result": "match", "basis": "summary_sha"})

    def test_takes_the_last_reviewed_commit_from_the_latest_activity(self):
        # その場で編集された一般コメント（308）が、それより前の formal review（207）より新しい commit を指す。
        self.assertEqual(self.bot(self.summarize(), "review-agent[bot]")["last_reviewed_commit"], HEAD)

        # formal review が最後に動いたものなら、その commit_id を使う。
        bundle = copy.deepcopy(BUNDLE)
        bundle["issue_comments"] = [c for c in bundle["issue_comments"] if c["id"] != 308]
        review = next(r for r in bundle["reviews"] if r["id"] == 207)
        self.assertEqual(self.bot(self.summarize(bundle), "review-agent[bot]")["last_reviewed_commit"], review["commit_id"])

    def test_matches_a_short_sha_by_prefix(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["issue_comments"][0]["body"] = "Last reviewed commit: [x](https://github.com/octo/widgets/commit/abcdef1)"

        self.assertEqual(self.bot(self.summarize(bundle), "greptile-apps[bot]")["sha_check"], "match")

    def test_reports_no_match_when_no_summary_points_at_head(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["issue_comments"] = [c for c in bundle["issue_comments"] if c["id"] != 301]

        greptile = self.bot(self.summarize(bundle), "greptile-apps[bot]")

        self.assertEqual(greptile["sha_check"], "no_match")
        self.assertEqual(greptile["reviewed_shas"], ["1111111aaaa"])

    def test_reports_not_stated_when_the_label_has_no_commit(self):
        # 抽出できないのは「一致しない」ではなく「書かれていない」。check 2 に回す。
        bot = self.bot(self.summarize(), "reviewer-bot[bot]")

        self.assertEqual(bot["sha_check"], "not_stated")
        self.assertEqual(bot["reviewed_shas"], [])
        self.assertFalse(bot["summaries"][0]["points_at_head"])

    def test_refuses_to_match_against_an_empty_head(self):
        # HEAD が空だと、照合がすべて外れるか（実装によっては）すべて一致する。黙って続けない。
        bundle = copy.deepcopy(BUNDLE)
        bundle["pr"]["head_sha"] = ""

        result = run(["bash", str(SUMMARIZE)], stdin=json.dumps(bundle))

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("head_sha is empty", result.stderr)

    def test_refuses_an_empty_label(self):
        # 空のラベルは本文のどこにでも一致し、無関係な commit URL を拾う。
        result = run(["bash", str(SUMMARIZE), "--label", ""], stdin=json.dumps(BUNDLE))

        self.assertEqual(result.returncode, 2)

    def test_uses_a_custom_label(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["issue_comments"].append({
            "id": 307, "html_url": "u", "created_at": "2026-01-01T18:00:00Z", "updated_at": "2026-01-01T18:00:00Z",
            "user": {"login": "other-bot[bot]", "type": "Bot"},
            "body": "Reviewed at (HEAD): [c](https://github.com/octo/widgets/commit/abcdef12)",
        })

        out = self.summarize(bundle, "--label", "Reviewed at (HEAD)")

        self.assertEqual(out["re_review"]["labels"], ["Reviewed at (HEAD)"])
        self.assertEqual(self.bot(out, "other-bot[bot]")["sha_check"], "match")
        # 指定すると既定を置き換える。Greptile のサマリーにはこのラベルが無く、formal review も
        # 出していないので、サマリーを書く作者として載らない。
        self.assertNotIn("greptile-apps[bot]", [b["author"] for b in out["re_review"]["bots"]])

    def test_accepts_several_labels(self):
        out = self.summarize(None, "--label", "Last reviewed commit", "--label", "Reviewed at")

        self.assertEqual(out["re_review"]["labels"], ["Last reviewed commit", "Reviewed at"])
        self.assertEqual(self.bot(out, "greptile-apps[bot]")["sha_check"], "match")

    def test_fails_on_input_that_is_not_a_bundle(self):
        # fetch が失敗すると stdin は空になる。jq は空の入力で成功するので、明示的に失敗させる。
        for stdin in ("", "\n  \n", "[]", "null", "{not json"):
            with self.subTest(stdin=stdin):
                result = run(["bash", str(SUMMARIZE)], stdin=stdin)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(result.stdout, "")

    def test_leaves_out_pending_reviews(self):
        # 自分の pending review は本文があっても submitted_at が null。再レビュー依頼（303）が
        # あるときに時刻を比べると、null が fromdateiso8601 に渡って全体が落ちていた。
        bundle = copy.deepcopy(BUNDLE)
        bundle["reviews"] += [
            {"id": 209, "submitted_at": None, "commit_id": HEAD, "user": {"login": "me", "type": "User"},
             "state": "PENDING", "body": f"Last reviewed commit: [x](https://github.com/octo/widgets/commit/{HEAD})"},
            {"id": 210, "submitted_at": "2026-01-01T20:00:00Z", "commit_id": HEAD,
             "user": {"login": "draft-bot[bot]", "type": "Bot"}, "state": "PENDING", "body": "Draft summary."},
        ]

        out = self.summarize(bundle)

        self.assertEqual(out["re_review"]["requested_at_source"], "detected")
        self.assertEqual(out["reviews"]["count"], self.summarize()["reviews"]["count"])
        self.assertNotIn("me", out["reviews"]["reviewers"])
        self.assertNotIn("draft-bot[bot]", out["reviews"]["reviewers"])
        authors = {b["author"] for b in out["re_review"]["bots"]}
        self.assertNotIn("me", authors)
        self.assertNotIn("draft-bot[bot]", authors)

    def test_compares_activity_with_the_latest_detected_request(self):
        re_review = self.summarize()["re_review"]

        self.assertEqual(re_review["requested_at"], "2026-01-01T14:30:00Z")
        self.assertEqual(re_review["requested_at_source"], "detected")
        greptile = {s["id"]: s for s in self.bot(self.summarize(), "greptile-apps[bot]")["summaries"]}
        self.assertTrue(greptile[301]["after_request"])
        self.assertTrue(greptile[301]["edited"])
        self.assertEqual(greptile[301]["edit_delay_seconds"], 32400)
        review = self.bot(self.summarize(), "reviewer-bot[bot]")["summaries"][0]
        self.assertEqual(review["source"], "review")
        self.assertFalse(review["after_request"])
        self.assertIsNone(review["updated_at"])

    def test_requested_at_argument_overrides_the_detected_request(self):
        out = self.summarize(None, "--requested-at", "2026-01-01T15:30:00Z")

        self.assertEqual(out["re_review"]["requested_at_source"], "argument")
        greptile = {s["id"]: s for s in self.bot(out, "greptile-apps[bot]")["summaries"]}
        self.assertFalse(greptile[301]["after_request"])
        self.assertTrue(greptile[302]["after_request"])

    def test_rejects_a_malformed_requested_at(self):
        result = run(["bash", str(SUMMARIZE), "--requested-at", "yesterday"], stdin=json.dumps(BUNDLE))

        self.assertEqual(result.returncode, 2)

    def test_leaves_requested_at_empty_without_a_trigger(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["issue_comments"] = [c for c in bundle["issue_comments"] if c["id"] != 303]

        out = self.summarize(bundle)

        self.assertIsNone(out["re_review"]["requested_at"])
        self.assertEqual(out["re_review"]["requested_at_source"], "none")
        self.assertIsNone(self.bot(out, "greptile-apps[bot]")["summaries"][0]["after_request"])

    def test_names_deleted_accounts_ghost(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["inline_comments"][0]["user"] = None
        bundle["review_threads"][0]["comments"]["nodes"][0]["author"] = None

        out = self.summarize(bundle)

        self.assertEqual(out["inline_comments"]["by_reviewer"]["ghost"], 1)
        self.assertEqual(out["threads"][0]["root_author"], "ghost")

    def test_passes_the_pr_state_through(self):
        pr = self.summarize()["pr"]

        self.assertEqual(pr["state"], "open")
        self.assertIsNone(pr["merged_at"])
        self.assertEqual(pr["base_ref"], "main")
        self.assertIsNone(pr["merge_commit_sha"])

    def test_counts_inline_thread_roots_apart_from_replies(self):
        inline = self.summarize()["inline_comments"]

        # 103 は 101 への返信。
        self.assertEqual(inline["root_count"], 3)
        self.assertEqual(inline["items"][0]["original_commit_id"], "0123456789abcdef0123456789abcdef01234567")

    def test_summarizes_ci_on_the_head(self):
        ci = self.summarize()["ci"]

        self.assertEqual(ci["head_sha"], HEAD)
        self.assertEqual(ci["count"], 6)
        self.assertEqual(ci["by_result"], {"fail": 2, "pass": 1, "pending": 2, "skipping": 1})
        # 失敗を先に、同じ区分の中は名前順。
        self.assertEqual([c["name"] for c in ci["items"]],
                         ["ci/legacy", "test", "build", "coverage", "deploy-preview", "lint"])
        by_name = {c["name"]: c for c in ci["items"]}
        self.assertEqual(by_name["test"], {
            "name": "test", "kind": "check_run", "id": 9001, "app": "github-actions",
            "status": "completed", "conclusion": "failure", "result": "fail",
            "url": "https://github.com/octo/widgets/actions/runs/1/job/9001",
            "started_at": "2026-01-01T16:00:00Z", "completed_at": "2026-01-01T16:05:00Z"})
        # details_url が無ければ html_url。
        self.assertEqual(by_name["build"]["url"], "https://github.com/octo/widgets/runs/9003")
        self.assertEqual(by_name["build"]["result"], "pending")
        # commit status は state を status と conclusion に分ける。
        self.assertEqual((by_name["ci/legacy"]["kind"], by_name["ci/legacy"]["status"], by_name["ci/legacy"]["conclusion"]),
                         ("status", "completed", "error"))
        self.assertEqual((by_name["coverage"]["status"], by_name["coverage"]["conclusion"], by_name["coverage"]["completed_at"]),
                         ("pending", None, None))

    def test_classifies_every_ci_conclusion(self):
        cases = {"success": "pass", "neutral": "pass", "skipped": "skipping", "cancelled": "cancel",
                 "failure": "fail", "timed_out": "fail", "action_required": "fail", "startup_failure": "fail",
                 "stale": "fail"}
        bundle = copy.deepcopy(BUNDLE)
        bundle["statuses"] = []
        bundle["check_runs"] = [
            {"id": i, "name": conclusion, "status": "completed", "conclusion": conclusion, "details_url": None,
             "html_url": "u", "app": None, "started_at": None, "completed_at": None}
            for i, conclusion in enumerate(cases)]
        bundle["check_runs"].append({"id": 99, "name": "queued", "status": "queued", "conclusion": None,
                                     "details_url": None, "html_url": "u", "app": None,
                                     "started_at": None, "completed_at": None})

        items = {c["name"]: c["result"] for c in self.summarize(bundle)["ci"]["items"]}

        self.assertEqual(items, {**cases, "queued": "pending"})

    def test_reports_no_ci_as_empty(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["check_runs"] = []
        bundle["statuses"] = []

        ci = self.summarize(bundle)["ci"]

        self.assertEqual((ci["count"], ci["by_result"], ci["items"]), (0, {}, []))

    def test_maps_threads_to_ids_and_existing_replies(self):
        threads = {t["thread_id"]: t for t in self.summarize()["threads"]}

        first = threads["PRRT_1"]
        self.assertEqual(first["root_comment_id"], 101)
        # GraphQL は `[bot]` を落とす。インラインコメントと同じ REST の login で書く。
        self.assertEqual(first["root_author"], "reviewer-bot[bot]")
        self.assertEqual(first["root_reviewer"], "reviewer-bot[bot]")
        self.assertFalse(first["is_resolved"])
        self.assertEqual(first["replies"], [{"comment_id": 103, "author": "me", "created_at": "2026-01-01T11:00:00Z", "body": "Fixed in 1234567."}])
        self.assertFalse(first["comments_truncated"])
        second = threads["PRRT_2"]
        self.assertEqual(second["line"], 7)
        self.assertTrue(second["is_outdated"])
        self.assertTrue(second["comments_truncated"])

    def test_keeps_the_head_line_apart_from_the_original_line(self):
        # outdated のスレッドは head に位置が無い。line は表示用に original_line で埋めるが、
        # head_line は null のまま渡し、元のコミットも添える。
        out = self.summarize()
        outdated = next(t for t in out["threads"] if t["thread_id"] == "PRRT_2")

        self.assertEqual((outdated["head_line"], outdated["original_line"], outdated["line"]), (None, 7, 7))
        self.assertEqual(outdated["original_commit_id"], "0123456789abcdef0123456789abcdef01234567")
        current = next(t for t in out["threads"] if t["thread_id"] == "PRRT_1")
        self.assertEqual((current["head_line"], current["original_line"]), (10, 10))

        reply = next(c for c in out["inline_comments"]["items"] if c["id"] == 103)
        self.assertEqual((reply["head_line"], reply["original_line"], reply["line"]), (None, 10, 10))

    def test_gives_no_head_line_to_a_comment_on_a_removed_line(self):
        # side: LEFT の line はベース側の行。head の行として渡さない。line は表示用に残す。
        bundle = copy.deepcopy(BUNDLE)
        bundle["inline_comments"][0]["side"] = "LEFT"

        out = self.summarize(bundle)

        item = next(c for c in out["inline_comments"]["items"] if c["id"] == 101)
        self.assertEqual((item["side"], item["head_line"], item["line"]), ("LEFT", None, 10))
        thread = next(t for t in out["threads"] if t["thread_id"] == "PRRT_1")
        self.assertEqual((thread["side"], thread["head_line"], thread["line"]), ("LEFT", None, 10))

    def test_takes_the_side_from_graphql_when_the_rest_root_is_missing(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["inline_comments"] = [c for c in bundle["inline_comments"] if c["id"] != 101]
        bundle["review_threads"][0]["diffSide"] = "LEFT"

        thread = next(t for t in self.summarize(bundle)["threads"] if t["thread_id"] == "PRRT_1")

        self.assertEqual((thread["side"], thread["head_line"]), ("LEFT", None))

    def test_keeps_the_head_line_on_the_right_side(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["inline_comments"][0]["side"] = "RIGHT"

        item = next(c for c in self.summarize(bundle)["inline_comments"]["items"] if c["id"] == 101)

        self.assertEqual((item["side"], item["head_line"]), ("RIGHT", 10))

    def test_marks_inline_comments_with_their_thread_and_outdated_state(self):
        items = {c["id"]: c for c in self.summarize()["inline_comments"]["items"]}

        self.assertEqual((items[101]["thread_id"], items[101]["is_outdated"]), ("PRRT_1", False))
        self.assertEqual((items[103]["thread_id"], items[103]["is_outdated"]), ("PRRT_1", False))
        self.assertEqual((items[105]["thread_id"], items[105]["is_outdated"]), ("PRRT_2", True))
        # スレッドの取得に現れないコメント（GitHub Actions の 104）は null。
        self.assertEqual((items[104]["thread_id"], items[104]["is_outdated"]), (None, None))

    def test_puts_a_reply_beyond_the_first_100_thread_comments_into_its_thread(self):
        # GraphQL はスレッドのコメントを 100 件までしか返さない（PRRT_2 は 150 件中 1 件）。
        # REST にだけある返信は、in_reply_to_id の起点のスレッドに入れる。
        bundle = copy.deepcopy(BUNDLE)
        reply = copy.deepcopy(bundle["inline_comments"][4])
        reply.update({"id": 150, "node_id": "PRRC_150", "in_reply_to_id": 105, "body": "Late reply"})
        bundle["inline_comments"].append(reply)

        item = next(c for c in self.summarize(bundle)["inline_comments"]["items"] if c["id"] == 150)

        self.assertEqual((item["thread_id"], item["is_outdated"]), ("PRRT_2", True))

    def with_copilot_inline_comment(self):
        bundle = copy.deepcopy(BUNDLE)
        comment = copy.deepcopy(bundle["inline_comments"][0])
        comment.update({"id": 106, "node_id": "PRRC_106", "user": {"login": "Copilot", "type": "Bot"},
                        "body": "Possible off-by-one."})
        bundle["inline_comments"].append(comment)
        thread = copy.deepcopy(bundle["review_threads"][0])
        thread["id"] = "PRRT_3"
        thread["comments"] = {"totalCount": 1, "nodes": [
            {"id": "PRRC_106", "databaseId": 106, "createdAt": comment["created_at"],
             "author": {"login": "copilot-pull-request-reviewer"}, "body": comment["body"]}]}
        bundle["review_threads"].append(thread)
        return bundle

    def test_groups_copilot_inline_comments_with_its_reviews(self):
        # Copilot はインラインコメントでは `Copilot`、レビューでは `copilot-pull-request-reviewer[bot]`、
        # GraphQL では `copilot-pull-request-reviewer` になる。1 人のレビュアーとして数える。
        out = self.summarize(self.with_copilot_inline_comment())
        name = "copilot-pull-request-reviewer[bot]"

        item = next(c for c in out["inline_comments"]["items"] if c["id"] == 106)
        self.assertEqual((item["author"], item["reviewer"]), ("Copilot", name))
        self.assertEqual(out["inline_comments"]["by_reviewer"][name], 1)
        self.assertNotIn("Copilot", out["inline_comments"]["reviewers"])
        thread = next(t for t in out["threads"] if t["thread_id"] == "PRRT_3")
        self.assertEqual((thread["root_author"], thread["root_reviewer"]), ("Copilot", name))
        copilot = next(p for p in out["participants"] if p["reviewer"] == name)
        self.assertEqual(copilot, {"reviewer": name, "logins": ["Copilot", name], "is_pr_author": False,
                                   "inline_threads": 1, "inline_replies": 0, "reviews": 1, "issue_comments": 0})
        self.assertNotIn("Copilot", [p["reviewer"] for p in out["participants"]])

    def test_groups_a_bot_under_one_reviewer_for_re_review(self):
        bundle = self.with_copilot_inline_comment()
        # 別名の login で書かれた印つきのサマリーも、同じボットの判定に入る。
        bundle["issue_comments"].append({
            "id": 399, "created_at": "2026-01-01T20:00:00Z", "updated_at": "2026-01-01T20:00:00Z",
            "user": {"login": "Copilot", "type": "Bot"}, "html_url": "https://example.invalid/c/399",
            "body": f"<!-- reviewed={HEAD} -->\nSummary"})

        bots = [b for b in self.summarize(bundle)["re_review"]["bots"]
                if b["author"] == "copilot-pull-request-reviewer[bot]"]

        self.assertEqual(len(bots), 1)
        self.assertEqual(bots[0]["logins"], ["Copilot", "copilot-pull-request-reviewer[bot]"])
        self.assertEqual(bots[0]["sha_check"], "match")
        self.assertEqual([s["login"] for s in bots[0]["summaries"]], ["Copilot", "copilot-pull-request-reviewer[bot]"])

    def test_counts_participants_per_reviewer(self):
        participants = {p["reviewer"]: p for p in self.summarize()["participants"]}

        self.assertEqual(participants["reviewer-bot[bot]"]["inline_threads"], 1)
        self.assertEqual(participants["me"]["inline_replies"], 1)
        # alice は最新のサマリー 202 と以前の 201 を書いた。インラインのスレッドは 105。
        self.assertEqual((participants["alice"]["reviews"], participants["alice"]["inline_threads"]), (2, 1))

    def test_flags_the_pr_author_among_participants(self):
        # 作者は返信や結果の報告を書くので participants に入る。レビュアーとして数えるかの材料にする。
        participants = {p["reviewer"]: p for p in self.summarize()["participants"]}

        self.assertTrue(participants["me"]["is_pr_author"])
        self.assertEqual([r for r, p in participants.items() if p["is_pr_author"]], ["me"])

    def test_flags_no_participant_without_a_pr_author(self):
        bundle = copy.deepcopy(BUNDLE)
        del bundle["pr"]["author"]

        participants = self.summarize(bundle)["participants"]

        self.assertFalse(any(p["is_pr_author"] for p in participants))

    def test_keeps_the_latest_approval_or_change_request_per_reviewer(self):
        # alice は変更を要求（201）した後にコメント（202）と承認（203）をした。コメントは状態を変えない。
        # 本文の無い承認（203、205）も数える。
        states = {s["reviewer"]: s for s in self.summarize()["review_states"]}

        self.assertEqual(sorted(states), ["alice", "bob"])
        self.assertEqual((states["alice"]["state"], states["alice"]["submitted_at"]), ("APPROVED", "2026-01-01T14:00:00Z"))
        self.assertEqual(states["bob"]["state"], "APPROVED")
        self.assertEqual(states["alice"]["commit_id"], BUNDLE["reviews"][2]["commit_id"])
        self.assertFalse(states["alice"]["at_head"])

    def test_marks_a_review_state_on_the_head(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["reviews"].append({"id": 213, "submitted_at": "2026-01-01T21:00:00Z", "commit_id": HEAD,
                                  "user": {"login": "alice", "type": "User"}, "state": "CHANGES_REQUESTED", "body": ""})

        states = {s["reviewer"]: s for s in self.summarize(bundle)["review_states"]}

        self.assertEqual((states["alice"]["state"], states["alice"]["at_head"]), ("CHANGES_REQUESTED", True))
        self.assertFalse(states["bob"]["at_head"])

    def test_a_dismissed_review_replaces_the_approval(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["reviews"].append({"id": 214, "submitted_at": "2026-01-01T22:00:00Z", "commit_id": HEAD,
                                  "user": {"login": "bob", "type": "User"}, "state": "DISMISSED", "body": ""})

        states = {s["reviewer"]: s for s in self.summarize(bundle)["review_states"]}

        self.assertEqual(states["bob"]["state"], "DISMISSED")

    def test_groups_a_bot_approval_under_one_reviewer(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["reviews"].append({"id": 215, "submitted_at": "2026-01-01T23:00:00Z", "commit_id": HEAD,
                                  "user": {"login": "copilot-pull-request-reviewer[bot]", "type": "Bot"},
                                  "state": "APPROVED", "body": ""})
        bundle["reviews"].append({"id": 216, "submitted_at": "2026-01-01T20:00:00Z", "commit_id": HEAD,
                                  "user": {"login": "me", "type": "User"}, "state": "PENDING", "body": ""})

        states = {s["reviewer"]: s for s in self.summarize(bundle)["review_states"]}

        copilot = states["copilot-pull-request-reviewer[bot]"]
        self.assertEqual((copilot["is_bot"], copilot["at_head"]), (True, True))
        self.assertNotIn("me", states)

    def test_links_each_summary_to_the_threads_submitted_with_it(self):
        # サマリーが指摘の見出しを載せなくても、一緒に出されたスレッドの起点で照合できるようにする。
        # 102 も 204 と一緒に出されたが、minimized なので数えない。
        out = self.summarize()
        reviews = {r["id"]: r for r in out["reviews"]["items"] + out["reviews"]["earlier"]}

        self.assertEqual(reviews[204]["inline_root_ids"], [101])
        self.assertEqual(reviews[201]["inline_root_ids"], [105])
        self.assertEqual(reviews[206]["inline_root_ids"], [])
        threads = {t["thread_id"]: t for t in out["threads"]}
        self.assertEqual((threads["PRRT_1"]["review_id"], threads["PRRT_2"]["review_id"]), (204, 201))
        items = {c["id"]: c for c in out["inline_comments"]["items"]}
        self.assertEqual((items[101]["review_id"], items[103]["review_id"]), (204, None))

    def test_leaves_replies_out_of_the_threads_of_a_summary(self):
        # 返信も同じレビューで出されることがある。サマリーの指摘として数えるのはスレッドの起点だけ。
        bundle = copy.deepcopy(BUNDLE)
        bundle["inline_comments"][2]["pull_request_review_id"] = 204

        reviews = {r["id"]: r for r in self.summarize(bundle)["reviews"]["items"]}

        self.assertEqual(reviews[204]["inline_root_ids"], [101])

    def test_keeps_the_diff_hunk_of_each_thread_root(self):
        # outdated のスレッドでも、指摘したときのコードを git を使わずに読めるようにする。
        threads = {t["thread_id"]: t for t in self.summarize()["threads"]}

        self.assertEqual(threads["PRRT_2"]["diff_hunk"], BUNDLE["inline_comments"][4]["diff_hunk"])
        self.assertTrue(threads["PRRT_2"]["diff_hunk"].endswith('y = x["a"]'))
        self.assertEqual(threads["PRRT_1"]["diff_hunk"], BUNDLE["inline_comments"][0]["diff_hunk"])

    def test_keeps_the_start_of_a_comment_on_several_lines(self):
        # 105 は元の commit の 6〜7 行目への指摘で、outdated なので head には位置が無い。
        # ハンクの末尾の何行が指摘の範囲かを original_start_line で決められるようにする。
        out = self.summarize()
        threads = {t["thread_id"]: t for t in out["threads"]}

        self.assertEqual((threads["PRRT_2"]["original_start_line"], threads["PRRT_2"]["original_line"],
                          threads["PRRT_2"]["head_start_line"]), (6, 7, None))
        self.assertEqual((threads["PRRT_1"]["original_start_line"], threads["PRRT_1"]["head_start_line"]), (None, None))
        item = next(c for c in out["inline_comments"]["items"] if c["id"] == 105)
        self.assertEqual((item["original_start_line"], item["head_start_line"]), (6, None))

    def test_keeps_the_head_start_line_on_the_right_side_only(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["inline_comments"][0].update({"start_line": 8, "original_start_line": 8, "start_side": "RIGHT"})
        bundle["inline_comments"][4].update({"start_line": 5, "start_side": "LEFT"})

        threads = {t["thread_id"]: t for t in self.summarize(bundle)["threads"]}

        self.assertEqual(threads["PRRT_1"]["head_start_line"], 8)
        self.assertIsNone(threads["PRRT_2"]["head_start_line"])

    def test_gives_no_diff_hunk_when_the_rest_root_is_missing(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["inline_comments"] = [c for c in bundle["inline_comments"] if c["id"] != 101]

        thread = next(t for t in self.summarize(bundle)["threads"] if t["thread_id"] == "PRRT_1")

        self.assertEqual((thread["diff_hunk"], thread["review_id"]), (None, None))


class OverviewTests(unittest.TestCase):
    def overview(self, bundle=None):
        summary = run(["bash", str(SUMMARIZE)], stdin=json.dumps(bundle or BUNDLE))
        self.assertEqual(summary.returncode, 0, summary.stderr)
        result = run(["jq", "-f", str(OVERVIEW)], stdin=summary.stdout)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(summary.stdout), json.loads(result.stdout)

    def test_drops_every_body(self):
        def keys(value):
            if isinstance(value, dict):
                for k, v in value.items():
                    yield k
                    yield from keys(v)
            elif isinstance(value, list):
                for v in value:
                    yield from keys(v)

        _, overview = self.overview()

        self.assertFalse({"body", "root_body"} & set(keys(overview)))

    def test_copies_the_counts_from_the_summary(self):
        summary, overview = self.overview()

        self.assertEqual(overview["inline_comments"]["count"], summary["inline_comments"]["count"])
        self.assertEqual(overview["inline_comments"]["root_count"], summary["inline_comments"]["root_count"])
        self.assertEqual(overview["reviews"]["count"], summary["reviews"]["count"])
        self.assertEqual(overview["issue_comments"]["count"], summary["issue_comments"]["count"])
        self.assertEqual(overview["participants"], summary["participants"])
        self.assertEqual(len(overview["threads"]), len(summary["threads"]))
        self.assertEqual([r["id"] for r in overview["reviews"]["earlier"]],
                         [r["id"] for r in summary["reviews"]["earlier"]])
        self.assertEqual(overview["review_states"], summary["review_states"])
        self.assertEqual(overview["pr"]["author"], "me")

    def test_shows_the_first_line_without_html_comments_and_the_length(self):
        bundle = copy.deepcopy(BUNDLE)
        bundle["reviews"][5]["body"] = "<!-- overview\nv2 -->\n\n### Changes recommended\n\nDetails"

        _, overview = self.overview(bundle)

        review = next(r for r in overview["reviews"]["items"] if r["id"] == 206)
        self.assertEqual(review["first_line"], "### Changes recommended")
        self.assertEqual(review["body_chars"], len(bundle["reviews"][5]["body"]))

    def test_keeps_the_thread_location_and_state(self):
        _, overview = self.overview()

        outdated = next(t for t in overview["threads"] if t["thread_id"] == "PRRT_2")
        self.assertEqual((outdated["head_line"], outdated["original_line"], outdated["is_outdated"]), (None, 7, True))
        first = next(t for t in overview["threads"] if t["thread_id"] == "PRRT_1")
        self.assertEqual((first["reply_count"], first["reply_authors"]), (1, ["me"]))

    def test_keeps_the_commit_and_review_of_each_thread_but_not_the_hunk(self):
        # outdated のスレッドの確認に要る commit を概要だけで取れるようにする。ハンクは本文と同じく summary から読む。
        summary, overview = self.overview()

        for seen, full in zip(overview["threads"], summary["threads"]):
            with self.subTest(thread=full["thread_id"]):
                self.assertEqual(seen["original_commit_id"], full["original_commit_id"])
                self.assertEqual(seen["review_id"], full["review_id"])
                self.assertEqual(seen["original_start_line"], full["original_start_line"])
                self.assertNotIn("diff_hunk", seen)
        review = next(r for r in overview["reviews"]["items"] if r["id"] == 204)
        self.assertEqual(review["inline_root_ids"], [101])

    def test_lists_only_checks_that_did_not_pass(self):
        summary, overview = self.overview()

        expected = [c["name"] for c in summary["ci"]["items"] if c["result"] in ("fail", "cancel", "pending")]
        self.assertTrue(expected)
        self.assertEqual([c["name"] for c in overview["ci"]["not_passing"]], expected)
        self.assertEqual(overview["ci"]["by_result"], summary["ci"]["by_result"])


    def test_keeps_the_commits_each_bot_reviewed(self):
        # マージ済みの PR で、最後にレビューした commit を概要だけから名指せるようにする。
        summary, overview = self.overview()

        for bot in summary["re_review"]["bots"]:
            with self.subTest(bot=bot["author"]):
                seen = next(b for b in overview["re_review"]["bots"] if b["author"] == bot["author"])
                self.assertEqual(seen["review_commit_ids"], bot["review_commit_ids"])
                self.assertEqual(seen["last_reviewed_commit"], bot["last_reviewed_commit"])
                self.assertEqual(seen["reviewed_shas"], bot["reviewed_shas"])
        self.assertTrue(any(b["review_commit_ids"] for b in overview["re_review"]["bots"]))

class ChangesSinceTests(unittest.TestCase):
    def summary(self, bundle=None):
        result = run(["bash", str(SUMMARIZE)], stdin=json.dumps(bundle or BUNDLE))
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def changes(self, old, new):
        with tempfile.TemporaryDirectory(prefix="changes-since-test-") as tmp:
            paths = []
            for name, value in (("old.json", old), ("new.json", new)):
                path = Path(tmp) / name
                path.write_text(json.dumps(value))
                paths.append(str(path))
            result = run(["jq", "-n", "--slurpfile", "old", paths[0], "--slurpfile", "new", paths[1],
                          "-f", str(CHANGES_SINCE)])
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_reports_nothing_when_nothing_changed(self):
        out = self.changes(self.summary(), self.summary())

        self.assertEqual((out["issue_comments"], out["inline_comments"], out["reviews"], out["threads"]), ([], [], [], []))
        self.assertFalse(out["head"]["changed"])

    def test_lists_comments_posted_or_edited_since(self):
        later = copy.deepcopy(BUNDLE)
        later["issue_comments"].append({"id": 320, "created_at": "2026-01-02T00:00:00Z", "updated_at": "2026-01-02T00:00:00Z",
                                        "user": {"login": "me", "type": "User"}, "html_url": "u320", "body": "Outcomes"})
        edited = next(c for c in later["issue_comments"] if c["id"] == 306)
        edited["updated_at"] = "2026-01-02T01:00:00Z"
        reply = copy.deepcopy(later["inline_comments"][2])
        reply.update({"id": 130, "node_id": "PRRC_130", "created_at": "2026-01-02T00:00:00Z",
                      "updated_at": "2026-01-02T00:00:00Z", "body": "Fixed in 7654321."})
        later["inline_comments"].append(reply)

        out = self.changes(self.summary(), self.summary(later))

        self.assertEqual({(c["id"], c["change"]) for c in out["issue_comments"]}, {(320, "new"), (306, "edited")})
        self.assertTrue(next(c for c in out["issue_comments"] if c["id"] == 320)["by_viewer"])
        self.assertEqual([(c["id"], c["change"], c["thread_id"]) for c in out["inline_comments"]], [(130, "new", "PRRT_1")])

    def test_lists_new_reviews_threads_and_resolve_changes(self):
        later = copy.deepcopy(BUNDLE)
        later["reviews"].append({"id": 230, "submitted_at": "2026-01-02T00:00:00Z", "commit_id": HEAD,
                                 "user": {"login": "alice", "type": "User"}, "state": "COMMENTED", "body": "One more."})
        later["review_threads"][0]["isResolved"] = True
        later["review_threads"].append(thread("PRRT_9", 105))
        later["pr"]["head_sha"] = "f" * 40

        out = self.changes(self.summary(), self.summary(later))

        self.assertEqual([(r["id"], r["change"]) for r in out["reviews"]], [(230, "new")])
        self.assertEqual({(t["thread_id"], t["change"]) for t in out["threads"]}, {("PRRT_1", "resolved"), ("PRRT_9", "new")})
        self.assertEqual((out["head"]["before"], out["head"]["after"], out["head"]["changed"]), (HEAD, "f" * 40, True))


    def test_lists_a_review_summary_whose_body_was_edited(self):
        # レビューには編集の時刻が無い。同じ id で本文が変わったものを edited として返す。
        later = copy.deepcopy(BUNDLE)
        next(r for r in later["reviews"] if r["id"] == 206)["body"] = "## Pull request overview\nOne more finding."

        out = self.changes(self.summary(), self.summary(later))

        self.assertEqual([(r["id"], r["change"]) for r in out["reviews"]], [(206, "edited")])


class FindReplacementCommitTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="find-replacement-test-")
        self.repo = Path(self.tmp.name)
        self.date = 1767225600
        self.git("init", "-q", "-b", "main")
        self.commit("a.txt", "a\n", "init")

    def tearDown(self):
        self.tmp.cleanup()

    def git(self, *args, date=None):
        env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.com",
                   GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.com",
                   GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")
        # rebase は author の時刻を残し、committer の時刻を変える。それを再現できるよう時刻を渡す。
        self.date += 60
        env["GIT_COMMITTER_DATE"] = f"{self.date} +0000"
        env["GIT_AUTHOR_DATE"] = f"{date or self.date} +0000"
        result = run(["git", "-C", str(self.repo), *args], env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def commit(self, path, text, subject, date=None):
        (self.repo / path).write_text(text)
        self.git("add", path)
        self.git("commit", "-q", "-m", subject, date=date)
        return self.git("rev-parse", "HEAD")

    def find(self, *args):
        result = run(["bash", str(FIND_REPLACEMENT), *args], env=dict(os.environ, GIT_DIR=str(self.repo / ".git")))
        return result

    def found(self, old, target):
        result = self.find(old, target)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_finds_a_rebased_commit_by_patch_id(self):
        # 報告に書かれた commit（old）が、rebase で別の SHA になって head にある。
        self.git("checkout", "-q", "-b", "feat")
        old = self.commit("b.txt", "b\n", "fix: add b", date=1767230000)
        self.git("checkout", "-q", "main")
        self.commit("c.txt", "c\n", "chore: add c")
        self.git("checkout", "-q", "-b", "feat2")
        new = self.commit("b.txt", "b\n", "fix: add b", date=1767230000)

        out = self.found(old, new)

        self.assertFalse(out["in_target"])
        self.assertEqual((out["match"], out["match_basis"]), (new, "patch_id"))
        # c.txt にしか触れていない commit は候補にしない。
        self.assertEqual([c["sha"] for c in out["candidates"]], [new])
        self.assertTrue(out["candidates"][0]["same_author_date"])

    def test_finds_a_merge_commit_replaced_on_a_rewritten_base(self):
        # マージの後にベースブランチが書き換えられ、マージの commit が作り直された。
        self.git("checkout", "-q", "-b", "feat")
        self.commit("b.txt", "b\n", "fix: add b")
        self.git("checkout", "-q", "main")
        self.commit("c.txt", "c\n", "chore: add c")
        self.git("merge", "-q", "--no-ff", "feat", "-m", "Merge feat")
        old = self.git("rev-parse", "HEAD")
        self.git("reset", "-q", "--hard", "HEAD~1")
        self.commit("z.txt", "z\n", "chore: add z")
        self.git("merge", "-q", "--no-ff", "feat", "-m", "Merge feat")
        new = self.git("rev-parse", "HEAD")

        out = self.found(old, "main")

        self.assertEqual((out["match"], out["match_basis"]), (new, "patch_id"))
        self.assertIsNotNone(out["fork_point"])

    def test_falls_back_to_the_subject_and_author_date_when_the_diff_changed(self):
        # 衝突の解消で差分が変わると patch id は一致しない。rebase でも変わらない件名と author の時刻で探す。
        self.git("checkout", "-q", "-b", "feat")
        old = self.commit("a.txt", "a\nb\n", "fix: extend a", date=1767230000)
        self.git("checkout", "-q", "main")
        self.commit("a.txt", "x\n", "chore: rewrite a")
        new = self.commit("a.txt", "x\nb\n", "fix: extend a", date=1767230000)

        out = self.found(old, "main")

        self.assertEqual((out["match"], out["match_basis"]), (new, "subject_and_author_date"))
        self.assertFalse(next(c for c in out["candidates"] if c["sha"] == new)["same_patch_id"])

    def test_gives_no_match_when_two_candidates_share_the_patch_id(self):
        self.git("checkout", "-q", "-b", "feat")
        old = self.commit("b.txt", "b\n", "fix: add b")
        self.git("checkout", "-q", "main")
        self.commit("b.txt", "b\n", "fix: add b again")
        self.git("rm", "-q", "b.txt")
        self.git("commit", "-q", "-m", "revert b")
        self.commit("b.txt", "b\n", "fix: add b once more")

        out = self.found(old, "main")

        self.assertEqual(sum(c["same_patch_id"] for c in out["candidates"]), 2)
        self.assertEqual((out["match"], out["match_basis"]), (None, None))

    def test_reports_a_commit_already_in_the_target(self):
        old = self.git("rev-parse", "HEAD")
        self.commit("b.txt", "b\n", "fix: add b")

        out = self.found(old, "main")

        self.assertEqual((out["in_target"], out["candidates"], out["match"]), (True, [], None))

    def test_reports_a_commit_that_cannot_be_read(self):
        out = self.found("0123456789abcdef0123456789abcdef01234567", "main")

        self.assertEqual((out["old"]["exists"], out["candidates"], out["match"]), (False, [], None))

    def test_finds_a_commit_touching_a_file_with_a_quoted_name(self):
        # git は ASCII 以外の文字や引用符を含むファイル名を -z なしでは引用する。そのまま渡すと別のパスになる。
        self.git("checkout", "-q", "-b", "feat")
        old = self.commit("修正 \"a\".txt", "b\n", "fix: add the file")
        self.git("checkout", "-q", "main")
        self.commit("c.txt", "c\n", "chore: add c")
        new = self.commit("修正 \"a\".txt", "b\n", "fix: add the file")

        out = self.found(old, "main")

        self.assertEqual((out["match"], out["match_basis"]), (new, "patch_id"))

    def test_accepts_branch_names_with_plus_signs_and_non_ascii_characters(self):
        self.git("checkout", "-q", "-b", "feat")
        old = self.commit("b.txt", "b\n", "fix: add b")
        for branch in ("release/1.0+hotfix", "修正"):
            with self.subTest(branch=branch):
                self.git("checkout", "-q", "-b", branch, "main")
                new = self.commit("b.txt", "b\n", "fix: add b")

                self.assertEqual(self.found(old, branch)["match"], new)

    def test_rejects_arguments_that_look_like_options(self):
        for args in (("--all", "main"), ("main", "-n1"), ("main",), ("main", "a b"), ("", "main"), ("main", "a\tb")):
            with self.subTest(args=args):
                self.assertEqual(self.find(*args).returncode, 2)

    def test_fails_on_a_missing_target(self):
        self.assertEqual(self.find("main", "nosuchbranch").returncode, 1)


class FetchTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="pr-review-data-test-")
        base = Path(self.tmp.name)
        self.bin = base / "bin"
        self.bin.mkdir()
        (self.bin / "gh").write_text(FAKE_GH)
        os.chmod(self.bin / "gh", 0o755)
        self.calls = base / "calls.txt"
        self.calls.touch()

    def tearDown(self):
        self.tmp.cleanup()

    def fetch(self, pages, *args):
        env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}",
                   PR_PAGES=json.dumps(pages), GH_CALLS=str(self.calls))
        return run(["bash", str(FETCH), *args], env=env)

    def pages(self):
        base = "repos/octo/widgets"
        return {
            f"{base}/pulls/12": [{"head": {"sha": HEAD}, "base": {"ref": "main"},
                                  "html_url": "https://github.com/octo/widgets/pull/12",
                                  "user": {"login": "worker-agent[bot]"},
                                  "state": "closed", "draft": False, "merged_at": "2026-01-02T00:00:00Z",
                                  "closed_at": "2026-01-02T00:00:00Z", "merge_commit_sha": "9" * 40}],
            # 2 ページに分かれた応答を 1 つの配列に平らにすること。
            f"{base}/pulls/12/comments": [[{"id": 1}, {"id": 2}], [{"id": 3}]],
            f"{base}/pulls/12/reviews": [[{"id": 4}], [{"id": 5}]],
            f"{base}/issues/12/comments": [[], [{"id": 6}]],
            "user": [{"login": "me"}],
            "graphql": [graphql_page(thread("T1", 1)), graphql_page(thread("T2", 2))],
            f"{base}/commits/{HEAD}/check-runs": [{"total_count": 2, "check_runs": [{"id": 7}]},
                                                  {"total_count": 2, "check_runs": [{"id": 8}]}],
            f"{base}/commits/{HEAD}/status": [{"state": "success", "statuses": [{"id": 9}]}],
        }

    def test_flattens_every_page_into_one_bundle(self):
        result = self.fetch(self.pages(), "octo", "widgets", "12")

        self.assertEqual(result.returncode, 0, result.stderr)
        bundle = json.loads(result.stdout)
        # merged_at があれば state は merged（REST の state は closed のまま）。
        self.assertEqual(bundle["pr"], {"owner": "octo", "repo": "widgets", "number": 12, "head_sha": HEAD,
                                        "url": "https://github.com/octo/widgets/pull/12",
                                        "author": "worker-agent[bot]", "state": "merged",
                                        "draft": False, "merged_at": "2026-01-02T00:00:00Z",
                                        "closed_at": "2026-01-02T00:00:00Z", "base_ref": "main",
                                        "merge_commit_sha": "9" * 40})
        self.assertEqual(bundle["viewer"], "me")
        self.assertEqual([c["id"] for c in bundle["inline_comments"]], [1, 2, 3])
        self.assertEqual([r["id"] for r in bundle["reviews"]], [4, 5])
        self.assertEqual([c["id"] for c in bundle["issue_comments"]], [6])
        # gh は `$endCursor` を受け取るクエリでだけ次のページを取る。
        self.assertEqual([t["id"] for t in bundle["review_threads"]], ["T1", "T2"])
        # CI は head の check run（ページを平らにする）と commit status。
        self.assertEqual([c["id"] for c in bundle["check_runs"]], [7, 8])
        self.assertEqual([s["id"] for s in bundle["statuses"]], [9])

    def test_reports_closed_and_open_states(self):
        for state, merged_at, expected in (("closed", None, "closed"), ("open", None, "open")):
            with self.subTest(state=state):
                pages = self.pages()
                pages["repos/octo/widgets/pulls/12"][0].update(state=state, merged_at=merged_at)

                result = self.fetch(pages, "octo", "widgets", "12")

                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads(result.stdout)["pr"]["state"], expected)

    def test_passes_the_merge_commit_only_for_a_merged_pr(self):
        # 開いている PR の merge_commit_sha は試しに作ったマージで、ベースブランチには無い。
        for state, merged_at, expected in (("open", None, None), ("closed", None, None),
                                           ("closed", "2026-01-02T00:00:00Z", "9" * 40)):
            with self.subTest(state=state, merged_at=merged_at):
                pages = self.pages()
                pages["repos/octo/widgets/pulls/12"][0].update(state=state, merged_at=merged_at)

                result = self.fetch(pages, "octo", "widgets", "12")

                self.assertEqual(result.returncode, 0, result.stderr)
                pr = json.loads(result.stdout)["pr"]
                self.assertEqual(pr["merge_commit_sha"], expected)
                self.assertEqual(pr["base_ref"], "main")

    def test_names_a_deleted_pr_author_ghost(self):
        pages = self.pages()
        pages["repos/octo/widgets/pulls/12"][0]["user"] = None

        result = self.fetch(pages, "octo", "widgets", "12")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["pr"]["author"], "ghost")

    def test_fails_without_a_head_sha(self):
        # head が取れないと CI を取る先が決まらない。空の CI を返さずに失敗する。
        pages = self.pages()
        pages["repos/octo/widgets/pulls/12"][0]["head"] = {"sha": None}

        result = self.fetch(pages, "octo", "widgets", "12")

        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")
        self.assertNotIn("check-runs", self.calls.read_text())

    def test_output_feeds_the_summarizer(self):
        fetched = self.fetch(self.pages(), "octo", "widgets", "12")
        summary = run(["bash", str(SUMMARIZE)], stdin=fetched.stdout)

        self.assertEqual(summary.returncode, 0, summary.stderr)
        self.assertEqual(json.loads(summary.stdout)["inline_comments"]["count"], 3)

    def test_fails_when_gh_fails(self):
        pages = self.pages()
        del pages["repos/octo/widgets/issues/12/comments"]

        result = self.fetch(pages, "octo", "widgets", "12")

        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")

    def test_a_failed_fetch_fails_the_pipeline_without_pipefail(self):
        # SKILL.md の書き方どおりのパイプライン。pipefail が無くても、終了コードは summarize のもの。
        pages = self.pages()
        del pages["repos/octo/widgets/issues/12/comments"]
        env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}",
                   PR_PAGES=json.dumps(pages), GH_CALLS=str(self.calls))

        result = run(["bash", "-c", 'set +o pipefail; bash "$1" octo widgets 12 | bash "$2"', "-", str(FETCH), str(SUMMARIZE)], env=env)

        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")

    def test_asks_graphql_for_the_side_of_each_thread(self):
        result = self.fetch(self.pages(), "octo", "widgets", "12")

        self.assertEqual(result.returncode, 0, result.stderr)
        # クエリは複数行なので、呼び出しの記録は graphql の行から次の呼び出しの行まで続く。
        calls = self.calls.read_text()
        graphql = calls[calls.index("api graphql"):]
        self.assertIn("reviewThreads", graphql)
        self.assertIn("diffSide", graphql.split("\napi ")[0])

    def documented_block(self, skill_md, placeholder):
        # SKILL.md の取得のコードブロック（overview.jq を呼ぶもの）を、そのまま実行できる形にする。
        text = (ROOT / skill_md).read_text()
        block = next(b.split("\n", 1)[1] for b in text.split("```bash")[1:] if "overview.jq" in b.split("```")[0])
        block = block.split("```")[0]
        return (block.replace('out="$(mktemp -d)"', "")
                .replace(placeholder, str(SCRIPTS.parent))
                .replace("{owner} {repo} {PR_NUMBER}", "octo widgets 12"))

    def run_documented_block(self, skill_md, placeholder, pages):
        out = Path(self.tmp.name) / "out"
        out.mkdir()
        env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}", out=str(out),
                   PR_PAGES=json.dumps(pages), GH_CALLS=str(self.calls))
        result = run(["bash", "-c", "set +o pipefail\n" + self.documented_block(skill_md, placeholder)], env=env)
        return result, out

    def test_the_documented_block_stops_before_the_overview_when_the_fetch_fails(self):
        # jq は空の入力でも成功する。fetch が失敗したら overview を作らず、ブロック全体を失敗にする。
        pages = self.pages()
        del pages["repos/octo/widgets/issues/12/comments"]

        for skill_md, placeholder in (("plugins/github/skills/pr-check/SKILL.md", "<absolute-path-to-this-skill>"),
                                      ("plugins/github/skills/pr-reply/SKILL.md", "<absolute-path-to-pr-check>")):
            with self.subTest(skill_md=skill_md):
                result, out = self.run_documented_block(skill_md, placeholder, pages)

                self.assertNotEqual(result.returncode, 0)
                self.assertFalse((out / "overview.json").exists())
                (out / "summary.json").unlink(missing_ok=True)
                out.rmdir()

    def test_the_documented_block_writes_the_overview(self):
        result, out = self.run_documented_block(
            "plugins/github/skills/pr-check/SKILL.md", "<absolute-path-to-this-skill>", self.pages())

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads((out / "overview.json").read_text())["pr"]["number"], 12)

    def test_rejects_arguments_that_are_not_names_or_numbers(self):
        for args in (("octo", "widgets"), ("octo", "widgets", "12a"), ("octo/x", "widgets", "12"), ("octo", "$(id)", "12")):
            with self.subTest(args=args):
                self.assertEqual(self.fetch(self.pages(), *args).returncode, 2)
        self.assertEqual(self.calls.read_text(), "")

    def test_does_not_call_write_apis(self):
        self.fetch(self.pages(), "octo", "widgets", "12")

        for line in self.calls.read_text().splitlines():
            with self.subTest(call=line):
                self.assertNotIn("-X", line.split())
                self.assertNotIn("--method", line.split())
                self.assertNotIn("mutation", line)


if __name__ == "__main__":
    unittest.main()
