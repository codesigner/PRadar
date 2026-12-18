"""OAuth and HTTPS transport. Only the parent app reads and writes Keychain."""
import base64
import hashlib
import json
import re
import os
import subprocess
import secrets
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, HTTPRedirectHandler, build_opener

GITHUB = "github.com"


def api_root(host):
    if host == GITHUB:
        return "https://api.github.com/"
    # Only a DNS name or IPv4 address, optionally with an HTTPS port.
    name, sep, port = host.partition(":")
    if (not name or len(name) > 253 or name in (GITHUB, "api.github.com")
            or any(not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", x)
                   for x in name.split("."))
            or (sep and (not re.fullmatch(r"[1-9][0-9]{0,4}", port) or int(port) > 65535))):
        raise RuntimeError("server")
    return f"https://{host}/api/v1/"


class BlockRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


SCOPES = "read:user read:organization read:repository read:issue"


def request(url, form=None, token=None, *, personal=False):
    headers = {"Accept": "application/json", "User-Agent": "PRadar-macOS"}
    if token:
        headers["Authorization"] = ("token " if personal else "Bearer ") + token
    data = urlencode(form).encode() if form else None
    req = Request(url, data=data, headers=headers)
    try:
        with build_opener(BlockRedirect()).open(req, timeout=30) as response:
            return json.load(response), response.headers
    except HTTPError as e:
        if form:
            try:
                reason = json.load(e).get("error")
                if reason:
                    return {"error": reason}, {}
            except (ValueError, AttributeError):
                pass
        if e.code == 401:
            raise PermissionError("auth") from None
        if e.code == 429 or e.headers.get("X-RateLimit-Remaining") == "0":
            raise RuntimeError("rate") from None
        raise RuntimeError("access" if e.code == 403 else "request") from None


