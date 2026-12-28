"""The server the iPhone app talks to, with stand-ins for Tailscale and launchctl. Nothing real is changed.

    python3 e2e/test_phone.py            every test
    python3 e2e/test_phone.py media      only tests with these words in their name
"""
import http.client, json, os, shutil, socket, sqlite3, subprocess, sys, tempfile, threading, time, traceback, uuid

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOOL = os.path.join(ROOT, ".build/debug/reddle")
AFTER = os.path.join(ROOT, "demo/shots/08-pay-after.png")
OWNER = "me@example.com"

FAKE_TAILSCALE = """#!/usr/bin/env python3
import json, os, sys
here = os.path.dirname(os.path.abspath(__file__)); f = os.path.join(here, "serve.json"); a = sys.argv[1:]
web = json.load(open(f)) if os.path.exists(f) else {}
state = json.load(open(os.path.join(here, "state.json")))
if state.get("silent"): sys.exit("failed to connect to local Tailscale service")
if a[:1] == ["status"]:
    print(json.dumps({"BackendState": state["backend"], "CertDomains": ["mac.tail1.ts.net"] if state["https"] else None,
      "Self": {"DNSName": "mac.tail1.ts.net.", "UserID": 7}, "User": {"7": {"LoginName": state["owner"]}}}))
elif a == ["serve", "status", "--json"]:
    print(json.dumps({"TCP": {p: {"HTTPS": True} for p in web}, "Web": {f"mac.tail1.ts.net:{p}": {"Handlers": {"/": {"Proxy": t}}} for p, t in web.items()}}))
elif a[:1] == ["serve"]:
    if state.get("refuses"): sys.exit("this node is not allowed to serve " + a[-1])
    p = next(x.split("=")[1] for x in a if x.startswith("--https="))
    if a[-1] == "off": web.pop(p, None)
    else: web[p] = a[-1]
    json.dump(web, open(f, "w"))
"""

# Starts and stops the server like the real one, but only the one from this test.
FAKE_LAUNCHCTL = """#!/usr/bin/env python3
import os, plistlib, signal, subprocess, sys
here = os.path.dirname(os.path.abspath(__file__)); f = os.path.join(here, "server.pid"); a = sys.argv[1:]
open(os.path.join(here, "launchctl.log"), "a").write(" ".join(a) + "\\n")
if a[0] == "bootout" and os.path.exists(f):
    try: os.kill(int(open(f).read()), signal.SIGKILL)
    except ProcessLookupError: pass
    os.remove(f)
if a[0] == "bootstrap":
    p = plistlib.load(open(a[2], "rb")); quiet = subprocess.DEVNULL
    s = subprocess.Popen(p["ProgramArguments"], env={**os.environ, **p.get("EnvironmentVariables", {})}, stdin=quiet, stdout=quiet, stderr=quiet, start_new_session=True)
    open(f, "w").write(str(s.pid))
"""

def stand_ins(folder):
    """Puts a pretend `tailscale` and `launchctl` in a folder. Returns what sets the state of Tailscale."""
    os.mkdir(folder)
    for name, text in {"tailscale": FAKE_TAILSCALE, "launchctl": FAKE_LAUNCHCTL}.items():
        p = os.path.join(folder, name); open(p, "w").write(text); os.chmod(p, 0o755)
    def state(backend="Running", https=True, owner=OWNER, **more):
        with open(os.path.join(folder, "state.json"), "w") as f: json.dump({"backend": backend, "https": https, "owner": owner, **more}, f)
    state()
    return state
def free_port():
    with socket.socket() as s: s.bind(("127.0.0.1", 0)); return s.getsockname()[1]
def stop_stand_ins(folder): subprocess.run([os.path.join(folder, "launchctl"), "bootout"])

