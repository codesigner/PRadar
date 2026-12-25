import io
import base64
import hashlib
import json
import threading
import unittest
from urllib.error import HTTPError
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit
from urllib.request import urlopen

import feed
import github_feed
import service as s

GITEA = "git.example.org"
USER = {"id": 12, "login": "alice"}


class LoginTests(unittest.TestCase):
    @patch("service.build_opener")
    def test_email_sign_in(self, opener):
        for otp in ["", "012345"]:
            req = opener.return_value.open
            req.reset_mock()
            response = req.return_value.__enter__.return_value
            response.status = 200
            response.read.side_effect = [json.dumps(USER).encode(), b'{"sha1":"mock"}', json.dumps(USER).encode()]
            answers, messages = (["234567"] if otp else []), []
            identity = "alice+test@example.org"
            config = dict(host=GITEA, login=True, credentials=dict(username=identity, password="test", otp=otp))
            s.authorize(config, messages.append, answers.pop)
            self.assertEqual(answers, [])
            self.assertNotIn("credentials", config)
            self.assertNotIn(identity, json.dumps(messages))
            self.assertEqual(messages[0]["session"]["username"], USER["login"])
            lookup, create, verify = [call.args[0] for call in req.call_args_list]
            self.assertEqual(lookup.full_url, s.api_root(GITEA) + "user")
            self.assertEqual(lookup.get_method(), "GET")
            self.assertEqual(lookup.get_header("Authorization"),
                             "Basic " + base64.b64encode((identity + ":test").encode()).decode())
            self.assertEqual(create.full_url, s.api_root(GITEA) + "users/alice/tokens")
            self.assertEqual(create.get_method(), "POST")
            self.assertEqual(lookup.get_header("X-gitea-otp"), otp or None)
            self.assertEqual(create.get_header("X-gitea-otp"), "234567" if otp else None)
            self.assertEqual(verify.get_header("Authorization"), "token mock")

    @patch("service.password_request")
    def test_email_login_stops_before_post_on_invalid_identity_or_reused_code(self, send):
        for login, failure in [("../invalid", "credentials"), ("alice", "otp")]:
            send.reset_mock()
            send.return_value = dict(id=12, login=login)
            with self.assertRaisesRegex(RuntimeError, failure):
                s.password_login(GITEA, dict(username="alice@example.org", password="test", otp="123456"),
                                 lambda: "123456")
            send.assert_called_once()
            self.assertEqual(send.call_args.args[0].get_method(), "GET")

    @patch("service.password_request", side_effect=[USER, {"sha1": "mock"}])
    @patch("service.request", return_value=({"id": 13, "login": "other"}, {}))
    def test_email_login_checks_account_before_saving(self, request, send):
        with self.assertRaises(PermissionError):
            s.authorize(dict(host=GITEA, login=True, credentials=dict(username="alice@example.org", password="test")), self.fail)

    @patch("service.build_opener")
    def test_password_login_and_token_reuse(self, opener):
        post = opener.return_value.open
        response = post.return_value.__enter__.return_value
        response.status = 201
        response.read.side_effect = [b'{"sha1":"test-access"}', json.dumps(USER).encode(), json.dumps(USER).encode()]
        credentials = dict(username="alice", password=" test:pass ", otp="012345")
        config = dict(host=GITEA, login=True, credentials=credentials)
        messages = []
        s.authorize(config, messages.append)
        self.assertNotIn("credentials", config)
        self.assertNotIn("test:pass", json.dumps(messages))
        self.assertNotIn("012345", json.dumps(messages))
        self.assertEqual(len(messages), 1)
        s.authorize(dict(host=GITEA, session=messages[0]["session"]), self.fail)
        self.assertEqual(post.call_count, 3)
        req = post.call_args_list[0].args[0]
        self.assertEqual(req.full_url, "https://git.example.org/api/v1/users/alice/tokens")
        self.assertEqual(req.get_method(), "POST")
        self.assertEqual(req.get_header("X-gitea-otp"), "012345")
        self.assertEqual(req.get_header("Authorization"), "Basic " + base64.b64encode(b"alice: test:pass ").decode())
        self.assertEqual(set(json.loads(req.data)["scopes"]), {"read:user", "read:organization", "read:repository", "read:issue"})
        self.assertIsInstance(opener.call_args_list[0].args[0], s.BlockRedirect)
        for call in post.call_args_list[1:]:
            self.assertEqual(call.args[0].get_header("Authorization"), "token test-access")
            self.assertFalse(call.args[0].has_header("X-gitea-otp"))

    @patch("service.build_opener")
    def test_password_rejected_without_retries_or_redirects(self, opener):
        post = opener.return_value.open
        for status, failure in [(401, "credentials"), (403, "password_disabled"), (307, "password_redirect"), (404, "password_endpoint"), (429, "rate")]:
            post.reset_mock()
            post.side_effect = HTTPError("https://git.example.org", status, "", {}, None)
            with self.assertRaisesRegex(RuntimeError, failure):
                s.authorize(dict(host=GITEA, login=True, credentials=dict(username="alice", password="test")), self.fail)
            post.assert_called_once()
            self.assertFalse(post.call_args.args[0].has_header("X-gitea-otp"))

    @patch("service.build_opener")
    def test_password_diagnostics(self, opener):
        for code, message, reason in [(401, b"invalid provided OTP", "otp"),
                                      (400, b"invalid access token scope provided", "scope")]:
            opener.return_value.open.side_effect = HTTPError("https://git.example.org", code, "", {}, io.BytesIO(message))
            with self.assertRaisesRegex(RuntimeError, "^" + reason + "$"):
                s.authorize(dict(host=GITEA, login=True, credentials=dict(username="alice", password="test")), self.fail)

    @patch("service.build_opener")
    def test_password_input_and_platform_validation(self, opener):
        for host, name, otp in [(s.GITHUB, "alice", ""), (GITEA, "alice:bob", ""),
                                (GITEA, "../a", ""), (GITEA, "alice", "12"), (GITEA, "alice", "123456\r\nx")]:
            with self.assertRaisesRegex(RuntimeError, "credentials"):
                s.authorize(dict(host=host, login=True, credentials=dict(username=name, password="test", otp=otp)), self.fail)
        opener.assert_not_called()

    def test_host_validation(self):
        self.assertEqual(s.api_root("forge.example.org:3000"), "https://forge.example.org:3000/api/v1/")
        for invalid in ("", "../a", "a@b", "example.org?x", "https://example.org", "github.com:443", "a:99999"):
            with self.assertRaises(RuntimeError):
                s.api_root(invalid)

    @patch("service.request")
    def test_session_pinned_to_host(self, request):
        with self.assertRaises(PermissionError):
            s.authorize({"host":"other.example.org", "session":{"host": GITEA}}, self.fail)
        request.assert_not_called()

    @patch("service.build_opener")
    def test_personal_token_and_resume(self, opener):
        request = opener.return_value.open
        request.return_value.__enter__.return_value.read.return_value = json.dumps(USER).encode()
        config = dict(host=GITEA, login=True, personal_token=" fake-token ")
        messages = []
        s.authorize(config, messages.append)
        self.assertNotIn("personal_token", config)
        self.assertTrue(messages[0]["session"]["personal"])
        s.authorize(dict(host=GITEA, session=messages[0]["session"]), self.fail)
        self.assertEqual(request.call_count, 2)
        for call in request.call_args_list:
            req = call.args[0]
            self.assertEqual(req.full_url, s.api_root(GITEA)+"user")
            self.assertEqual(req.get_method(), "GET")
            self.assertEqual(req.headers["Authorization"], "token fake-token")

    @patch("service.request", side_effect=PermissionError("auth"))
    def test_rejected_token_is_not_saved(self, request):
        with self.assertRaisesRegex(RuntimeError, "token"):
            s.authorize(dict(host=GITEA, login=True, personal_token="rejected"), self.fail)

    @patch("service.request")
    def test_bad_token_input(self, request):
        for token in ["", "   ", "token with spaces", "invalid\r\nheader"]:
            with self.assertRaisesRegex(RuntimeError, "token"):
                s.authorize(dict(host=GITEA, login=True, personal_token=token), self.fail)
        request.assert_not_called()

    @patch("service.build_opener")
    def test_discovery(self, opener):
        reply = opener.return_value.open.return_value.__enter__.return_value
        reply.status = 200
        reply.read.return_value = b'{"client_id":"pradar-test"}'
        self.assertEqual(s.gitea_client_id(GITEA), "pradar-test")
        req = opener.return_value.open.call_args.args[0]
        self.assertEqual(req.full_url, "https://git.example.org/.well-known/pradar.json")
        self.assertIsNone(req.get_header("Authorization"))
        self.assertIsNone(req.data)
        self.assertIsInstance(opener.call_args.args[0], s.BlockRedirect)

    @patch("service.build_opener")
    def test_missing_configuration_starts_guided_setup(self, opener):
        opener.return_value.open.side_effect = HTTPError("https://git.example.org", 404, "", {}, None)
        with self.assertRaisesRegex(RuntimeError, "discovery"):
            s.authorize(dict(host=GITEA, login=True), self.fail)

    @patch("service.build_opener")
    def test_discovery_ignores_invalid_config(self, opener):
        reply = opener.return_value.open.return_value.__enter__.return_value
        reply.status = 200
        for data in [b"<html>", b'{"client_id":123}', b'{"client_id":"a&scope=all"}',
                     b'{"client_id":"ok","redirect_uri":"https://example.org"}',
                     b'{"client_id":"ok"}' + b" " * 4096]:
            reply.read.return_value = data
            with self.assertRaisesRegex(RuntimeError, "discovery"):
                s.authorize(dict(host=GITEA,login=True), self.fail)

    @patch("service.build_opener")
    def test_unconfigured_github(self, opener):
        with self.assertRaisesRegex(RuntimeError, "client"):
            s.authorize(dict(host=s.GITHUB, login=True, client_id=""), self.fail)
        opener.assert_not_called()

    @patch("service.request")
    def test_no_cross_host(self, request):
        with self.assertRaises(RuntimeError):
            s.authorize(dict(login=True, personal_token="mock", host=s.GITHUB), self.fail)
        request.assert_not_called()

    @patch("service.gitea_client_id")
    @patch("service.gitea_login", return_value={"access_token": "mock"})
    @patch("service.request", return_value=(USER, {}))
    def test_configured_gitea_skips_discovery(self, request, login, discover):
        messages = []
        s.authorize(dict(host=GITEA, login=True, client_id="configured-id"), messages.append)
        discover.assert_not_called()
        self.assertEqual(login.call_args.args[:2], (GITEA, "configured-id"))
        self.assertEqual(messages[0]["session"]["client_id"], "configured-id")

    @patch("service.request")
    def test_gitea_pkce(self, request):
        request.side_effect = [({"access_token":"oauth", "refresh_token":"refresh", "expires_in":3600}, {}), (USER, {})]
        params = {}
        threads = []
        def send(message):
            if "url" in message:
                params.update(parse_qs(urlsplit(message["url"]).query))
                url = params["redirect_uri"][0] + "?code=mock&state=" + params["state"][0]
                def callback():
                    with urlopen(url, timeout=5) as r:
                        r.read()
                t = threading.Thread(target=callback)
                threads.append(t)
                t.start()
        with patch.object(s, "gitea_client_id", return_value="discovered-id"):
            s.authorize(dict(host=GITEA, login=True, client_id=""), send)
        self.assertEqual(params["client_id"], ["discovered-id"])
        threads[0].join()
        form = request.call_args_list[0].kwargs["form"]
        digest = hashlib.sha256(form["code_verifier"].encode()).digest()
        self.assertEqual(params["code_challenge"], [base64.urlsafe_b64encode(digest).decode().rstrip("=")])
        self.assertEqual(form["code"], "mock")

    @patch("service.time.sleep")
    @patch("service.request")
    def test_github(self, request, sleep):
        request.side_effect = [({"device_code":"internal", "user_code":"public","expires_in":900}, {}),
                               ({"error":"authorization_pending"}, {}), ({"access_token":"mock"}, {}), (USER, {})]
        messages = []
        s.authorize(dict(host=s.GITHUB, login=True, client_id="app"), messages.append)
        self.assertEqual(messages[0]["code"], "public")
        self.assertNotIn("internal", str(messages))
        self.assertNotIn("repo", request.call_args_list[0].kwargs["form"]["scope"])

    def test_github_events(self):
        date = "2026-01-01T12:00:00Z"
        issue = dict(html_url="https://github.com/o/r/pull/1", number=1, title="PR",
                     repository_url="https://api.github.com/repos/o/r", state="open",
                     created_at=date, updated_at=date, user={"login":"bob"})
        reviews = []
        def get(path, **params):
            if path.endswith("/reviews"):
                return reviews
            if path.endswith("/pulls/1"):
                return dict(requested_reviewers=[USER], state="open")
            if path.endswith("/timeline"):
                return [dict(event="review_requested", requested_reviewer=USER, id=1, created_at=date)]
            if path.endswith("/pulls/1/comments"):
                return [dict(body="@alice check", id=2, created_at=date)]
            return []
        r = github_feed.inspect(get, feed, issue, "alice", {}, None)
        self.assertTrue(r["roster"]["personal"])
        self.assertEqual([e["kind"] for e in r["events"]], ["个人邀请", "评论提及"])
        reviews.append(dict(id=3, user=USER, state="APPROVED", submitted_at="2026-01-01T12:01:00Z"))
        updated = github_feed.inspect(get, feed, issue, "alice", {}, r)
        self.assertTrue(all(e["answered"] for e in updated["events"]))