def cli_run(tool, *args, timeout=30):
    # Finder's PATH excludes Homebrew and user installations. Never search the
    # working directory or inherit shell token overrides and debug settings.
    paths = ["/opt/homebrew/bin", "/usr/local/bin", os.path.expanduser("~/.local/bin"),
             os.path.expanduser("~/bin"), os.path.expanduser("~/go/bin"), "/usr/bin", "/bin"]
    env = {k: os.environ[k] for k in ("HOME", "USER", "TMPDIR", "XDG_CONFIG_HOME",
           "GH_CONFIG_DIR", "GITEA_CLI_CONFIG_DIR", "HTTPS_PROXY", "NO_PROXY",
           "SSL_CERT_FILE") if k in os.environ}
    env.update(PATH=os.pathsep.join(paths), GH_PROMPT_DISABLED="1", GH_NO_UPDATE_NOTIFIER="1",
               NO_COLOR="1", LC_ALL="C")
    try:
        return subprocess.run([tool, *args], cwd="/", env=env, stdin=subprocess.DEVNULL,
                              capture_output=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        raise RuntimeError("cli") from None


def discover(tool):
    if tool == "gh":
        result = cli_run("gh", "auth", "status", "--hostname", GITHUB, timeout=12)
        # Older gh writes status to stderr. Never forward raw command output.
        status = (result.stdout + result.stderr).decode(errors="replace")
        for block in re.split(r"(?=Logged in to github\.com )", status):
            match = re.match(r"Logged in to github\.com (?:account|as) ([\w.-]+)", block)
            if match and "Active account: false" not in block:
                return [{"host": GITHUB, "username": match[1]}]
        return []
    if tool != "gt":
        raise RuntimeError("cli")
    result = cli_run("gt", "auth", "status", "--json", "host,user,active,credential_available", timeout=12)
    accounts = []
    for row in json.loads(result.stdout):
        if not (row.get("active") and row.get("credential_available") and row.get("user")):
            continue
        host = row["host"].lower().removeprefix("https://").removesuffix("/").removesuffix(":443")
        try:
            if host == GITHUB:
                continue
            api_root(host)
        except RuntimeError:
            continue
        accounts.append({"host": host, "username": row["user"]})
    return accounts


def cli_request(host, username, endpoint):
    if not re.fullmatch(r"(?:user|repos|search)(?:/[\w.-]+)*(?:\?[^#\s]*)?", endpoint) or ".." in endpoint.split("?")[0].split("/"):
        raise RuntimeError("request")
    if host == GITHUB:
        result = cli_run("gh", "api", "--hostname", GITHUB, "-i", endpoint)
        headers, _, body = result.stdout.replace(b"\r\n", b"\n").partition(b"\n\n")
    else:
        result = cli_run("gt", "api", "--no-input", "--host", "https://" + host,
                         "--user", username, "-i", endpoint)
        headers, body = result.stderr, result.stdout
    fields = {}
    for line in headers.decode(errors="replace").splitlines():
        name, _, value = line.partition(":")
        if name.lower() in ("link", "x-total-count", "x-ratelimit-remaining"):
            fields[name.title()] = value.strip()
    if result.returncode:
        if b" 429" in headers or fields.get("X-Ratelimit-Remaining") == "0":
            raise RuntimeError("rate")
        if b" 403" in headers:
            raise RuntimeError("access")
        raise RuntimeError("cli")
    return json.loads(body), fields


class Client:
    def __init__(self, host, token, personal=False, *, cli_user=None):
        self.cli_user = cli_user
        self.personal = personal
        self.host, self.token = host, token

    def get(self, path, **params):
        multiple = bool(params)
        size = 100 if self.host == GITHUB else 50
        rows = []
        if multiple:
            params.setdefault("page", 1)
            params["per_page" if self.host == GITHUB else "limit"] = size
        while True:
            endpoint = path + ("?" + urlencode(params) if params else "")
            if self.cli_user:
                data, headers = cli_request(self.host, self.cli_user, endpoint)
            else:
                data, headers = request(api_root(self.host) + endpoint, token=self.token, personal=self.personal)
            if not multiple:
                return data
            if path == "search/issues":
                if data.get("incomplete_results") or data["total_count"] > 1000:
                    raise RuntimeError("incomplete")
                data = data["items"]
            if not isinstance(data, list):
                raise RuntimeError("request")
            rows.extend(data)
            link = headers.get("Link", "")
            total = headers.get("X-Total-Count")
            more = 'rel="next"' in link or (total and len(rows) < int(total))
            if not data or not (more or (not link and not total and len(data) >= size)):
                return rows
            params["page"] += 1
            if params["page"] > 1000:
                raise RuntimeError("incomplete")


def oauth_post(host, form):
    data, _ = request(f"https://{host}/login/oauth/access_token", form=form)
    if not data.get("access_token"):
        raise PermissionError("auth")
    return data


def github_login(client_id, send, private):
    scope = "repo read:org" if private else "read:user read:org"
    device, _ = request("https://github.com/login/device/code",
                        form={"client_id": client_id, "scope": scope})
    if not device.get("device_code"):
        raise RuntimeError("client")
    send({"url": "https://github.com/login/device", "code": device["user_code"]})
    deadline = time.monotonic() + int(device["expires_in"])
    interval = max(5, int(device.get("interval", 5)))
    while time.monotonic() + interval < deadline:
        time.sleep(interval)
        data, _ = request("https://github.com/login/oauth/access_token", form={
            "client_id": client_id, "device_code": device["device_code"],
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code"})
        if data.get("access_token"):
            return data
        if data.get("error") == "slow_down":
            interval += 5
        elif data.get("error") != "authorization_pending":
            raise PermissionError("auth")
    raise TimeoutError()


def gitea_client_id(host):
    """Discover a public identifier only. All OAuth URLs and scopes stay app-controlled."""
    api_root(host)
    if host == GITHUB:
        raise RuntimeError("client")
    req = Request(f"https://{host}/.well-known/pradar.json",
                  headers={"Accept": "application/json", "User-Agent": "PRadar-macOS"})
    try:
        with build_opener(BlockRedirect()).open(req, timeout=6) as response:
            raw = response.read(4097)
            if len(raw) <= 4096 and response.status == 200:
                doc = json.loads(raw)
                if isinstance(doc, dict) and set(doc) == {"client_id"}:
                    value = doc["client_id"]
                    if valid_client_id(value):
                        return value
    except HTTPError as error:
        if error.code not in (301, 302, 303, 307, 308, 401, 403, 404, 410):
            raise
    except (ValueError, RecursionError):
        pass
    raise RuntimeError("discovery")


def valid_client_id(value):
    return isinstance(value, str) and re.fullmatch(r"[a-zA-Z0-9._~-]{1,128}", value) is not None


def gitea_login(host, client_id, send):
    verifier = secrets.token_urlsafe(48)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
    state = secrets.token_urlsafe(32)
    result = {}

    class Callback(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            parts = urlsplit(self.path)
            args = parse_qs(parts.query)
            if parts.path != "/" or args.get("state") != [state]:
                self.send_error(400)
                return
            result["code"] = args.get("code", [""])[0]
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Referrer-Policy", "no-referrer")
            self.end_headers()
            self.wfile.write("Return to PRadar. / 请返回 PRadar。".encode())

    with HTTPServer(("127.0.0.1", 0), Callback) as server:
        server.timeout = 1
        redirect = f"http://127.0.0.1:{server.server_port}/"
        params = dict(client_id=client_id, redirect_uri=redirect, response_type="code",
                      state=state, code_challenge=challenge, code_challenge_method="S256",
                      scope=SCOPES)
        send({"url": f"https://{host}/login/oauth/authorize?" + urlencode(params)})
        until = time.monotonic() + 300
        while not result and time.monotonic() < until:
            server.handle_request()
    if not result.get("code"):
        raise PermissionError("auth")
    return oauth_post(host, dict(client_id=client_id, grant_type="authorization_code",
                                 redirect_uri=redirect, code=result["code"], code_verifier=verifier))


def session(host, client_id, tokens, previous=None):
    out = dict(host=host, client_id=client_id, access_token=tokens["access_token"],
               refresh_token=tokens.get("refresh_token") or (previous or {}).get("refresh_token"),
               expires=time.time() + int(tokens["expires_in"]) if tokens.get("expires_in") else 0)
    return out


def password_request(req):
    try:
        # Neither a one-time code nor a token creation request can be retried.
        with build_opener(BlockRedirect()).open(req, timeout=30) as response:
            if response.status not in (200, 201):
                raise RuntimeError("password_disabled")
            result = json.load(response)
    except HTTPError as error:
        if error.code in (400, 401, 403):
            # Map known diagnostics without displaying or logging response bodies.
            detail = error.read(4096).lower() if error.fp else b""
            if b"otp" in detail or b"two-factor" in detail:
                raise RuntimeError("otp") from None
            if b"scope" in detail:
                raise RuntimeError("scope") from None
        if error.code == 401:
            raise RuntimeError("credentials") from None
        if error.code == 404:
            raise RuntimeError("password_endpoint") from None
        if 300 <= error.code < 400:
            raise RuntimeError("password_redirect") from None
        if error.code == 429:
            raise RuntimeError("rate") from None
        raise RuntimeError("password_disabled") from None
    except ValueError:
        raise RuntimeError("password_disabled") from None
    if not isinstance(result, dict):
        raise RuntimeError("password_disabled")
    return result


def password_login(host, credentials, next_code=None):
    """Resolve an email using the signed-in user's profile, never a public search."""
    root = api_root(host)
    identifier = credentials.get("username", "").strip()
    password = credentials.get("password", "")
    otp = credentials.get("otp", "").strip()
    email = identifier.isprintable() and re.fullmatch(r"[^@:/\\?#\s]+@[^@:/\\?#\s]+", identifier)
    if (host == GITHUB or not password or (otp and not re.fullmatch(r"[0-9]{6}", otp))):
        raise RuntimeError("credentials")
    headers = {"Accept": "application/json", "User-Agent": "PRadar-macOS",
               "Authorization": "Basic " + base64.b64encode(f"{identifier}:{password}".encode()).decode()}
    if otp:
        headers["X-Gitea-OTP"] = otp
    username, uid = identifier, None
    if email:
        profile = password_request(Request(root + "user", headers=headers))
        username, uid = profile.get("login"), profile.get("id")
        if not isinstance(uid, int) or uid <= 0:
            raise RuntimeError("credentials")
    if (not isinstance(username, str) or not re.fullmatch(r"[A-Za-z0-9_.-]+", username)
            or username in (".", "..")):
        raise RuntimeError("credentials")
    if email and otp:
        # The first authenticated call can consume the OTP.
        fresh = next_code() if next_code else ""
        if fresh == otp or not re.fullmatch(r"[0-9]{6}", fresh):
            raise RuntimeError("otp")
        headers["X-Gitea-OTP"] = fresh
    headers["Content-Type"] = "application/json"
    payload = {"name": "PRadar-" + secrets.token_hex(6), "scopes": SCOPES.split()}
    req = Request(root + "users/" + username + "/tokens", headers=headers, data=json.dumps(payload).encode())
    token = password_request(req).get("sha1")
    if not isinstance(token, str) or not token:
        raise RuntimeError("password_disabled")
    return token, uid


def authorize(config, send, next_code=None):
    host = config["host"]
    api_root(host)
    login = config.get("login")
    auth = config if login else config["session"]
    if "cli_user" in auth:
        username = auth["cli_user"]
        if auth["host"] != host or not isinstance(username, str) or not username:
            raise RuntimeError("cli")
        client = Client(host, None, cli_user=username)
        user = client.get("user")
        if user["login"].casefold() != username.casefold() or (not login and auth["uid"] != user["id"]):
            raise RuntimeError("cli")
        if login:
            send({"session": dict(host=host, cli_user=username, uid=user["id"], username=user["login"])})
        return client, user
    if config.get("login"):
        expected_uid = None
        if "credentials" in config:
            config["personal_token"], expected_uid = password_login(host, config.pop("credentials"), next_code)
        if "personal_token" in config:
            token = config.pop("personal_token").strip()
            if host == GITHUB or not token or not token.isascii() or not token.isprintable() or " " in token:
                raise RuntimeError("token")
            auth = dict(session(host, "", {"access_token": token}), personal=True)
            if expected_uid is not None:
                auth["uid"] = expected_uid
        else:
            client_id = config.get("client_id")
            if not client_id and host != GITHUB:
                client_id = gitea_client_id(host)
            if not client_id:
                raise RuntimeError("client")
            tokens = (github_login(client_id, send, config.get("private", False)) if host == GITHUB
                      else gitea_login(host, client_id, send))
            auth = session(host, client_id, tokens)
    else:
        auth = config["session"]
        if auth["host"] != host:
            raise PermissionError("auth")
    client_id = auth["client_id"]
    if auth["expires"] and time.time() + 120 >= auth["expires"]:
        if not auth.get("refresh_token"):
            raise PermissionError("auth")
        previous = auth
        auth = session(host, client_id, oauth_post(host, dict(client_id=client_id,
                       grant_type="refresh_token", refresh_token=auth["refresh_token"])), auth)
        auth.update({k: previous[k] for k in ("uid", "username") if k in previous})
        send({"session": auth})
    client = Client(host, auth["access_token"], auth.get("personal", False))
    try:
        user = client.get("user")
    except PermissionError:
        if auth.get("personal"):
            raise RuntimeError("token") from None
        raise
    if auth.get("uid", user["id"]) != user["id"]:
        raise PermissionError("auth")
    auth.update(uid=user["id"], username=user["login"])
    if config.get("login") or not config.get("session", {}).get("uid"):
        send({"session": auth})
    return client, user
