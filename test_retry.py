import io
import json
import os
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import call, patch

import feed
import service


class ReadRetries(unittest.TestCase):
    def test_retries_only_failed_page_then_restores_progress(self):
        for cli in (True, False):
            client = service.Client(service.GITHUB, None, cli_user="alice" if cli else None, retry_timeouts=True)
            frames = []
            reporter = feed.SyncReporter(frames.append)
            feed.report(reporter, "details", 7, 20)
            responses = [([1], {"Link": 'rel="next"'}), TimeoutError(), RuntimeError("cli_timeout"), ([2], {})]
            with patch.object(service, "diagnose", reporter), patch("service.time.sleep") as sleep, \
                    patch.object(service, "cli_request" if cli else "request", side_effect=responses) as read:
                self.assertEqual(client.get("repos/owner/private/pulls/12/reviews/123/comments", page=1), [1, 2])
            self.assertEqual(sleep.call_args_list, [call(1), call(2)])
            self.assertEqual(read.call_count, 4)
            self.assertTrue(all("page=2" in c.args[-1] for c in read.call_args_list[1:]))
            self.assertEqual(frames[-1], frames[0])
            self.assertEqual([f["done"] for f in frames if f.get("progress") == "retrying"], [1, 2])
            self.assertEqual([(f["pr"], f["operation"], f["attempt"]) for f in frames if "diagnostic" in f],
                             [(12, "comments", 1), (12, "comments", 2)])
            self.assertIsNone(reporter.detail_error)
            self.assertNotIn("private", json.dumps(frames))

    def test_terminal_failure_propagates_to_worker_snapshot(self):
        config = dict(host="git.example.org", login=True, cli_user="alice", progress=True)
        issue = dict(html_url="https://git.example.org/org/project/pulls/12", number=12, title="title",
                     repository={"full_name": "org/project"}, pull_request={"draft": False},
                     state="open", updated_at="timestamp")
        user = ({"login": "alice", "id": 7}, {})
        responses = [user, ([], {}), ([issue], {}), ([], {}), ([], {})] + [TimeoutError()] * 3
        output = io.StringIO()
        with tempfile.TemporaryDirectory() as temp, patch("pathlib.Path.home", return_value=Path(temp)), \
                patch.dict(os.environ, LOCALAPPDATA=temp), patch("sys.stdin", io.StringIO(json.dumps(config))), \
                patch("sys.stdout", output), patch("service.time.sleep"), patch.object(service, "diagnose", None), \
                patch.object(service, "detailed", False), patch("service.cli_request", side_effect=responses):
            runpy.run_path(feed.__file__, run_name="__main__")
        frames = [json.loads(line) for line in output.getvalue().splitlines()]
        result = frames[-1]["snapshot"]
        self.assertEqual((result["error"], result["failedCount"], result["detailError"]), ("partial", 1, "timeout"))
        self.assertEqual([(f["operation"], f["pr"], f["retrying"]) for f in frames if "diagnostic" in f],
                         [("timeline", 12, True), ("timeline", 12, True), ("timeline", 12, False)])

    def test_no_retry_for_non_timeout_or_preview(self):
        for code in ("auth", "access", "rate", "not_found", "cli_identity", "timeout"):
            client = service.Client(service.GITHUB, None, retry_timeouts=code != "timeout")
            with patch("service.request", side_effect=RuntimeError(code)) as read, patch("service.time.sleep") as sleep:
                with self.assertRaisesRegex(RuntimeError, code):
                    client.get("user")
                self.assertEqual(read.call_count, 1)
                sleep.assert_not_called()