class Mac:
    def __init__(self, *args, serve=True):
        self.dir = tempfile.mkdtemp(prefix="reddle-phone-")
        self.tools = os.path.join(self.dir, "tools"); self.state = stand_ins(self.tools)
        self.env = {**os.environ, "REDDLE_HOME": os.path.join(self.dir, "home"), "REDDLE_TOOLS": self.tools, "REDDLE_READ": "0", "REDDLE_PHONE_PORT": str(free_port())}
        self.cli("import", os.path.join(ROOT, "demo/fernway.json"))
        self.p = None
        if serve: self.serve(*(args or ("--local",)))

    def serve(self, *args):
        self.p = subprocess.Popen([TOOL, "serve", "--port", "0", *args], env=self.env, stdout=subprocess.PIPE, text=True)
        self.port = int(self.p.stdout.readline().rsplit(":", 1)[1])
    def cli(self, *a, ok=True):
        r = subprocess.run([TOOL, *a], cwd=self.dir, env=self.env, capture_output=True, text=True, timeout=60)
        if ok and r.returncode: raise AssertionError(r.stderr)
        return r.stdout if ok else r
    def ask(self, path, method="GET", body=None, **headers):
        h = {"Reddle-Phone": "1", **{k.replace("_", "-"): v for k, v in headers.items()}}
        h = {k: v for k, v in h.items() if v is not None}
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=20)
        c.request(method, path, json.dumps(body) if body is not None else None, h)
        r = c.getresponse(); d = r.read(); c.close()
        r.data = d
        r.json = json.loads(d) if (r.getheader("Content-Type") or "").startswith("application/json") and d else None
        return r
    def key(self):
        """What Tailscale puts in front of every path."""
        db = sqlite3.connect(os.path.join(self.env["REDDLE_HOME"], "reddle.sqlite")); k = db.execute("SELECT value FROM setting WHERE key = 'phone.key'").fetchone()[0]; db.close()
        return "/" + k
    def ws(self, v="v2"): return self.ask(f"/api/versions/{v}").json
    def do(self, *acts, showing="v2", ids=None):
        cs = [{"id": (ids or [None] * 99)[i] or "x" + uuid.uuid4().hex, "act": a} for i, a in enumerate(acts)]
        r = self.ask("/api/changes", "POST", {"changes": cs, "showing": showing})
        assert r.status == 200, r.data
        return r.json
    def close(self):
        if self.p: self.p.kill(); self.p.wait()
        stop_stand_ins(self.tools)
        shutil.rmtree(self.dir, ignore_errors=True)

def eq(a, b): assert a == b, f"{a!r} is not {b!r}"
def version(m): return next(v["version"]["id"] for p in m.ask("/api/library").json for v in p["versions"])
def draft(m, screen, **more): return {"add": {"note": {"versionId": version(m), "target": "screen", "screenId": screen["id"], "captureId": screen["captures"][-1]["id"], "body": "Too small", "marks": [{"type": "point", "x": 0.5, "y": 0.5}], **more}}}
def first(m): return next(s for s in m.ws(version(m))["screens"] if s["captures"])

# Who may ask

def test_local_mode_needs_an_explicit_library(m):
    for path in (None, ""):
        env = dict(m.env)
        if path is None: env.pop("REDDLE_HOME")
        else: env["REDDLE_HOME"] = path
        env["CFFIXED_USER_HOME"] = env["HOME"] = m.dir
        r = subprocess.run([TOOL, "serve", "--local", "--port", "0"], env=env, capture_output=True, text=True, timeout=5)
        eq(r.returncode, 1)
        assert "REDDLE_HOME" in r.stderr and not os.path.exists(os.path.join(m.dir, ".reddle"))

def test_only_the_owner_gets_in(m):
    m.p.kill(); m.p.wait(); m.serve()  # as it runs for real, without --local
    mine = {"Host": "mac.tail1.ts.net:8444", "Tailscale_User_Login": OWNER}; lib = m.key() + "/api/library"
    eq(m.ask(lib, **mine).status, 200); eq(m.ask(m.key(), **mine).status, 200)
    eq(m.ask(lib, **{**mine, "Tailscale_User_Login": "else@example.com"}).status, 403)
    eq(m.ask(lib, Host="mac.tail1.ts.net:8444").status, 403)  # Funnel, or a device with a tag
    eq(m.ask(lib).status, 403)
    # Another program on this Mac can say anything, but it does not know what only Tailscale was told.
    for path in ["/api/library", "/", "/" + "0" * 36 + "/api/library", m.key() + "x/api/library"]: eq(m.ask(path, **mine).status, 403)
    m.state(owner="someone@example.com"); m.p.kill(); m.p.wait(); m.serve()
    eq(m.ask(lib, **mine).status, 403)