class CLITests(unittest.TestCase):
    @patch("service.cli_run")
    def test_gh_status_formats(self, run):
        run.return_value.stdout = b""
        run.return_value.stderr = b"Logged in to github.com as alice (keyring)"
        self.assertEqual(s.discover("gh"), [dict(host=s.GITHUB, username="alice")])
        run.return_value.stderr = (b"Logged in to github.com account bob\n Active account: false\n"
                                   b"Logged in to github.com account alice\n Active account: true")
        self.assertEqual(s.discover("gh")[0]["username"], "alice")
        run.return_value.stderr = b"Not signed in"
        self.assertEqual(s.discover("gh"), [])

    @patch("service.cli_run")
    def test_gt_active_accounts(self, run):
        row = dict(host="https://" + GITEA, active=True, credential_available=True, user="alice")
        run.return_value.stdout = json.dumps([
            row, dict(row, host="https://other.example.org:3000/"), dict(row, active=False),
            dict(row, credential_available=False), dict(row, host="http://example.org"),
            dict(row, host="https://github.com"), dict(row, host="https://example.org/path")])
        self.assertEqual([x["host"] for x in s.discover("gt")], [GITEA, "other.example.org:3000"])

    @patch("service.cli_request")
    def test_cli_login_resume_and_account_change(self, request):
        for host in (GITEA, s.GITHUB):
            messages = []
            request.return_value = USER, {}
            s.authorize(dict(host=host, login=True, cli_user="alice"), messages.append)
            session = messages[0]["session"]
            self.assertEqual(session, dict(host=host, username="alice", cli_user="alice", uid=12))
            cfg = dict(host=host, session=session)
            s.authorize(cfg, self.fail)
            for changed in (dict(USER, id=13), dict(USER, login="bob")):
                request.return_value = changed, {}
                with self.assertRaisesRegex(RuntimeError, "cli"):
                    s.authorize(cfg, self.fail)

    @patch("service.cli_run")
    def test_headers_and_pagination(self, run):
        from subprocess import CompletedProcess
        for host in (GITEA, s.GITHUB):
            def page(n):
                h = b"HTTP/2 200 OK\r\nX-Total-Count: 2\r\n\r\n"
                body = json.dumps([n]).encode()
                return CompletedProcess([], 0, h + body if host == s.GITHUB else body,
                                        b"" if host == s.GITHUB else h)
            run.side_effect = [page(1), page(2)]
            self.assertEqual(s.Client(host, None, cli_user="alice").get("user/teams", page=1), [1, 2])
            args = run.call_args.args
            self.assertEqual(args[0], "gh" if host == s.GITHUB else "gt")
            self.assertIn("page=2", args[-1])
            if host == GITEA:
                self.assertIn("https://" + host, args)
                self.assertIn("alice", args)

    @patch("service.subprocess.run", side_effect=FileNotFoundError)
    def test_missing_tool(self, run):
        with self.assertRaisesRegex(RuntimeError, "cli"):
            s.discover("gh")
        self.assertNotIn("GH_TOKEN", run.call_args.kwargs["env"])

    @patch("service.cli_run")
    def test_cli_errors_are_redacted(self, run):
        run.return_value.returncode = 1
        run.return_value.stderr = b"command failed"
        run.return_value.stdout = b"private message"
        with self.assertRaisesRegex(RuntimeError, "^cli$"):
            s.cli_request(GITEA, "alice", "user")
