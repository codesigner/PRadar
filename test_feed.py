import unittest
from tempfile import TemporaryDirectory
from pathlib import Path
from unittest.mock import patch
import feed


def item(i, kind="review_request", who="bob", **fields):
    return dict(
        id=i,
        type=kind,
        created_at=f"2026-12-01T10:{i:02}:00+08:00",
        user={"login": who},
        **fields,
    )


def invite(i, **fields):
    return item(i, assignee={"login": "alice"}, **fields)


def group(i, team=42):
    return item(i, assignee_team={"id": team, "name": "Alpha"})


class FeedTest(unittest.TestCase):
    def setUp(self):
        self.pr = dict(
            html_url="https://git.example.org/org/repo/pulls/1",
            state="open",
            title="Fix",
            created_at=item(0)["created_at"],
            updated_at=item(5)["created_at"],
            pull_request={"draft": False},
            number=1,
            repository={"full_name": "org/repo"},
            user={"login": "bob"},
        )

    def record(self, timeline, inline=(), previous=None):
        return feed.events(
            self.pr, timeline, list(inline), "alice", {42: "Alpha"}, True, previous
        )

    def test_personal_and_team(self):
        data = self.record([invite(1), group(2), group(3, 55)])
        self.assertEqual([e["kind"] for e in data["events"]], ["个人邀请", "团队邀请"])
        self.assertEqual(feed.rows({"prs": {"a": data}})[0][1]["target"], "Alpha")

    def test_ready(self):
        for title, draft in [("Fix", True), ("(WIP) Fix", False)]:
            self.pr.update(title=title, pull_request={"draft": draft})
            prev = self.record([invite(1)])
            self.assertFalse(prev["events"])
            self.pr.update(title="Fix", pull_request={"draft": False})
            event = self.record([invite(1)], previous=prev)["events"][0]
            self.assertEqual(event["time"], feed.stamp(self.pr["updated_at"]))

    def test_ready_before_later_edits(self):
        change = item(3, "change_title", old_title="WIP: Fix", new_title="Fix")
        self.assertEqual(
            self.record([group(1), change])["events"][0]["time"],
            feed.stamp(change["created_at"]),
        )

    def test_re_request(self):
        history = [invite(1), item(2, "review", "alice"), item(3, "pull_push")]
        original = self.record(history)["events"][0]
        self.assertTrue(original["answered"])
        new = self.record(history + [invite(4)])["events"][0]
        self.assertFalse(new["answered"])
        self.assertEqual(new["kind"], "重新评审")
        self.assertNotEqual(original["id"], new["id"])
        self.assertFalse(
            self.record(history + [invite(4, removed_assignee=True)])["events"]
        )

    def test_mentions(self):
        link = self.pr["html_url"] + "#issuecomment-8"
        timeline = [
            item(1, "comment", body="@alice2"),
            item(2, "review", body="@Alice."),
            item(3, "comment", "alice", body="@alice"),
            item(4, "comment", body="`@alice`"),
            item(5, "comment", body="> @alice"),
            item(6, "comment", body="Hi @alice"),
        ]
        events = self.record(
            timeline, [item(8, "comment", body="@alice!", html_url=link)]
        )["events"]
        self.assertEqual([e["id"] for e in events], ["c2", "c6", "c8"])
        self.assertEqual(events[-1]["url"], link)

    def test_gitea_approval_clears_earlier_mentions_only(self):
        timeline = [invite(1), group(2), item(3, "comment", body="@alice"),
                    item(4, "review", "alice", review_id=10),
                    item(5, "review", body="@alice", review_id=11)]
        reviews = [dict(id=10, state="APPROVED", comments_count=2, user={"login":"alice"},
                        submitted_at=item(4)["created_at"]),
                   dict(id=11, state="APPROVED", comments_count=0, user={"login":"bob"},
                        submitted_at=item(5)["created_at"])]

        def get(path, **params):
            if path.endswith("/timeline"):
                return timeline
            if path.endswith("/reviews"):
                return reviews
            if path.endswith("/comments"):
                return [item(2, "comment", body="@alice"), item(6, "comment", body="@alice")]
            return {"requested_reviewers": [{"login": "alice"}]}

        def inspect():
            return feed.inspect_pr(get, self.pr, "alice", {42:"Alpha"}, True, True, None)
        record = inspect()
        self.assertTrue(record["roster"]["reviewed"])
        self.assertEqual([e["answered"] for e in record["events"]], [True, True, True, False, True, False])
        timeline.append(invite(7))
        latest = inspect()["events"][0]
        self.assertEqual(latest["kind"], "重新评审")
        self.assertFalse(latest["answered"])

    def test_other_reviews_do_not_clear_mentions(self):
        notes = [item(1, "comment", body="@alice")]
        for who, state in [("bob", "APPROVED"), ("alice", "COMMENT"), ("alice", "REQUEST_CHANGES"),
                           ("alice", "PENDING")]:
            review = dict(user={"login":who}, state=state, submitted_at=item(2)["created_at"])
            record = feed.events(self.pr, notes, [], "alice", {}, False, reviews=[review])
            self.assertFalse(record["events"][0]["answered"])

    def test_latest_approval_and_same_second(self):
        notes = [item(i, "comment", body="@alice") for i in (1,3,4,5)]
        reviews = [dict(user={"login":"alice"}, state="APPROVED", submitted_at=item(i)["created_at"])
                   for i in (4,2)]
        result = feed.events(self.pr, notes, [], "alice", {}, False, reviews=reviews)
        self.assertEqual([e["answered"] for e in result["events"]], [True, True, False, False])
        self.assertEqual(self.record(notes, previous=result)["events"], result["events"])

    def test_approval_before_close_between_polls(self):
        previous = dict(repo="org/repo", number=1, state="open", events=[
            dict(kind="评论提及", answered=False, time=feed.stamp(item(1)["created_at"]))])
        def get(path, **params):
            self.assertEqual(path, "repos/org/repo/pulls/1/reviews")
            return [dict(user={"login":"alice"}, state="APPROVED", submitted_at=item(2)["created_at"])]
        closed = feed.close_record(get, previous, "alice")
        self.assertEqual(closed["state"], "closed")
        self.assertTrue(closed["events"][0]["answered"])

    def test_migration(self):
        timeline = [item(1, "review", "alice", review_id=9)]
        reviews = [
            dict(
                id=9,
                state="REQUEST_REVIEW",
                team=None,
                user={"login": "alice"},
                submitted_at=item(1)["created_at"],
                comments_count=0,
            )
        ]

        def get(path, **params):
            if path.endswith("/pulls/1"):
                return {"requested_reviewers": [{"login": "alice"}]}
            return timeline if path.endswith("timeline") else reviews

        data = feed.inspect_pr(get, self.pr, "alice", {}, True, False, None)
        self.assertEqual(data["events"], [])
        self.assertTrue(data["roster"]["personal"])
        self.assertFalse(data["roster"]["reviewed"])

    def test_roster(self):
        detail = dict(requested_reviewers=[{"login":"alice"}],
                      requested_reviewers_teams=[{"id":42,"name":"Alpha"},{"id":55,"name":"Beta"}])
        def entry():
            return feed.roster_entry(self.pr, detail, "alice", {42:"Alpha"}, True)
        self.assertEqual(entry()["groups"], ["Alpha"])
        self.assertTrue(entry()["personal"] and entry()["reviewed"])
        detail["requested_reviewers"] = []
        self.assertFalse(entry()["personal"])
        for key, value in [("state", "closed"), ("title", "WIP: Test"), ("user", {"login":"alice"}),
                           ("pull_request", {"draft":True})]:
            with patch.dict(self.pr, {key:value}):
                self.assertIsNone(entry())
        detail["requested_reviewers_teams"] = []
        self.assertIsNone(entry())

    def test_closed_roster_and_sort(self):
        def row(time, state="open"):
            return dict(state=state, draft=False, roster=dict(updated=time))
        data = dict(prs={"1":row(10), "2":row(15, "closed"), "3":row(12)})
        self.assertEqual([p["updated"] for p in feed.roster_rows(data)], [12,10])


    def test_reviewed_only_pr_with_dismissed_approval_and_inline_mention(self):
        url = self.pr["html_url"]
        detail = {"requested_reviewers": [{"login": "alice"}]}
        reviews = [dict(id=4, state="APPROVED", comments_count=1)]
        timeline = [item(1, "review", "alice", review_id=4),
                    item(2, "dismiss_review", review_id=4), item(3, "pull_push")]
        reply = item(7, "comment", body="long " * 60 + "@alice please check",
                     html_url=url + "#issuecomment-7")

        def api(path, account, **params):
            if path == "user/teams":
                return []
            if path.endswith("search"):
                return [self.pr] if params.get("reviewed") == "true" else []
            if path.endswith("timeline"):
                return timeline
            if path.endswith("reviews"):
                return reviews
            if path.endswith("/4/comments"):
                return [reply]
            if path.endswith("/pulls/1"):
                return detail
            self.fail(path)

        with patch.object(feed, "api", api):
            data = feed.sync("alice", {})
            self.assertEqual(data["failed"], [])
            roster, = feed.roster_rows(data)
            self.assertTrue(roster["personal"] and roster["reviewed"])
            (_, event), = feed.rows(data)
            self.assertEqual(event["kind"], "评论提及")
            self.assertEqual(event["url"], reply["html_url"])
            self.assertIn("@alice", event["excerpt"])
            reviews[0]["comments_count"] = 0
            self.assertFalse(feed.rows(feed.sync("alice", {})))
            detail["requested_reviewers"] = []
            self.assertFalse(feed.roster_rows(feed.sync("alice", {})))

    def test_accounts(self):
        with TemporaryDirectory() as tmp, patch.object(feed, "CACHE", Path(tmp)):
            a, b = [
                feed.account_path({"id": i}, "git.example.org").with_suffix(".done.json") for i in (1, 2)
            ]
            feed.save(a, {"c8": True})
            self.assertEqual(feed.read(b), {})
            feed.save(b, {"c8": False})
            self.assertTrue(feed.read(a)["c8"])

        def api(path, account, **params):
            if path == "user/teams":
                return [{"id": 42, "name": "Alpha"}] if account == "alice" else []
            if path.endswith("search") and "review_requested" in params:
                return [self.pr]
            if path.endswith("/pulls/1"):
                return {"requested_reviewers_teams": [{"id": 42,"name": "Alpha"}]}
            if path.endswith("timeline"):
                return [dict(group(1), review_id=9)]
            return []

        with patch.object(feed, "api", api):
            self.assertEqual(len(feed.rows(feed.sync("alice", {}))), 1)
            self.assertFalse(feed.rows(feed.sync("carol", {})))


