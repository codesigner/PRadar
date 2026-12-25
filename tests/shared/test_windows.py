"""Windows-specific boundaries shared by the desktop worker and its callers."""
import io
import socket
import ssl
import subprocess
import json
import os
from pathlib import Path
import runpy
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import feed
import service


class SyncProgressTests(unittest.TestCase):
    user = {"id": 7, "login": "private-name"}

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        cache = patch.object(feed, "CACHE", Path(temp.name))
        cache.start()
        self.addCleanup(cache.stop)

    def test_worker_requires_explicit_opt_in(self):
        def authorize(config, send, otp):
            if service.detailed:
                service.diagnose({"diagnostic": "timeout"})
            raise TimeoutError("private information")

        for config in ({}, {"progress": False}, {"progress": "true"}, {"progress": True}):
            output = io.StringIO()
            with patch("sys.stdin", io.StringIO(json.dumps(config))), patch("sys.stdout", output), \
                    patch.object(service, "authorize", authorize), patch.object(service, "detailed", False), \
                    patch.object(service, "diagnose", None):
                runpy.run_path(feed.__file__, run_name="__main__")
            frames = [json.loads(line) for line in output.getvalue().splitlines()]
            expected = ([{"diagnostic": "timeout"}, {"failure": "timeout"}] if config.get("progress") is True
                        else [{"failure": "network"}])
            self.assertEqual(frames, expected)

    def test_empty_first_sync_both_providers(self):
        client = SimpleNamespace(get=lambda *args, **kwargs: [], cli_user=None)
        for host in ("git.example.org", service.GITHUB):
            frames = []
            with patch.object(feed, "client", client, create=True):
                result = feed.snapshot(self.user, host=host, progress=frames.append)
            self.assertEqual(result["error"], "")
            self.assertEqual(frames, [
                {"progress": stage, "done": done, "total": total}
                for stage in ("teams", "requested", "reviewed", "mentions", "details", "saving")
                for total in [0 if stage == "details" else 1] for done in range(total + 1)])

    def test_details_include_stale_cached_and_failed_without_identifiers(self):
        for host in ("git.example.org", service.GITHUB):
            github = host == service.GITHUB
            def issue(number):
                return dict(html_url=f"https://{host}/org/private/pulls/{number}", number=number,
                            repository={"full_name": "org/private"}, repository_url="https://api.github.com/repos/org/private",
                            pull_request={"draft": False}, title="private title", state="open", updated_at="timestamp")

            cached, failing = issue(1), issue(2)
            signature = ([3, "timestamp", "open", True, True, []] if github else
                         [9, "private title", "timestamp", False, True, True, [], "open"])
            old = {"synced": 100000, "failed": [], "prs": {
                cached["html_url"]: dict(signature=signature, checked=int(time.time()), events=[], state="open"),
                "stale": dict(repo="org/private", number=3, state="open"),
                "closed": dict(events=[], state="closed", approved_at=1),
            }}
            feed.save(feed.account_path(self.user, host), old)

            def get(path, **params):
                if path == "user/teams":
                    return []
                if path in ("search/issues", "repos/issues/search"):
                    return [cached, failing]
                if path.endswith("/3"):
                    return {"state": "open"}
                if "/2" in path:
                    raise RuntimeError("connection")
                self.fail("Unexpected fetch of a cached PR")

            frames = []
            with patch.object(feed, "client", SimpleNamespace(get=get, cli_user=None), create=True):
                result = feed.snapshot(self.user, host=host, progress=frames.append)
            self.assertEqual((result["error"], result["failedCount"]), ("partial", 1))
            self.assertEqual(frames, [
                {"progress": stage, "done": done, "total": total}
                for stage, total in (("teams", 1), ("requested", 1), ("reviewed", 1),
                                     ("mentions", 2), ("details", 3), ("saving", 1))
                for done in range(total + 1)])

    def test_failure_does_not_publish_false_completion(self):
        frames = []
        with patch.object(feed, "api", side_effect=TimeoutError("private information")):
            result = feed.snapshot(self.user, host="git.example.org", progress=frames.append)
        self.assertEqual(result["error"], "timeout")
        self.assertEqual(frames, [{"progress": "teams", "done": 0, "total": 1}])
        frames.clear()
        with patch.object(feed, "api", return_value=[]), patch.object(feed, "save", side_effect=PermissionError()):
            result = feed.snapshot(self.user, host="git.example.org", progress=frames.append)
        self.assertEqual(result["error"], "cache")
        self.assertEqual(frames[-1], {"progress": "saving", "done": 0, "total": 1})
        frames.clear()
        with patch.object(feed, "read", side_effect=PermissionError()), self.assertRaisesRegex(RuntimeError, "^cache$"):
            feed.snapshot(self.user, host="git.example.org", progress=frames.append)
        self.assertEqual(frames, [])


