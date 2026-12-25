"""Offline protocol fixture. No local CLI, browser or server access."""
import json
import time


def send(value):
    print(json.dumps(value), flush=True)


request = json.loads(input())
assert request["progress"] is True
if "discover" in request:
    # A duplicate and a mismatched platform should not create extra choices.
    time.sleep(0.15)
    matched = {"host": "github.com" if request["discover"] == "gh" else "git.example.org:444",
               "username": "Bob"}
    send({"accounts": [matched, matched, {"host": "https://wrong.example.org/path", "username": "Wrong"}]})
elif "preview" in request:
    if request["preview"] == "owner/slow":
        time.sleep(30)
    send({"summary": "测试", "ci": "success"})
elif "second" in request:
    send({"next_otp": True})
    send({"ok": input() == "123456"})
else:
    host = request["host"]
    username = request.get("cli_user") or request.get("session", {}).get("username") or "Alice"
    uid = 456 if username == "Bob" else 123
    account = host + "-" + str(uid)
    if "login" in request:
        if request.get("fail"):
            send({"diagnostic":"cli_auth","http":401,"exit":1,"operation":"placeholder-test"})
            send({"failure": "auth"})
            raise SystemExit
        if request.get("private"):
            time.sleep(30)
        session = dict(host=host, username=username, uid=uid)
        if "cli_user" in request:
            session["cli_user"] = username
        else:
            session.update(access_token="placeholder-test", client_id=request.get("client_id", ""))
        send({"session": session})
    else:
        assert request["session"]["uid"] == uid
        assert request["session"]["host"] == host
        if username == "Bob":
            assert "access_token" not in request["session"]
    send({"progress":"details","done":7,"total":20})
    send({"diagnostic":"timeout","operation":"comments","pr":142,"page":1,"attempt":1,"retrying":True})
    send({"progress":"saving","done":1,"total":1})
    send({"snapshot": {"account": account, "login": username, "items": [],
                       "roster": [], "updated": 123 if "login" in request else 456, "error": ""}})