class SnapshotTest(unittest.TestCase):
    def setUp(self):
        cache = TemporaryDirectory()
        self.addCleanup(cache.cleanup)
        patcher = patch.object(feed, "CACHE", Path(cache.name))
        patcher.start()
        self.addCleanup(patcher.stop)
        self.user = {"id": 42, "login": "alice"}

    def test_snapshot_identifiers_and_order(self):
        data = {"synced": 100, "failed": [], "prs": {}}
        for repo, when in [("org/a", 1), ("org/b", 2)]:
            data["prs"][repo] = dict(
                repo=repo, number=7, title="PR", author="bob", state="open",
                events=[dict(id="c1", time=when)],
            )
        with patch.object(feed, "api", return_value=self.user), patch.object(
            feed, "sync", return_value=data
        ):
            result = feed.snapshot(host="git.example.org")
        self.assertEqual([e["id"] for e in result["items"]], ["org/b#7/c1", "org/a#7/c1"])
        self.assertEqual(result["updated"], 100)
        self.assertEqual(feed.read(feed.account_path(self.user, "git.example.org")), data)

    def test_offline_cache_is_per_user(self):
        feed.save(feed.account_path(self.user, "git.example.org"), {"synced": 100})
        with patch.object(feed, "api", return_value=self.user) as api, patch.object(
            feed, "sync", side_effect=RuntimeError("offline")
        ):
            cached = feed.snapshot(host="git.example.org")
            self.assertEqual(cached["error"], "offline")
            self.assertEqual(cached["updated"], 100)
            api.return_value = {"id": 43, "login": "carol"}
            self.assertEqual(feed.snapshot(host="git.example.org")["updated"], 0)