def test_strangers_are_refused_before_they_send_anything(m):
    m.p.kill(); m.p.wait(); m.serve(); lines = []
    for _ in range(140):  # more than there are places
        s = socket.create_connection(("127.0.0.1", m.port), timeout=5); lines.append(s)
        s.sendall(f"POST {m.key()}/api/changes HTTP/1.1\r\nHost: mac.tail1.ts.net\r\nTailscale-User-Login: else@example.com\r\nContent-Length: 8000000\r\n\r\n".encode())
        assert s.recv(100).startswith(b"HTTP/1.1 403")
    eq(m.ask(m.key() + "/api/hello", Host="mac.tail1.ts.net", Tailscale_User_Login=OWNER).status, 200)

def test_another_reddle_at_the_same_address_says_no(m):
    mine = m.ask("/api/hello").json["id"]
    eq(m.ask("/api/library", Reddle_Library=mine).status, 200)
    s = first(m); r = m.ask("/api/changes", "POST", {"changes": [{"id": "x" + uuid.uuid4().hex, "act": draft(m, s)}]}, Reddle_Library="other")
    eq(r.status, 409); assert "Another Reddle" in r.json["error"]; eq([n for n in m.ws(version(m))["notes"] if n["body"] == "Too small"], [])

def test_web_pages_do_not_get_in(m):
    eq(m.ask("/api/library", Host="evil.example").status, 403)
    eq(m.ask("/api/library", Host="127.0.0.1.evil.example").status, 403)
    eq(m.ask("/api/library", Reddle_Phone=None).status, 403)
    r = m.ask("/api/library", "OPTIONS", Origin="https://evil.example", Access_Control_Request_Headers="reddle-phone", Reddle_Phone=None)
    assert r.status == 403 and r.getheader("Access-Control-Allow-Origin") is None
    r = m.ask("/", Reddle_Phone=None)
    assert r.status == 200 and b"Reddle is running" in r.data and b"Fernway" not in r.data

def test_other_versions_are_told_what_to_update(m):
    r = m.ask("/api/hello", Reddle_Phone="99"); eq(r.status, 426); assert "Mac" in r.json["error"]
    r = m.ask("/api/hello", Reddle_Phone="0"); eq(r.status, 426); assert "iPhone" in r.json["error"]

def test_nonsense_does_not_stop_the_server(m):
    for junk in [b"\r\n\r\n", b"GET\r\n\r\n", b"GET / HTTP/1.1\r\nContent-Length: -5\r\n\r\n", b"GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n", b"A" * 70000,
                 b"POST /api/changes HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n", b"POST / HTTP/1.1\r\nContent-Length: 99999999999\r\n\r\n"]:
        s = socket.create_connection(("127.0.0.1", m.port), timeout=5); s.sendall(junk)
        try: got = s.recv(100)
        except ConnectionResetError: got = b""
        assert got == b"" or got.startswith(b"HTTP/1.1 4"), got
        s.close()
    eq(m.ask("/api/changes", "POST", {"nothing": 1}).status, 400)
    eq(m.ask("/api/nothing").status, 404); eq(m.ask("/api/versions/v999").status, 404); eq(m.ask("/api/versions/p1").status, 404)
    eq(m.ask("/api/hello").status, 200)

# Reading

def test_the_phone_gets_what_the_mac_shows(m):
    v = version(m); w = m.ws(v)
    mac = json.loads(m.cli("show", v))
    eq([s["id"] for s in w["screens"]], [s["id"] for s in mac["screens"]])
    assert m.dir not in json.dumps(w), "a path on the Mac got out"
    r = m.ask(f"/api/versions/{v}")
    again = m.ask(f"/api/versions/{v}", If_None_Match=r.getheader("ETag"))
    eq(again.status, 304); eq(again.data, b"")
    s = first(m); m.cli("edit", s["id"], "title=Hello")
    eq(m.ask(f"/api/versions/{v}", If_None_Match=r.getheader("ETag")).status, 200)
    assert m.ask("/api/hello").json["name"]

