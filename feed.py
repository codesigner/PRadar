"""Read Gitea and GitHub via HTTPS or their CLIs. Only derived events and sync metadata are stored."""
import json
import os
import hashlib
import re
import sys
import service
import github_feed
import time
from datetime import datetime, timezone
from functools import partial
from pathlib import Path


WIP = re.compile(r"^\s*(?:WIP:|\[WIP\]|\(WIP\)|Draft:)", re.I)

CACHE = (Path(os.environ.get("LOCALAPPDATA", Path.home() / "AppData/Local")) / "PRadar/Cache"
         if os.name == "nt" else Path.home() / "Library/Application Support/PRadar")


def account_path(user, host):
    service.api_root(host)
    account = f"{host}-{int(user['id'])}"
    # A server may have a port or a reserved Windows filename.
    name = hashlib.sha256(account.encode()).hexdigest() if os.name == "nt" else account
    return CACHE / f"{name}.json"


def api(path, *, account=None, **params):
    return client.get(path, **params)


def stamp(value):
    return int(datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp())


def login(obj):
    return (obj.get("user") or {}).get("login", "")


def mentions(body, me):
    body = re.sub(r"(?ms)^\s*```.*?^`{3}[^\n]*|^>[^\n]*|`[^`\n]*`", "", body)
    return re.search(
        r"(?<![\w@.+-])@" + re.escape(me) + r"(?![\w-]|\.[\w])", body, re.I
    )


def last_approval(reviews, me, previous=None):
    # A later comment or dismissal does not undo a previously handled mention.
    approved = (previous or {}).get("approved_at", 0)
    for review in reviews:
        if review.get("state") == "APPROVED" and login(review) == me and review.get("submitted_at"):
            approved = max(approved, stamp(review["submitted_at"]))
    return approved


def close_record(get, previous, me):
    """Check for a final approval when a tracked PR leaves the open searches."""
    notes = [e for e in previous["events"] if e["kind"] == "评论提及"]
    approved = previous.get("approved_at", 0)
    if any(not e["answered"] for e in notes):
        path = f'repos/{previous["repo"]}/pulls/{previous["number"]}/reviews'
        approved = last_approval(get(path, page=1), me, previous)
        notes = [dict(e, answered=e["answered"] or e["time"] < approved) for e in notes]
    return dict(previous, state="closed", roster=None, events=notes, approved_at=approved)


def events(pr, timeline, inline, me, teams, requested, previous=None, *, reviews=()):
    url = pr["html_url"]
    draft = pr["pull_request"]["draft"] or bool(WIP.match(pr["title"]))
    ready = stamp(pr["created_at"])
    requests, notes = {}, []
    approved = last_approval(reviews, me, previous)
    reviewed = 0
    prior = set()
    for item in sorted(timeline, key=lambda x: (stamp(x["created_at"]), str(x["id"]).zfill(22))):
        kind = item["type"]
        when = stamp(item["created_at"])
        if (
            kind == "change_title"
            and WIP.match(item["old_title"])
            and not WIP.match(item["new_title"])
        ):
            ready = when
        if kind == "review" and login(item) == me:
            reviewed = max(reviewed, when)
        if kind == "review_request":
            team = item.get("assignee_team") or {}
            if (item.get("assignee") or {}).get("login") == me:
                target = me
            elif team.get("id") in teams:
                target = team["name"]
            else:
                continue
            if item.get("removed_assignee"):
                requests.pop(target, None)
            else:
                repeat = bool(reviewed or target in prior)
                requests[target] = (item, repeat)
                prior.add(target)
        if kind in ("review", "comment"):
            notes.append(item)

    result = []
    if previous and previous["draft"] and not draft and ready <= previous["ready"]:
        ready = stamp(pr["updated_at"])
    elif previous:
        ready = max(previous["ready"], ready)
    if requested and not draft and login(pr) != me and pr["state"] == "open":
        for target, (item, repeat) in requests.items():
            when = max(ready, stamp(item["created_at"]))
            kind = (
                "重新评审"
                if repeat or (reviewed and reviewed < when)
                else ("个人邀请" if target == me else "团队邀请")
            )
            result.append(
                dict(
                    id=f'r{item["id"]}-{when}',
                    kind=kind,
                    time=when,
                    actor=login(item),
                    target=target,
                    url=url,
                    answered=max(reviewed, approved) >= when,
                )
            )
    for note in notes + inline:
        body = note.get("body") or ""
        if login(note) == me or not mentions(body, me):
            continue
        when = stamp(note["created_at"])
        link = note.get("html_url") or ""
        summary = " ".join(body.split())
        position = summary.lower().find("@" + me.lower())
        start = max(0, position - 48) if position >= 110 else 0
        excerpt = ("…" if start else "") + summary[start:start+130]
        result.append(
            dict(
                id=f'c{note["id"]}',
                kind="评论提及",
                time=when,
                actor=login(note),
                target=me,
                url=link if link.startswith(url + "#") else url,
                excerpt=excerpt,
                # Keep ties pending when the API only provides second precision.
                answered=when < approved,
            )
        )
    return dict(ready=ready, draft=draft, approved_at=approved, events=result)