class CardInfoTests(unittest.TestCase):
    def test_card_stats_and_avatar(self):
        avatar = "https://git.example.org/avatars/1"
        detail = dict(additions=0, deletions=4, changed_files=1, body="not cached")
        self.assertEqual(feed.card_info({"user": {"avatar_url": avatar}}, detail),
                         dict(avatar=avatar, additions=0, deletions=4, changed_files=1))

    def test_unavailable_stats_are_omitted(self):
        self.assertEqual(feed.card_info({}, dict(additions=None, deletions=-1, changed_files="3")), {})

class PreviewTests(unittest.TestCase):
    def test_latest_decision_and_check_failure(self):
        def get(path, **kwargs):
            if path.endswith("/reviews"):
                return [dict(user=dict(login="a"), state=state) for state in ["APPROVED", "CHANGES_REQUESTED"]]
            if path.endswith("/status"):
                return dict(total_count=1, state="success")
            if path.endswith("/check-runs"):
                return dict(check_runs=[dict(conclusion="failure")])
            return dict(head=dict(sha="a" * 40), body="x" * 2400)

        result = feed.preview(get, "org/project", 1, True)
        self.assertEqual(result, dict(approvals=0, changes=1, summary="x" * 2000, ci="failure"))

    def test_optional_permissions_and_input(self):
        def get(path, **kwargs):
            if path.endswith("/1"):
                return dict(head=dict(sha="1" * 40))
            raise PermissionError()

        self.assertEqual(feed.preview(get, "org/project", 1, False), dict(summary=""))
        for invalid in ["org/..", "repo", "a/b?key", "//other", "https://example.org/test"]:
            with self.assertRaises(ValueError):
                feed.preview(get, invalid, 1, False)


if __name__ == "__main__":
    unittest.main()