def test_media_whole_in_parts_and_small(m):
    name = first(m)["captures"][-1]["file"]
    whole = m.ask(f"/media/{name}"); eq(whole.status, 200); eq(whole.getheader("Content-Type"), "image/png")
    n = len(whole.data)
    for asked, want in [("bytes=0-1", whole.data[:2]), ("bytes=10-", whole.data[10:]), ("bytes=-7", whole.data[-7:]), (f"bytes={n - 2}-{n + 50}", whole.data[-2:])]:
        r = m.ask(f"/media/{name}", Range=asked); eq(r.status, 206); assert r.data == want, asked
    eq(m.ask(f"/media/{name}", Range=f"bytes={n}-").status, 416)
    small = m.ask(f"/media/{name}?w=200"); eq(small.status, 200); eq(small.getheader("Content-Type"), "image/jpeg")
    assert 500 < len(small.data) < n
    eq(m.ask(f"/media/{name}?w=9999999").status, 400)
    for bad in ["../reddle.sqlite", "..%2f..%2freddle.sqlite", "aa/../../reddle.sqlite", "aa/" + "0" * 24 + ".png", "zz/x.png"]:
        assert m.ask(f"/media/{bad}").status == 404, bad

def test_small_copies_go_when_the_screen_is_deleted_for_good(m):
    s = first(m); m.ask(f"/media/{s['captures'][-1]['file']}?w=200"); small = os.path.join(m.env["REDDLE_HOME"], "small"); eq(len(os.listdir(small)), 1)
    m.cli("rm", s["id"], "--forever", "--yes"); eq(os.listdir(small), [])

def test_a_video_gets_a_still(m):
    v = next(c["file"] for s in m.ws(version(m))["screens"] for c in s["captures"] if c["kind"] == "video")
    r = m.ask(f"/media/{v}?w=300"); eq(r.status, 200); eq(r.data[:2], b"\xff\xd8")
    eq(m.ask(f"/media/{v}", Range="bytes=0-1").status, 206)

# Writing

def test_a_note_from_the_phone_reaches_agents_once(m):
    s = first(m); key = "x" + uuid.uuid4().hex
    a = m.do(draft(m, s), showing=version(m), ids=[key]); b = m.do(draft(m, s), showing=version(m), ids=[key])
    eq(a["outcomes"], b["outcomes"]); n = a["outcomes"][0]["note"]
    mine = [x for x in b["workspace"]["notes"] if x["body"] == "Too small"]; eq(len(mine), 1); eq(mine[0]["id"], n)
    eq(next(x for x in b["workspace"]["screens"] if x["id"] == s["id"])["verdict"], "needs_work")
    # More about it by the id it had on the phone
    m.do({"text": {"note": key, "body": "Much too small", "was": "Too small"}}, {"reply": {"note": key, "body": "On all sizes"}})
    got = json.loads(m.cli("show", n))["note"]
    eq(got["body"], "Much too small"); eq([r["body"] for r in got["replies"]], ["On all sizes"]); eq(got["author"], "reviewer")
    assert "Much too small" in m.cli("pickup", "-v", version(m))

def test_text_changed_on_both_sides_keeps_both(m):
    s = first(m); n = m.do(draft(m, s))["outcomes"][0]["note"]
    m.do({"text": {"note": n, "body": "From the Mac", "was": "Too small"}})
    m.do({"text": {"note": n, "body": "From the phone", "was": "Too small"}})
    says = lambda: json.loads(m.cli("show", n))["note"]["body"]
    eq(says(), "From the Mac\n\nFrom the phone")
    # Typing goes on, and the phone only knows its own words.
    was = "From the phone"
    for now in ["From the phone,", "From the phone, still", "From the phone, still there"]: m.do({"text": {"note": n, "body": now, "was": was}}); was = now
    eq(says(), "From the Mac\n\nFrom the phone, still there")
    m.do({"text": {"note": n, "body": "Too small", "was": was}}); eq(says(), "From the Mac\n\nToo small")  # Undo leaves the other words alone
    m.do({"text": {"note": n, "body": "", "was": "Too small"}}); eq(says(), "From the Mac")