@unittest.skipUnless(os.name == "nt", "Windows desktop integration")
class WindowsTests(unittest.TestCase):
    def test_cli_error_reason_without_raw_output(self):
        for host in ("git.example.org", service.GITHUB):
            for line, wanted in [
                (b"HTTP/2 401 Unauthorized", "cli_auth"),
                (b"HTTP/1.1 403 Forbidden", "access"),
                (b"HTTP/1.1 403 Forbidden\nX-RateLimit-Remaining: 0", "rate"),
                (b"HTTP/2 429", "rate"), (b"HTTP/1.1 503", "server_error"),
                (b"net/http: TLS handshake timeout", "timeout"),
                (b"dial tcp: lookup server: no such host", "dns"),
                (b"x509: certificate error", "tls"),
                (b"unclassified command error", "cli_failed"),
            ]:
                frames = []
                response = subprocess.CompletedProcess([], 1, line+b"\n\nprivate", line+b"\nprivate")
                with patch.object(service, "detailed", True), patch.object(service, "diagnose", frames.append), \
                        patch.object(service, "cli_run", return_value=response):
                    with self.assertRaisesRegex(RuntimeError, "^"+wanted+"$"):
                        service.cli_request(host, "private", "user")
                self.assertEqual(frames[0]["diagnostic"], wanted)
                self.assertNotIn("private", json.dumps(frames))

    def test_transport_classification(self):
        for exc, code in [(socket.gaierror(), "dns"), (ssl.SSLError(), "tls"),
                          (TimeoutError(), "timeout"), (RuntimeError("private"), "unexpected")]:
            self.assertEqual(service.classify(exc), code)
        with patch.object(service, "detailed", True), patch.object(service, "windows_cli", return_value=("gt", [])), \
                patch.object(service.subprocess, "run", side_effect=subprocess.TimeoutExpired("gt", 30)):
            with self.assertRaisesRegex(RuntimeError, "^cli_timeout$"):
                service.cli_run("gt", "api")
        with patch.object(service, "detailed", True), patch.object(service, "cli_request", return_value=({"login":"changed"}, {})):
            with self.assertRaisesRegex(RuntimeError, "^cli_identity$"):
                service.authorize(dict(host=service.GITHUB, login=True, cli_user="original"), self.fail)

    def test_cache_accepts_port_and_keeps_logical_account_id(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(feed, "CACHE", Path(directory)):
            user = {"id": 5, "login": "alice"}
            host = "git.example.org:8443"
            data = {"synced": 12, "prs": {}, "failed": [], "caption": "团队评审 ✅"}
            with patch.object(feed, "sync", return_value=data):
                result = feed.snapshot(user, host=host)
            self.assertEqual(result["account"], host + "-5")
            path = feed.account_path(user, host)
            self.assertNotIn(":", path.name)
            self.assertEqual(feed.read(path), data)
            self.assertNotEqual(path, feed.account_path(user, "git.example.org:8444"))

    def test_cli_resolves_absolute_exe_with_filtered_environment(self):
        with tempfile.TemporaryDirectory() as directory:
            exe = Path(directory) / "gt.exe"
            exe.touch()
            paths = os.pathsep.join([".", os.getcwd(), directory])
            with patch.dict(os.environ, {"PATH": paths, "GH_TOKEN": "ignored", "GT_TOKEN": "ignored"}), \
                    patch("service.os.path.isfile", side_effect=lambda p: Path(p) == exe), \
                    patch("service.subprocess.run") as run:
                service.cli_run("gt", "auth", "status")
            args, kwargs = run.call_args
            self.assertEqual(args[0], [str(exe), "auth", "status"])
            self.assertNotIn("GH_TOKEN", kwargs["env"])
            self.assertNotIn("GT_TOKEN", kwargs["env"])
            self.assertNotIn(".", kwargs["env"]["PATH"].split(os.pathsep))
            self.assertNotIn(os.getcwd(), kwargs["env"]["PATH"].split(os.pathsep))
            self.assertTrue(kwargs["creationflags"] & service.subprocess.CREATE_NO_WINDOW)

    def test_second_code_reads_redirected_input(self):
        output = io.StringIO()
        with patch("sys.stdin", io.StringIO("123456\r\n")), patch("sys.stdout", output):
            self.assertEqual(feed.next_code(), "123456")
        self.assertEqual(json.loads(output.getvalue()), {"next_otp": True})


if __name__ == "__main__":
    unittest.main()
