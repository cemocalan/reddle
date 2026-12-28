"""Drives a debug build of Reddle in its own data folder. The window stays behind and never takes focus."""
import json, os, shutil, subprocess, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, ".build/debug")

class App:
    def __init__(self, size="1320x840", look="light", home=None, seed=True, env=None):
        self.dir = tempfile.mkdtemp(prefix="reddle-e2e-")
        self.home = home or os.path.join(self.dir, "home")
        self.env = {**os.environ, "REDDLE_HOME": self.home, "REDDLE_DRIVE": os.path.join(self.dir, "drive"), "REDDLE_SIZE": size, "REDDLE_LOOK": look, **(env or {})}
        for k in ("CLAUDECODE",): self.env.pop(k, None)
        open(self.env["REDDLE_DRIVE"], "w").close()
        if seed: self.cli("import", os.path.join(ROOT, "demo/fernway.json"))
        self.n = 0
        self.launch()

    def launch(self):
        open(self.env["REDDLE_DRIVE"], "w").close()
        out = self.env["REDDLE_DRIVE"] + ".out"
        if os.path.exists(out): os.remove(out)
        self.log = open(os.path.join(self.dir, "log"), "a")
        self.p = subprocess.Popen([os.path.join(BIN, "ReddleApp")], env=self.env, stdout=self.log, stderr=self.log)
        for _ in range(500):
            if os.path.exists(out): break
            time.sleep(0.02)
        self.state = self.do("state")

    def cli(self, *a, ok=True, at=None):
        r = subprocess.run([os.path.join(BIN, "reddle"), *a], cwd=at or self.dir, env=self.env, capture_output=True, text=True, timeout=60)
        if ok and r.returncode: raise AssertionError(f"reddle {' '.join(a)}: {r.stderr}")
        return r.stdout if ok else r

    def do(self, what, wait=0.0, **kw):
        self.n += 1
        with open(self.env["REDDLE_DRIVE"], "a") as f: f.write(json.dumps({"id": self.n, "do": what, **kw}) + "\n")
        for _ in range(1000):
            with open(self.env["REDDLE_DRIVE"] + ".out") as f:
                for line in f:
                    if line.endswith("\n") and (d := json.loads(line))["id"] == self.n:
                        if isinstance(d["result"], dict): self.state = d["result"]
                        if wait: time.sleep(wait)
                        return d["result"]
            if self.p.poll() is not None: raise AssertionError("the app quit: " + open(os.path.join(self.dir, "log")).read()[-3000:])
            time.sleep(0.01)
        raise AssertionError(f"no answer to {what}")

    def until(self, check, what="condition", timeout=6):
        end = time.time() + timeout
        while time.time() < end:
            s = self.do("state")
            if check(s): return s
            time.sleep(0.03)
        raise AssertionError(f"timed out waiting for {what}: {json.dumps(self.state)[:900]}")

    def key(self, k, mods="", code=0, wait=0.0): return self.do("key", key=k, mods=mods, code=code, wait=wait)
    def click(self, x, y, count=1, wait=0.0): return self.do("click", x=x, y=y, count=count, wait=wait)
    def drag(self, *pts, wait=0.0, **kw): return self.do("drag", points=pts, wait=wait, **kw)
    def hover(self, x, y, wait=0.0): return self.do("hover", x=x, y=y, wait=wait)
    def type(self, t): return self.do("type", text=t)
    def pane(self, i=-1):
        """Rect of a capture on show, right-most by default."""
        ps = sorted([p for p in self.state["placed"]], key=lambda p: p["rect"][0])
        return ps[i]["rect"]
    def at(self, fx, fy, i=-1):
        x, y, w, h = self.pane(i)
        return x + w * fx, y + h * fy
    def shot(self, path):
        s = self.do("state")
        subprocess.run(["screencapture", "-x", "-o", f"-l{s['main']}", path], check=True)
        return path
    def ax(self):
        """What VoiceOver walks through: [role, words, "selected" or "", depth] for every element."""
        f = os.path.join(self.dir, f"ax{self.n}.json"); self.do("ax", to=f)
        for _ in range(500):
            if os.path.exists(f): return json.load(open(f))
            time.sleep(0.02)
        raise AssertionError("no accessibility tree")
    def quit(self):
        """Quits the way the menu does, and waits."""
        with open(self.env["REDDLE_DRIVE"], "a") as f: f.write(json.dumps({"id": -1, "do": "quit"}) + "\n")
        self.p.wait(10)
    def close(self):
        if self.p.poll() is None:
            self.p.terminate()
            try: self.p.wait(5)
            except subprocess.TimeoutExpired: self.p.kill()
        shutil.rmtree(self.dir, ignore_errors=True)
    def __enter__(self): return self
    def __exit__(self, *a): self.close()