def test_nobody_approves_what_they_did_not_see(m):
    s = first(m); old = s["captures"][-1]["id"]
    m.cli("after", s["id"], AFTER)
    o = m.do({"verdict": {"screen": s["id"], "verdict": "good", "capture": old}})["outcomes"][0]
    assert "new capture" in o["problem"], o
    eq(first(m)["verdict"], "unreviewed")
    new = first(m)["captures"][-1]["id"]
    eq(m.do({"verdict": {"screen": s["id"], "verdict": "good", "capture": new}})["outcomes"][0].get("problem"), None)
    eq(first(m)["verdict"], "good")

def test_fixes_accepted_and_sent_back(m):
    s = first(m); n = m.do(draft(m, s))["outcomes"][0]["note"]
    m.cli("resolve", n, "-m", "Bigger now", "--after", AFTER, "--as", "Claude")
    fix = json.loads(m.cli("show", n))["note"]["fixCaptureId"]
    assert "newer fix" in m.do({"accept": {"note": n, "fix": "c1", "reply": ""}})["outcomes"][0]["problem"]
    m.do({"reopen": {"note": n, "reply": "Still small"}})
    got = json.loads(m.cli("show", n))["note"]; eq(got["status"], "open"); eq(got["replies"][-1]["body"], "Still small")
    assert "open again" in m.do({"accept": {"note": n, "fix": fix, "reply": ""}})["outcomes"][0]["problem"]
    m.cli("resolve", n, "-m", "Now?"); m.do({"accept": {"note": n, "fix": fix, "reply": "Yes"}})
    eq(json.loads(m.cli("show", n))["note"]["status"], "closed")
    m.do({"status": {"note": n, "status": "resolved", "assignee": "Claude"}})  # undo
    eq(json.loads(m.cli("show", n))["note"]["status"], "resolved")

def test_delete_comes_back_and_a_bad_change_does_not_block_the_rest(m):
    s = first(m); n = m.do(draft(m, s))["outcomes"][0]["note"]
    m.do({"remove": {"note": n, "verdict": "unreviewed"}})
    w = m.ws(version(m)); assert n not in [x["id"] for x in w["notes"]]; eq(first(m)["verdict"], "unreviewed")
    o = m.do({"text": {"note": n, "body": "?", "was": ""}}, {"text": {"note": "xnever", "body": "?", "was": ""}}, {"restore": {"note": n, "verdict": "needs_work"}})["outcomes"]
    assert o[0]["problem"] and o[1]["problem"] and not o[2].get("problem"), o
    assert n in [x["id"] for x in m.ws(version(m))["notes"]]
    gone = m.do({**draft(m, s, screenId="s999")})["outcomes"][0]; assert "no longer there" in gone["problem"]

def test_numbers_that_make_no_sense_do_not_break_the_hand_off(m):
    s = first(m); far = {"type": "box", "x": 1e300, "y": -1e300, "w": 1e300, "h": 5}
    m.do(draft(m, s, marks=[far, {"type": "pen", "points": [[1e300, 0], [0, -1e300]]}], time=1e300)); assert "Too small" in m.cli("pickup", "-v", version(m))

def test_the_phone_finds_the_same_mac_after_a_backup_came_back(m):
    s = first(m); before = m.cli("backup").strip(); who = m.ask("/api/hello").json["id"]; key = m.key()
    n = m.do(draft(m, s))["outcomes"][0]["note"]
    db = sqlite3.connect(before); db.execute("DELETE FROM setting WHERE key LIKE 'phone.%'"); db.commit(); db.close()  # as if the phone came later
    m.cli("backup", "restore", before); m.p.kill(); m.p.wait(); m.serve("--local")
    eq(m.ask("/api/hello").json["id"], who); eq(m.key(), key)
    # The number of the note that is gone does not come back for another one.
    new = m.do(draft(m, s, body="Something else"))["outcomes"][0]["note"]; assert int(new[1:]) > int(n[1:]), (n, new)
    assert "no longer there" in m.do({"text": {"note": n, "body": "?", "was": ""}})["outcomes"][0]["problem"]