def card_info(pr, detail):
    stats = {key: detail[key] for key in ("additions", "deletions", "changed_files")
             if type(detail.get(key)) is int and detail[key] >= 0}
    avatar = (pr.get("user") or {}).get("avatar_url")
    if isinstance(avatar, str):
        stats["avatar"] = avatar
    return stats


def roster_entry(pr, detail, me, teams, reviewed):
    """One current membership per PR, independent of timeline events."""
    personal = any(u.get("login") == me for u in detail.get("requested_reviewers") or [])
    groups = sorted({t["name"] for t in detail.get("requested_reviewers_teams") or []
                     if t.get("id") in teams})
    if not personal and not groups:
        return None
    if (pr["state"] != "open" or detail.get("state", "open") != "open"
            or login(pr) == me or pr["pull_request"]["draft"] or detail.get("draft")
            or WIP.match(pr["title"])):
        return None
    return dict(id=pr["html_url"], url=pr["html_url"], repo=pr["repository"]["full_name"],
                number=pr["number"], title=pr["title"], author=login(pr),
                personal=personal, groups=groups, reviewed=reviewed,
                updated=stamp(pr["updated_at"]))


def roster_rows(data):
    return sorted((dict(p["roster"], card=p.get("card")) for p in data.get("prs", {}).values()
                   if p.get("roster") and p["state"] == "open" and not p["draft"]),
                  key=lambda entry: entry["updated"], reverse=True)


def inspect_pr(get, pr, me, teams, requested, mentioned, previous):
    repo = pr["repository"]["full_name"]
    number = pr["number"]
    root = f"repos/{repo}"
    timeline = get(f"{root}/issues/{number}/timeline", page=1)
    inline = []
    path = f"{root}/pulls/{number}/reviews"
    reviews = get(path, page=1)
    pending = {r["id"] for r in reviews if r["state"] in ("REQUEST_REVIEW", "PENDING")}
    timeline = [
        t for t in timeline if t["type"] != "review" or t["review_id"] not in pending
    ]
    for review in reviews:
        # Gitea's mentioned search can miss replies inside review threads.
        if review["comments_count"]:
            inline.extend(get(f'{path}/{review["id"]}/comments', page=1))
    record = events(pr, timeline, inline, me, teams, requested, previous, reviews=reviews)
    if pr["state"] == "open" and not record["draft"] and login(pr) != me:
        detail = get(f"{root}/pulls/{number}")
        reviewed = any(t["type"] == "review" and login(t) == me for t in timeline)
        record["card"] = card_info(pr, detail)
        record["roster"] = roster_entry(pr, detail, me, teams, reviewed)
    record.update(
        repo=repo, number=number, title=pr["title"], author=login(pr), state=pr["state"]
    )
    return record


def report(progress, stage, done, total):
    if progress is not None:
        # Never include a URL, account, query or PR content in a progress frame.
        progress({"progress": stage, "done": done, "total": total})


def step(progress, stage, call, *, index=0, total=1):
    if index == 0:
        report(progress, stage, 0, total)
    result = call()
    report(progress, stage, index + 1, total)
    return result


def detail_batches(prs, current, progress):
    """Count each distinct PR once, including cache hits and failed attempts."""
    stale = [(url, prev) for url, prev in prs.items()
             if url not in current and (prev["state"] == "open" or "approved_at" not in prev)]
    total = len(stale) + len(current)
    report(progress, "details", 0, total)

    def walk(batch, offset):
        for done, pair in enumerate(batch, offset + 1):
            yield pair
            # The caller's continue (cached, no longer relevant, or failed)
            # also resumes the generator here and completes this item.
            report(progress, "details", done, total)

    return walk(stale, 0), walk(current.items(), len(stale))


