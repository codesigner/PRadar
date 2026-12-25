"""Normalize GitHub REST responses for the two review queues."""
import time
from datetime import datetime, timezone


def inspect(get, feed, issue, me, teams, previous):
    repo = issue["repository_url"].split("/repos/")[-1]
    n = issue["number"]
    root = f"repos/{repo}"
    path = f"{root}/pulls/{n}"
    detail = get(path)
    pr = dict(issue, repository={"full_name": repo}, pull_request={"draft": detail.get("draft", False)})
    users = detail.get("requested_reviewers") or []
    groups = detail.get("requested_teams") or []
    detail["requested_reviewers_teams"] = groups
    timeline = []
    for event in get(f"{root}/issues/{n}/timeline", page=1):
        if event["event"] not in ("review_requested", "review_request_removed", "ready_for_review"):
            continue
        item = dict(id=event["id"], created_at=event["created_at"], user=event.get("actor"))
        if event["event"] == "ready_for_review":
            timeline.append(dict(item, type="change_title", old_title="Draft:", new_title="Ready"))
            continue
        team, user = event.get("requested_team"), event.get("requested_reviewer")
        current = (team and any(g["id"] == team["id"] for g in groups)) or (
            user and any(u["id"] == user["id"] for u in users))
        if current:
            timeline.append(dict(item, type="review_request", assignee=user, assignee_team=team,
                                 removed_assignee=event["event"] == "review_request_removed"))
    reviews = get(path + "/reviews", page=1)
    for r in reviews:
        if r.get("submitted_at") and r["state"] != "PENDING":
            timeline.append(dict(r, id="review"+str(r["id"]), type="review", created_at=r["submitted_at"]))
    notes = []
    for suffix, route in [("issue", f"{root}/issues/{n}/comments"), ("inline", path + "/comments")]:
        notes.extend(dict(c, id=suffix + str(c["id"])) for c in get(route, page=1))
    reviewed = any(t["type"] == "review" and feed.login(t) == me for t in timeline)
    entry = feed.roster_entry(pr, detail, me, teams, reviewed)
    record = feed.events(pr, timeline, notes, me, teams, bool(entry), previous, reviews=reviews)
    record.update(repo=repo, number=n, title=pr["title"], author=feed.login(pr),
                  state=detail["state"], roster=entry, card=feed.card_info(issue, detail))
    return record


def sync(get, feed, me, old, progress=None):
    now = int(time.time())
    teams = {t["id"]: t["name"] for t in feed.step(progress, "teams", lambda: get("user/teams", page=1))}
    def search(q):
        return {p["html_url"]: p for p in get("search/issues", q="is:pr " + q, page=1)}
    requested = feed.step(progress, "requested", lambda: search(f"is:open review-requested:{me}"))
    reviewed = feed.step(progress, "reviewed", lambda: search(f"is:open reviewed-by:{me}"))
    mentioned = feed.step(progress, "mentions", lambda: search(f"is:open mentions:{me}"),
                          total=2 if old.get("synced") else 1)
    if old.get("synced"):
        since = datetime.fromtimestamp(old["synced"] - 120, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        mentioned.update(feed.step(progress, "mentions", lambda: search(f"is:closed mentions:{me} updated:>={since}"),
                                   index=1, total=2))
    current = {**reviewed, **requested, **mentioned}
    prs, failed = old.get("prs", {}).copy(), []
    stale, active = feed.detail_batches(prs, current, progress)
    for url, prev in stale:
        try:
            if prev["state"] == "open":
                detail = get(f'repos/{prev["repo"]}/pulls/{prev["number"]}')
                if detail["state"] == "open":
                    del prs[url]
                    continue
            prs[url] = feed.close_record(get, prev, me)
        except (RuntimeError, OSError):
            failed.append(url)
    for url, issue in active:
        prev = prs.get(url)
        signature = [3, issue["updated_at"], issue["state"], url in requested,
                     url in mentioned, sorted(teams)]
        if prev and prev["signature"] == signature and url not in old.get("failed", []) and now - prev["checked"] < 1800:
            continue
        try:
            record = inspect(get, feed, issue, me, teams, prev)
            prs[url] = dict(record, signature=signature, checked=now)
        except (RuntimeError, OSError):
            failed.append(url)
    return dict(prs=prs, failed=failed, synced=old.get("synced", now) if failed else now)