def test_hand_off_gives_a_prompt(m):
    s = first(m); n = m.do(draft(m, s))["outcomes"][0]["note"]; v = version(m)
    r = m.ask("/api/handoff", "POST", {"versionId": v, "noteIds": [n], "scope": "all"}); eq(r.status, 200)
    assert "Fernway" in r.json["prompt"] and "review.md" in r.json["prompt"]
    note = lambda: next(x for x in m.ws(v)["notes"] if x["id"] == n)
    assert not note().get("handedOffAt")  # not before the words went somewhere
    m.do({"sent": {"handoff": r.json["handoff"], "notes": r.json["notes"], "at": r.json["at"]}}); assert note()["handedOffAt"]

# Live

def test_the_phone_hears_about_changes(m):
    c = http.client.HTTPConnection("127.0.0.1", m.port, timeout=8); c.request("GET", "/api/events", headers={"Reddle-Phone": "1"})
    r = c.getresponse(); eq(r.getheader("Content-Type"), "text/event-stream")
    def line():
        while True:
            l = r.fp.readline().decode().strip()
            if l.startswith("data: "): return l[6:]
    a = line(); s = first(m); t = time.time()
    m.cli("edit", s["id"], "title=Changed")
    b = line(); assert b != a and time.time() - t < 1.5, (a, b, time.time() - t)
    m.do(draft(m, s)); assert line() != b
    c.close()

def test_a_phone_that_left_does_not_keep_the_mac_awake(m):
    import struct
    held = lambda: f"pid {m.p.pid}(" in subprocess.run(["pmset", "-g", "assertions"], capture_output=True, text=True).stdout
    def ask(path):
        s = socket.create_connection(("127.0.0.1", m.port), timeout=5); s.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))  # leaves without a goodbye
        s.sendall(f"GET {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nReddle-Phone: 1\r\n\r\n".encode()); return s
    s = ask("/api/events"); time.sleep(0.5); assert held(), "awake while someone listens"; s.close()
    for i in range(300): ask("/api/library" if i % 3 else "/api/events").close(); time.sleep(0.001 * (i % 2))
    time.sleep(1); assert not held()

def test_a_connection_can_be_used_again(m):
    c = http.client.HTTPConnection("127.0.0.1", m.port, timeout=5); name = first(m)["captures"][-1]["file"]
    for _ in range(3):
        for path in ["/api/hello", f"/media/{name}", "/api/nothing"]: c.request("GET", path, headers={"Reddle-Phone": "1"}); c.getresponse().read()
    out = []
    def pull(): out.append(len(m.ask(f"/media/{name}?w=333").data))
    ts = [threading.Thread(target=pull) for _ in range(12)]; [t.start() for t in ts]; [t.join() for t in ts]
    eq(len(out), 12); eq(len(set(out)), 1)

# Turning it on