def sync(me, old, progress=None):
    get = partial(api, account=me)
    now = int(time.time())
    teams = {t["id"]: t["name"] for t in step(progress, "teams", lambda: get("user/teams", page=1))}

    def search(**params):
        return {
            p["html_url"]: p for p in get("repos/issues/search", type="pulls", **params)
        }

    requested = step(progress, "requested", lambda: search(state="open", review_requested="true"))
    # Submitted reviews can stay on the roster after a dismissed approval,
    # even when the PR no longer appears in review_requested.
    reviewed = step(progress, "reviewed", lambda: search(state="open", reviewed="true"))
    mentioned = step(progress, "mentions", lambda: search(state="open", mentioned="true"),
                     total=2 if old.get("synced") else 1)
    if old.get("synced"):
        since = datetime.fromtimestamp(old["synced"] - 120, timezone.utc).isoformat()
        mentioned.update(step(progress, "mentions", lambda: search(state="closed", mentioned="true", since=since),
                              index=1, total=2))
    prs = old.get("prs", {}).copy()
    current = {**reviewed, **requested, **mentioned}
    failed = []
    stale, active = detail_batches(prs, current, progress)
    for url, prev in stale:
        try:
            if prev["state"] == "open":
                pr = get(f'repos/{prev["repo"]}/issues/{prev["number"]}')
                if pr["state"] == "open":
                    del prs[url]
                    continue
            prs[url] = close_record(get, prev, me)
        except (RuntimeError, OSError):
            failed.append(url)
    for url, pr in active:
        prev = prs.get(url)
        signature = [
            9,
            pr["title"],
            pr["updated_at"],
            pr["pull_request"]["draft"],
            url in requested,
            url in mentioned,
            sorted(teams),
            pr["state"],
        ]
        if (
            prev
            and prev["signature"] == signature
            and url not in old.get("failed", [])
            and now - prev["checked"] < 1800
        ):
            continue
        try:
            record = inspect_pr(
                get, pr, me, teams, url in requested, url in mentioned, prev
            )
        except (RuntimeError, OSError):
            failed.append(url)
            continue
        prs[url] = dict(record, signature=signature, checked=now)
    # Retry the same closed-PR interval if a detail request failed.
    return dict(
        prs=prs,
        synced=old.get("synced", now) if failed else now,
        teams=list(teams.values()),
        failed=failed,
    )


def rows(data):
    return sorted(
        [(p, e) for p in data.get("prs", {}).values() for e in p["events"]],
        key=lambda pair: pair[1]["time"],
        reverse=True,
    )


def save(path, data):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    temp = path.with_suffix(".tmp")
    temp.touch(mode=0o600)
    temp.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    temp.replace(path)


def read(path):
    # Path.exists() can mask access errors, which must not look like first sync.
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}


LEGACY_FAILURES = {
    "cli", "credentials", "otp", "scope", "password_endpoint", "password_redirect",
    "password_disabled", "token", "client", "discovery", "access", "rate", "incomplete",
}
DETAILED_FAILURES = LEGACY_FAILURES | {
    "auth", "network", "server", "cli_missing", "cli_identity", "cli_timeout", "cli_launch",
    "cli_failed", "cli_auth", "timeout", "tls", "dns", "connection", "server_error",
    "invalid_response", "not_found", "cache", "request", "unexpected",
}


def failure_code(exc, detailed):
    if detailed:
        code = service.classify(exc)
        return code if code in DETAILED_FAILURES else "unexpected"
    if isinstance(exc, PermissionError):
        return "auth"
    return str(exc) if isinstance(exc, RuntimeError) and str(exc) in LEGACY_FAILURES else "network"


def snapshot(user=None, *, host, progress=None):
    user = user or api("user")
    path = account_path(user, host)
    try:
        old = read(path)
        if progress is not None and (not isinstance(old, dict) or not isinstance(old.get("prs", {}), dict)
                                     or not isinstance(old.get("failed", []), list)
                                     or not isinstance(old.get("synced", 0), (int, float))):
            raise RuntimeError("cache")
    except (OSError, ValueError):
        if progress is not None:
            raise RuntimeError("cache") from None
        raise
    error = ""
    failed_count = 0
    try:
        if host == service.GITHUB:
            data = github_feed.sync(client.get, sys.modules[__name__], user["login"], old, progress)
        else:
            data = sync(user["login"], old, progress)
        # gh can switch active accounts between subprocesses. Discard a mixed sync.
        if host == service.GITHUB and client.cli_user and client.get("user")["id"] != user["id"]:
            raise RuntimeError("cli_identity" if progress is not None else "cli")
        if data["failed"]:
            failed_count = len(data["failed"])
            error = "partial"
        try:
            step(progress, "saving", lambda: save(path, data))
        except (OSError, ValueError):
            if progress is None:
                raise
            # Keep the newly fetched rows available to the desktop for this session.
            error = "cache"
    except (RuntimeError, OSError, ValueError) as exc:
        data = old
        failed_count = 0
        error = failure_code(exc, True) if progress is not None else (
            str(exc) if isinstance(exc, RuntimeError) else "network")
    return dict(account=f"{host}-{int(user['id'])}", login=user["login"], error=error,
                updated=data.get("synced", 0), roster=roster_rows(data),
                failedCount=failed_count,
                items=[dict(e, id=f'{p["repo"]}#{p["number"]}/{e["id"]}',
                            repo=p["repo"], number=p["number"], title=p["title"],
                            author=p["author"], state=p["state"], card=p.get("card")) for p,e in rows(data)
                       if not e["id"].startswith("r-")])


