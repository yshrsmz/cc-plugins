"""Checks that skills pass bodies to commands through files, as runtime.md's "Text passed to commands" says."""

from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]
GITHUB = ROOT / "plugins/github"
RUNTIME = GITHUB / "references/runtime.md"
SECTION = "Text passed to commands"

# 本文や引数をコマンドラインに直接載せる書き方。信頼しない文に ' や区切りと同じ行があると、
# そこでクォートや heredoc が閉じ、残りがコマンドとして実行される。
INLINE_BODY = [
    re.compile(r"--body\s+[\"']"),
    re.compile(r"(?:-f|-F|--raw-field|--field)\s+body=[^@]"),
    re.compile(r"cat\s*>[^\n]*<<"),
    re.compile(r"git commit[^\n]*-F\s+-\s"),
]

# ファイルで本文を渡す書き方。使うスキルは runtime.md の節を参照する。
FILE_BODY = re.compile(r"--body-file|-F body=@|--input\s|git commit -F")


def code_blocks(text):
    return re.findall(r"^```[^\n]*\n(.*?)^```", text, flags=re.M | re.S)


class CommandTextTests(unittest.TestCase):
    def test_runtime_defines_the_rule(self):
        text = RUNTIME.read_text(encoding="utf-8")

        self.assertIn(f"## {SECTION}", text)
        # 1 行でも信頼しない文を含むなら対象で、自分で書いた 1 行だけは -m でよい。
        self.assertIn("not even a single line", text)
        self.assertIn('git commit -m "', text)

    def test_code_blocks_do_not_put_bodies_on_the_command_line(self):
        for path in sorted(GITHUB.rglob("*.md")):
            for block in code_blocks(path.read_text(encoding="utf-8")):
                for pattern in INLINE_BODY:
                    with self.subTest(path=path.relative_to(ROOT), pattern=pattern.pattern):
                        self.assertIsNone(pattern.search(block), block)

    def test_skills_that_pass_bodies_point_at_the_rule(self):
        for path in sorted(GITHUB.glob("skills/*/SKILL.md")):
            text = path.read_text(encoding="utf-8")
            if not FILE_BODY.search(text):
                continue
            with self.subTest(path=path.relative_to(ROOT)):
                # 英語の SKILL.md は "…" in [runtime.md](…)、日本語は [runtime.md](…) の「…」と書く。
                self.assertTrue("](../../references/runtime.md)" in text and SECTION in text,
                                f"{path.name} passes bodies through files without pointing at {SECTION!r}")


if __name__ == "__main__":
    unittest.main()