def test_phone_on_and_off(m):
    m.p.kill(); m.p.wait(); port = m.env["REDDLE_PHONE_PORT"]; web = lambda: json.load(open(os.path.join(m.tools, "serve.json")))
    assert "cannot connect" in m.cli("phone")
    json.dump({"8444": "http://127.0.0.1:9999"}, open(os.path.join(m.tools, "serve.json"), "w"))  # someone else has this port
    s = json.loads(m.cli("phone", "on", "--json")); eq(s["address"], "https://mac.tail1.ts.net:8445"); eq(s, {"address": s["address"], "on": True, "running": True})
    eq(web()["8445"], f"http://127.0.0.1:{port}{m.key()}")
    log = open(os.path.join(m.tools, "launchctl.log")).read(); assert "bootstrap" in log
    import plistlib; p = plistlib.load(open(os.path.join(m.tools, "app.reddle.phone.plist"), "rb"))
    eq(p["ProgramArguments"][1:], ["serve", "--port", port]); eq(p["EnvironmentVariables"]["REDDLE_HOME"], m.env["REDDLE_HOME"])
    assert "\u2588" in m.cli("phone")
    # Again is the same address, with another secret behind it. The old one opens nothing any more.
    old = m.key(); eq(json.loads(m.cli("phone", "on", "--json"))["address"], "https://mac.tail1.ts.net:8445"); assert m.key() != old; eq(web()["8445"], f"http://127.0.0.1:{port}{m.key()}")
    def status(k): c = http.client.HTTPConnection("127.0.0.1", int(port), timeout=5); c.request("GET", k + "/api/hello", headers={"Host": "mac.tail1.ts.net", "Tailscale-User-Login": OWNER, "Reddle-Phone": "1"}); return c.getresponse().status
    eq((status(old), status(m.key())), (403, 200))
    # Tailscale is gone, so it cannot be told. That is not "off".
    agent = os.path.join(m.tools, "app.reddle.phone.plist")
    m.state(silent=True); r = m.cli("phone", "off", ok=False); eq(r.returncode, 1); assert "still leads to" in r.stderr; assert not os.path.exists(agent)
    m.state(); said = m.cli("phone"); assert "still leads to" in said and "phone off" in said and "phone on" not in said, said; assert "8445" in web()
    m.cli("phone", "off"); eq(web(), {"8444": "http://127.0.0.1:9999"}); assert "still" not in m.cli("phone")

def test_phone_on_leaves_nothing_behind_when_it_fails(m):
    m.p.kill(); m.p.wait(); agent = os.path.join(m.tools, "app.reddle.phone.plist")
    m.state(refuses=True); message = m.cli("phone", "on", ok=False).stderr
    assert "not allowed to serve" in message and "/redacted" in message and m.key()[1:] not in message
    assert not os.path.exists(agent)
    # Something else has the port of the server. Tailscale must not lead there.
    m.state(); other = subprocess.Popen([sys.executable, "-m", "http.server", m.env["REDDLE_PHONE_PORT"], "--bind", "127.0.0.1"], cwd=m.tools, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try: time.sleep(0.7); assert "did not start" in m.cli("phone", "on", ok=False).stderr
    finally: other.kill()
    assert not os.path.exists(agent) and not os.path.exists(os.path.join(m.tools, "serve.json"))
    # Not even when it says that it is Reddle.
    claim = "import http.server as h\nclass R(h.BaseHTTPRequestHandler):\n  server_version = 'Reddle'; sys_version = ''\n  def do_GET(self): self.send_response(403); self.end_headers(); self.wfile.write(b'0' * 64)\n  def log_message(*a): pass\nh.HTTPServer(('127.0.0.1', %s), R).serve_forever()" % m.env["REDDLE_PHONE_PORT"]
    other = subprocess.Popen([sys.executable, "-c", claim])
    try: time.sleep(0.7); assert "did not start" in m.cli("phone", "on", ok=False).stderr
    finally: other.kill()
    assert not os.path.exists(agent) and not os.path.exists(os.path.join(m.tools, "serve.json"))

def test_phone_on_says_what_is_missing(m):
    m.state(backend="Stopped"); assert "Tailscale is off" in m.cli("phone", "on", ok=False).stderr
    m.state(https=False); assert "HTTPS certificates" in m.cli("phone", "on", ok=False).stderr
    m.state(owner="tagged-devices"); assert "belongs to" in m.cli("phone", "on", ok=False).stderr
    assert not os.path.exists(os.path.join(m.tools, "serve.json"))

if __name__ == "__main__":
    words, bad = sys.argv[1:], 0
    for name, t in [(k, v) for k, v in list(globals().items()) if k.startswith("test_") and all(w in k for w in words)]:
        m = Mac(); began = time.time()
        try: t(m); print(f"ok    {name}  {time.time() - began:.1f}s")
        except Exception: bad += 1; print(f"FAIL  {name}"); traceback.print_exc()
        finally: m.close()
    sys.exit(bad > 0)
