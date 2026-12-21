"""Acceptance tests for the per-round Flutter test result report."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


REPORT = Path(__file__).with_name("message_report.py")


def event(kind, **fields):
    return {"type": kind, **fields}


class MessageReportTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.output = self.root / "message-report.md"

    def write_round(self, name, events):
        path = self.root / f"{name}.jsonl"
        path.write_text("".join(json.dumps(item) + "\n" for item in events), encoding="utf-8")
        return path

    def run_report(self, *rounds):
        arguments = [sys.executable, str(REPORT)]
        for name, path in rounds:
            arguments.extend(("--round", f"{name}={path}"))
        arguments.extend(("--output", str(self.output)))
        return subprocess.run(arguments, text=True, capture_output=True, check=False)

    def test_completed_round_reports_pass_fail_skip_and_failure_details(self):
        source = self.write_round(
            "round-1",
            [
                event("allSuites", count=3),
                event("testStart", test={"id": 1, "name": "loads history"}),
                event("testDone", testID=1, result="success", skipped=False),
                event("testStart", test={"id": 2, "name": "switches engine"}),
                event("testDone", testID=2, result="failure", skipped=False),
                event("error", testID=2, error="Expected DSH, found Codex", stackTrace="test.dart:42"),
                event("testStart", test={"id": 3, "name": "optional backend"}),
                event("testDone", testID=3, result="success", skipped=True),
                event("done", success=False),
            ],
        )

        result = self.run_report(("round-1", source))

        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        report = self.output.read_text(encoding="utf-8")
        self.assertIn("round-1", report)
        self.assertIn("通过 1", report)
        self.assertIn("失败 1", report)
        self.assertIn("跳过 1", report)
        self.assertIn("进度：已完成 3 个用例，已发现 3/3 个测试文件", report)
        self.assertIn("switches engine", report)
        self.assertIn("Expected DSH, found Codex", report)
        self.assertIn("test.dart:42", report)
        self.assertIn("结论：未通过", report)

    def test_all_completed_rounds_pass_only_when_every_round_succeeds(self):
        first = self.write_round(
            "first",
            [event("allSuites", count=1), event("testStart", test={"id": 1, "name": "loads"}), event("testDone", testID=1, result="success", skipped=False), event("done", success=True)],
        )
        second = self.write_round(
            "second",
            [event("allSuites", count=1), event("testStart", test={"id": 1, "name": "loads"}), event("testDone", testID=1, result="success", skipped=False), event("done", success=True)],
        )

        result = self.run_report(("first", first), ("second", second))

        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        report = self.output.read_text(encoding="utf-8")
        self.assertIn("first", report)
        self.assertIn("second", report)
        self.assertIn("总计通过 2", report)
        self.assertIn("结论：通过", report)

    def test_incomplete_round_is_reported_as_incomplete_and_never_passes(self):
        source = self.write_round(
            "interrupted",
            [event("allSuites", count=3), event("testStart", test={"id": 1, "name": "loads"}), event("testDone", testID=1, result="success", skipped=False)],
        )

        result = self.run_report(("interrupted", source))

        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        report = self.output.read_text(encoding="utf-8")
        self.assertIn("interrupted", report)
        self.assertIn("状态：未完成", report)
        self.assertIn("进度：已完成 1 个用例，已发现 3 个测试文件，报告流未结束", report)
        self.assertIn("结论：未通过", report)

    def test_malformed_input_does_not_replace_an_existing_report(self):
        source = self.root / "broken.jsonl"
        source.write_text('{"type":"done"\n', encoding="utf-8")
        self.output.write_text("之前的报告\n", encoding="utf-8")

        result = self.run_report(("broken", source))

        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("Invalid JSON on line 1", result.stderr)
        self.assertEqual(self.output.read_text(encoding="utf-8"), "之前的报告\n")

    def test_output_cannot_overwrite_a_round_input(self):
        source = self.write_round(
            "round-1",
            [event("allSuites", count=1), event("testStart", test={"id": 1, "name": "loads"}), event("testDone", testID=1, result="success", skipped=False), event("done", success=True)],
        )
        self.output = source
        original = source.read_text(encoding="utf-8")

        result = self.run_report(("round-1", source))

        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("Output aliases round input", result.stderr)
        self.assertEqual(source.read_text(encoding="utf-8"), original)


if __name__ == "__main__":
    unittest.main()