def preview(get, repo, number, github):
    if (not re.fullmatch(r"[\w.-]+/[\w.-]+", repo) or any(p in {".", ".."} for p in repo.split("/"))
            or type(number) is not int or number <= 0):
        raise ValueError("preview")
    root = f"repos/{repo}"
    path = f"{root}/pulls/{number}"
    detail = get(path)
    result = {"summary": str(detail.get("body") or "").strip()[:2000]}
    try:
        states = {}
        for review in get(path + "/reviews", page=1):
            state = review.get("state")
            if login(review) and state in {"APPROVED", "REQUEST_CHANGES", "CHANGES_REQUESTED", "DISMISSED"}:
                states[login(review)] = "DISMISSED" if review.get("dismissed") or review.get("stale") else state
        result["approvals"] = sum(v == "APPROVED" for v in states.values())
        result["changes"] = sum(v in {"REQUEST_CHANGES", "CHANGES_REQUESTED"} for v in states.values())
    except (RuntimeError, OSError, ValueError, KeyError):
        pass
    sha = (detail.get("head") or {}).get("sha", "")
    if not re.fullmatch("[0-9a-fA-F]{7,64}", sha):
        return result
    statuses = []
    try:
        status = get(f"{root}/commits/{sha}/status")
        if status.get("statuses") or status.get("total_count"):
            statuses.append(status.get("state"))
    except (RuntimeError, OSError, ValueError):
        pass
    if github:
        try:
            checks = get(f"{root}/commits/{sha}/check-runs")
            for check in checks.get("check_runs", []):
                statuses.append(check.get("conclusion") or "pending")
            if checks.get("total_count", 0) > len(checks.get("check_runs", [])):
                statuses.append("unknown")
        except (RuntimeError, OSError, ValueError):
            pass
    if statuses:
        if any(s in {"error", "failure", "cancelled", "timed_out", "action_required"} for s in statuses):
            result["ci"] = "failure"
        elif "pending" in statuses or "running" in statuses:
            result["ci"] = "pending"
        elif all(s in {"success", "neutral", "skipped"} for s in statuses) and "success" in statuses:
            result["ci"] = "success"
    return result


def send(message):
    print(json.dumps(message), flush=True)


class SyncReporter:
    def __init__(self, emit):
        self.emit = emit
        self.stage = {"progress": "account", "done": 0, "total": 0}
        self.detail_error = None

    def __call__(self, frame):
        if "retry" in frame:
            if frame["retry"]:
                report(self.emit, "retrying", frame["retry"], 2)
            else:
                self.emit(self.stage)
            return
        if "progress" in frame:
            self.stage = frame
        if (self.stage["progress"] == "details" and frame.get("pr")
                and frame.get("retrying") is False):
            self.detail_error = frame["diagnostic"]
        self.emit(frame)


def next_code():
    send({"next_otp": True})
    # select() only handles sockets on Windows. The desktop client enforces
    # the same two-minute deadline on its redirected pipe there.
    if os.name != "nt":
        import select
        if not select.select([sys.stdin], [], [], 120)[0]:
            raise RuntimeError("otp")
    return sys.stdin.readline(16).strip()


if __name__ == "__main__":
    detailed = False
    try:
        config = json.loads(sys.stdin.readline())
        detailed = config.get("progress") is True
        if detailed:
            service.detailed = True
            reporter = SyncReporter(send)
            service.diagnose = reporter
        if "discover" in config:
            send({"accounts": service.discover(config["discover"])})
            sys.exit(0)
        if "preview" in config:
            auth = config["session"]
            reader = service.Client(auth["host"], auth.get("access_token"), auth.get("personal", False),
                                    cli_user=auth.get("cli_user"))
            if reader.cli_user and reader.get("user")["id"] != auth["uid"]:
                raise service.cli_failure("cli_identity")
            result = preview(reader.get, config["preview"], config["number"], reader.host == service.GITHUB)
            if reader.cli_user and reader.get("user")["id"] != auth["uid"]:
                raise service.cli_failure("cli_identity")
            send(result)
            sys.exit(0)
        client, identity = service.authorize(config, send, next_code)
        result = snapshot(identity, host=client.host, progress=reporter if detailed else None)
        if detailed and result["error"] == "partial" and reporter.detail_error:
            result["detailError"] = reporter.detail_error
        send({"snapshot": result})
    except Exception as exc:
        send({"failure": failure_code(exc, detailed)})
