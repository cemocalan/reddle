"""End to end tests: the real app and the real command on one data folder.

    python3 e2e/test_app.py            every test, several at once
    python3 e2e/test_app.py undo map   only tests with these words in their name
"""
import json, os, sqlite3, subprocess, sys, time, traceback
from concurrent.futures import ProcessPoolExecutor, as_completed
from drive import App, ROOT

AFTER = os.path.join(ROOT, "demo/shots/08-pay-after.png")
VIDEO = os.path.join(ROOT, "demo/shots/search-open-after.mp4")
COIN = os.path.join(ROOT, "e2e/coin.mp4")  # 3 s, 60 frames a second, with sound
RETURN, ESC, LEFT, RIGHT, DELETE = 36, 53, 123, 124, 51

def notes(a, *more): return json.loads(a.cli("notes", "--json", *more))
def note(a, id): return next(n for n in notes(a) if n["id"] == id)
def eq(a, b): assert a == b, f"{a!r} is not {b!r}"
def close(a, b, by): assert abs(a - b) <= by, f"{a} is not within {by} of {b}"

def goto(a, ref, key=None):
    a.do("open", ref=ref)
    s = a.until(lambda s: (not key or s["screen"] == key) and s["placed"] and s["loaded"], f"screen {ref}", 15)
    time.sleep(0.35)  # let the slide settle
    return a.do("state")

def write(a, text, tool="r", p=(0.1, 0.3), q=(0.6, 0.5), i=-1):
    """Draws a mark, types, and finishes with Return."""
    a.key(tool); a.do("state")
    s = a.click(*a.at(*p, i)) if tool == "p" else a.drag(a.at(*p, i), a.at(*q, i))
    s = a.until(lambda s: s["editing"], "the note editor")
    id = s["editing"]
    a.until(lambda s: s["focus"] == "Field", "focus in the text box")
    a.type(text)
    a.key("\r", code=RETURN)
    a.until(lambda s: not s["editing"], "the editor to close")
    return id

# Marks

def test_every_tool_makes_the_right_mark(a):
    goto(a, "s4")
    for i, (tool, kind) in enumerate([("p", "point"), ("r", "box"), ("o", "ellipse"), ("a", "arrow"), ("d", "pen")]):
        x, y = 0.2, 0.2 + i * 0.15
        id = write(a, f"with {kind}", tool, (x, y), (x + 0.3, y + 0.1))
        n = note(a, id)
        eq(n["body"], f"with {kind}"); eq(n["marks"][0]["type"], kind)
        if kind == "box":
            m = n["marks"][0]
            close(m["x"], x, 0.01); close(m["y"], y, 0.01); close(m["w"], 0.3, 0.01); close(m["h"], 0.1, 0.01)
    eq(a.do("state")["verdicts"]["email-error"], "needs_work")

def test_mark_position_is_right_after_zoom(a):
    goto(a, "s4")
    x, y = a.at(0.5, 0.25)
    a.do("zoom", by=2.5, x=x, y=y); time.sleep(0.3); a.do("state")
    a.key("r"); a.drag(a.at(0.4, 0.2), a.at(0.6, 0.3)); a.type("zoomed")
    a.key("\r", code=RETURN)
    m = notes(a)[0]["marks"][0]
    close(m["x"], 0.4, 0.004); close(m["y"], 0.2, 0.004); close(m["w"], 0.2, 0.006); close(m["h"], 0.1, 0.006)

def test_empty_note_with_a_mark_stays_and_empty_screen_note_goes(a):
    goto(a, "s4")
    a.key("r"); a.drag(a.at(0.1, 0.3), a.at(0.5, 0.5)); a.key("\x1b", code=ESC)
    a.until(lambda s: not s["editing"], "Escape to close the editor")
    eq(len(notes(a)), 1)
    a.key("n"); a.until(lambda s: s["editing"], "a screen note")
    a.key("\x1b", code=ESC); a.until(lambda s: not s["editing"], "Escape to close the editor")
    eq(len(notes(a)), 1)

def test_letters_type_while_editing(a):
    goto(a, "s4")
    a.key("n"); a.until(lambda s: s["focus"] == "Field", "focus in the text box")
    for k in "gmchvprnoad": a.key(k)
    a.key(" ", code=49)
    s = a.do("state")
    eq(s["draft"], "gmchvprnoad "); eq(s["mode"], "screen"); eq(s["screen"], "email-error"); eq(s["marksHidden"], False)
    a.key("\r", "shift", code=RETURN); a.type("two")
    eq(a.do("state")["draft"], "gmchvprnoad \ntwo")

def test_select_moves_and_deletes_a_mark(a):
    goto(a, "s4")
    id = write(a, "move me", "r", (0.2, 0.5), (0.5, 0.6))
    a.key("v"); a.do("state")
    a.drag(a.at(0.35, 0.5), a.at(0.45, 0.6), wait=0.1)
    m = note(a, id)["marks"][0]
    close(m["x"], 0.3, 0.02); close(m["y"], 0.6, 0.02); close(m["w"], 0.3, 0.01)
    a.do("undo"); close(note(a, id)["marks"][0]["x"], 0.2, 0.01)
    a.do("state"); a.click(*a.at(0.35, 0.5)); a.key("\x7f", code=DELETE)
    eq(note(a, id)["marks"], [])

def test_add_a_second_mark_to_a_note(a):
    goto(a, "s4")
    id = write(a, "two places", "r")
    a.do("menu", title="Add mark to note")
    eq(a.do("state")["addingMark"], id)
    a.key("o"); a.drag(a.at(0.2, 0.7), a.at(0.6, 0.8))
    a.key("\r", code=RETURN)
    eq([m["type"] for m in note(a, id)["marks"]], ["box", "ellipse"]); eq(len(notes(a)), 1)

def test_undo_and_redo_a_note(a):
    goto(a, "s4")
    id = write(a, "undo me")
    a.key("z", "cmd"); eq(notes(a), []); eq(a.do("state")["verdicts"]["email-error"], "unreviewed")
    a.key("z", "cmd shift"); eq(note(a, id)["body"], "undo me"); eq(a.do("state")["verdicts"]["email-error"], "needs_work")

def test_hide_marks(a):
    goto(a, "s4"); write(a, "x")
    eq(len(a.do("state")["pins"]), 1); a.key("h"); eq(len(a.do("state")["pins"]), 0); a.key("h"); eq(len(a.do("state")["pins"]), 1)

def test_pin_reopens_its_note(a):
    goto(a, "s4"); id = write(a, "first")
    x, y, w, h = a.do("state")["pins"][0]["rect"]
    a.click(x + w / 2, y + h / 2); s = a.until(lambda s: s["editing"] == id, "the note to open")
    eq(s["draft"], "first"); a.until(lambda s: s["focus"] == "Field", "focus"); a.type(" and more"); a.key("\r", code=RETURN)
    assert "and more" in note(a, id)["body"]

# Moving around

def test_one_by_one_in_order(a):
    seen = [goto(a, "s1")["screen"]]
    for _ in range(12): seen.append(a.key("", code=RIGHT)["screen"])
    order = [s["key"] for s in json.loads(a.cli("show", "v1", "--json"))["screens"] if s["kind"] == "screen"]
    eq(seen, order); eq(a.key("", code=RIGHT)["screen"], order[-1]); eq(a.key("", code=LEFT)["screen"], order[-2])

def test_looks_good_goes_on_and_ends(a):
    goto(a, "s1"); s = a.key("g")
    eq(s["screen"], "email"); eq(s["verdicts"]["welcome"], "good")
    write(a, "fix this"); s = a.key("g")
    eq(s["screen"], "email"); eq(s["status"], "Review remaining notes first"); eq(s["verdicts"]["email"], "needs_work")
    for _ in range(12): a.key("", code=RIGHT)
    s = a.key("g"); eq(s["status"], "End of the list")
    s = a.key("", "shift", code=RIGHT); eq(s["screen"], "email-error")
    for _ in range(10): s = a.key("g")
    eq(s["status"], "Review complete"); eq(s["screen"], "web-home")

def test_double_click_zooms_and_back(a):
    goto(a, "s4"); z = a.do("state")["zoom"]; a.key("v")
    a.click(*a.at(0.5, 0.3), count=2); s = a.until(lambda s: s["zoom"] == "100%", "actual size")
    a.click(660, 400, count=2); a.until(lambda s: s["zoom"] == z, "fit again")

def test_long_page_opens_wide_and_scrolls(a):
    s = goto(a, "s13", "web-home"); y = a.pane()[1]
    assert a.pane()[3] > 840, "a long page should be taller than the window"
    a.do("scroll", dy=-300); time.sleep(0.2); a.do("state"); close(a.pane()[1], y - 300, 3)
    id = write(a, "lower down", "p", (0.5, 0.2)); close(note(a, id)["marks"][0]["y"], 0.2, 0.01)

def test_place_is_kept_after_quitting_while_typing(a):
    goto(a, "s9"); a.key("r"); a.drag(a.at(0.1, 0.3), a.at(0.5, 0.5)); a.until(lambda s: s["focus"] == "Field", "focus"); a.type("half a thought")
    a.quit(); a.launch()
    s = a.until(lambda s: s["placed"], "the window"); eq(s["screen"], "stay"); eq(notes(a)[0]["body"], "half a thought")

def test_typing_is_saved_without_finishing(a):
    goto(a, "s9"); a.key("n"); a.until(lambda s: s["focus"] == "Field", "focus"); a.type("saved as I go"); time.sleep(0.4)
    a.p.kill(); a.p.wait(); eq(notes(a)[0]["body"], "saved as I go")

def test_long_page_keeps_its_place(a):
    goto(a, "s13", "web-home"); a.do("state"); a.key("p"); a.do("scroll", dy=-1500); time.sleep(0.2); a.do("state"); x, y, w, h = a.pane()
    id = write(a, "down here", "p", (0.5, (400 - y) / h)); pin = lambda s: next(p["rect"] for p in s["pins"] if p["note"] == id)
    before = pin(a.do("state"))[1]
    a.do("size", w=1000, h=700); time.sleep(0.3); close(pin(a.do("state"))[1], before, 40)
    a.key("n", "cmd shift"); time.sleep(0.4); close(pin(a.do("state"))[1], before, 40)
    a.do("scroll", dy=3000); time.sleep(0.3); a.do("open", ref=id); time.sleep(0.6); assert 60 < pin(a.do("state"))[1] < 640, "selecting the note again should bring its mark back"

def test_drawing_turns_marks_back_on(a):
    goto(a, "s4"); a.key("h"); eq(a.do("state")["marksHidden"], True); write(a, "x"); s = a.do("state"); eq(s["marksHidden"], False); eq(len(s["pins"]), 1)

def test_writing_moves_to_the_panel_when_there_is_no_room(a):
    a.do("size", w=1000, h=680); goto(a, "s14"); a.key("n", "cmd shift"); time.sleep(0.4); a.do("state")
    a.key("r"); a.drag(a.at(0.2, 0.3), a.at(0.5, 0.5)); s = a.until(lambda s: s["editing"] and s["inPanel"] and s["focus"] == "Field", "a text box in the panel")
    a.type("written in the panel"); a.do("size", w=1700, h=700); s = a.until(lambda s: s["editing"], "still writing"); eq(s["draft"], "written in the panel")
    a.key("\r", code=RETURN); a.until(lambda s: not s["editing"], "the end"); eq(notes(a)[0]["body"], "written in the panel")

def test_video_stays_where_you_left_it(a):
    goto(a, "s7"); a.do("seek", t=1.2); time.sleep(0.2); a.key("", code=RIGHT); time.sleep(0.4); a.key("", code=LEFT); time.sleep(0.4)
    s = a.do("state"); close(s["time"], 1.2, 0.02); close(s["times"][0], 1.2, 0.05); a.key("m"); time.sleep(0.8); a.key("m"); time.sleep(0.8); close(a.do("state")["time"], 1.2, 0.02)

def coin(a):
    a.cli("add", COIN, "-p", "Fernway", "-v", "2.4.0", "--title", "Coin"); id = json.loads(a.cli("sql", "select id from screen where title = 'Coin'"))[0]["id"]
    a.until(lambda s: "coin" in s["verdicts"], "the clip to arrive"); goto(a, f"s{id}", "coin"); return a.until(lambda s: s["audible"], "its sound track")
def on(s, t, y=14): x0, y0, w, _ = s["track"]; return (x0 + w * t / s["duration"], y0 + y)

def test_a_note_about_a_stretch_of_video(a):
    s = coin(a); a.drag(on(s, 1.6), on(s, 1.1), shift=True); s = a.do("state")
    close(s["range"][0], 1.1, 0.02); close(s["range"][1], 1.6, 0.02); close(s["time"], 1.1, 0.02); eq(notes(a), [])
    a.do("seek", t=1.4); id = write(a, "Hitches here"); n = note(a, id); close(n["time"], 1.1, 0.02); close(n["until"], 1.6, 0.02); close(n["markedAt"], 1.4, 0.01)
    s = a.until(lambda s: not s["range"], "the selection to go once the note is done"); assert "\u2013" in s["scopes"][id], s["scopes"]
    for t, there in ((1.2, True), (1.55, True), (1.9, False)): a.do("seek", t=t); time.sleep(0.05); eq(bool(a.do("state")["pins"]), there)
    # Opening it brings the stretch and the frame back. Moving an end changes the note, in one step.
    a.do("open", ref=id); s = a.until(lambda s: s["range"], "its stretch"); close(s["time"], 1.4, 0.01)
    a.drag(on(s, s["range"][1]), on(s, 2.0)); close(note(a, id)["until"], 2.0, 0.02); a.do("undo"); close(note(a, id)["until"], 1.6, 0.02); close(a.do("state")["range"][1], 1.6, 0.02)
    out = a.cli("pickup"); assert "- From 0:01.1" in out and "the frame at 0:01.40: " in out and "Frames through that stretch" in out, out

def test_a_stretch_keeps_the_frame_its_marks_are_on(a):
    s = coin(a); a.do("select", **{"from": 1.1, "to": 1.6}); a.do("seek", t=1.3); id = write(a, "Stuck"); eq(a.do("state")["scopes"][id], "0:01.10\u20130:01.60"); a.do("open", ref=id); s = a.until(lambda s: s["range"], "its stretch")
    a.drag(on(s, 1.1), on(s, 1.5)); s = a.do("state"); eq([s["range"], s["time"]], [[1.3, 1.6], 1.3])
    a.drag(on(s, 1.6), on(s, 0.8)); s = a.do("state"); eq(s["range"][0], 1.3); assert 0.01 < s["range"][1] - 1.3 < 0.02, s["range"]; eq(a.do("state")["scopes"][id], "0:01.30\u20130:01.32")
    one = s["range"]
    for i in range(3): goto(a, "s4"); a.do("open", ref=id); eq(a.do("state")["range"], one); time.sleep(0.4); eq(a.do("state")["range"], one)
    for i in range(2): a.do("undo")
    eq(a.do("state")["range"], [1.1, 1.6])
    for key, t, want in (("[", 1.5, [1.3, 1.6]), ("]", 1.2, None), ("]", 2.0, [1.3, 2.0]), ("[", 1.0, [1.0, 2.0])):
        a.do("seek", t=t); a.key(key); s = a.do("state"); eq(s["range"], want or s["range"]); assert s["range"][0] <= 1.3 <= s["range"][1], s["range"]
    n = note(a, id); eq([n["time"], n["until"], n["markedAt"]], [1.0, 2.0, 1.3]); goto(a, "s4"); a.do("open", ref=id); s = a.until(lambda s: s["pins"], "the mark"); close(s["time"], 1.3, 0.001)

def test_marks_added_later_remember_their_frame(a):
    coin(a); a.do("seek", t=0.4); a.key("n", "shift"); whole = a.until(lambda s: s["editing"], "the editor")["editing"]; a.type("Too slow"); a.key("\r", code=RETURN)
    a.do("select", **{"from": 1.0, "to": 1.2}); a.key("n"); part = a.until(lambda s: s["editing"], "the editor")["editing"]; a.type("Hitch"); a.key("\r", code=RETURN)
    for id, t, y in ((whole, 0.9, 0.5), (part, 1.5, 0.8)):
        a.do("open", ref=id); a.key("\r", code=RETURN); a.do("menu", title="Add mark to note"); a.until(lambda s: s["addingMark"] == id, "the tool"); a.do("seek", t=t); time.sleep(0.2); a.click(*a.at(0.5, y)); a.until(lambda s: s["editing"] == id, "the pin"); n = note(a, id); eq([len(n["marks"]), n["markedAt"]], [1, t]); a.key("\x1b", code=ESC)
    a.do("undo"); n = note(a, part); eq([n["marks"], n["until"], "markedAt" in n], [[], 1.2, False]); a.do("redo"); n = note(a, part); eq(n["markedAt"], 1.5); eq([n["time"], n["until"]], [1.0, 1.5]); a.key("\x1b", code=ESC)
    a.do("select", **{"from": 1.0, "to": 1.2}); a.do("seek", t=1.25); id = write(a, "Just after"); n = note(a, id); eq([n["time"], n["until"], n["markedAt"]], [1.0, 1.25, 1.25])
    for there in (True, False):
        a.do("seek", t=2.4) if there else goto(a, "s4"); a.do("open", ref=whole); close(a.do("state")["time"], 0.9, 0.001); eq(a.do("state")["range"], [])
    out = a.cli("pickup"); assert "the frame at 0:00.90: " in out and "the frame at 0:01.50: " in out and "- From 0:01.00 to 0:01.25" in out, out

def test_letting_go_of_a_stretch(a):
    s = coin(a)
    def pick(): a.do("select", **{"from": 1.0, "to": 2.0}); eq(a.do("state")["range"], [1, 2])
    pick(); a.key("\x1b", code=ESC); eq(a.do("state")["range"], []); pick(); a.click(*on(s, 1.5)); eq(a.do("state")["range"], [1, 2]); a.click(*on(s, 2.6)); s = a.do("state"); eq(s["range"], []); close(s["time"], 2.6, 0.02)
    a.do("seek", t=0.5); a.key("["); eq(a.do("state")["range"], [0.5, 1.5]); a.do("seek", t=1.0); a.key("]"); eq(a.do("state")["range"], [0.5, 1.0])
    a.do("select", **{"from": 2.9999, "to": 3.0}); r = a.do("state")["range"]; assert r[1] - r[0] >= 1 / 61, r
    pick(); a.key("", code=LEFT); a.until(lambda s: s["screen"] != "coin", "the screen before"); eq(a.do("state")["range"], [])

def test_an_end_can_be_grabbed_at_once(a):
    # Both arrive before the timeline has been drawn again with the stretch on it.
    s = coin(a); a.do("select", **{"from": 1.0, "to": 1.6}); a.do("seek", t=1.0); id = write(a, "Hitches here"); s = a.until(lambda s: not s["range"], "the selection to go")
    with open(a.env["REDDLE_DRIVE"], "a") as f: f.write(json.dumps({"id": a.n + 1, "do": "open", "ref": id}) + "\n" + json.dumps({"id": a.n + 2, "do": "drag", "points": [on(s, 1.6), on(s, 2.0)]}) + "\n")
    a.n += 2; a.do("state"); close(note(a, id)["until"], 2.0, 0.02)

def test_a_note_about_the_whole_clip(a):
    coin(a); a.do("seek", t=1.0); a.key("n", "shift"); s = a.until(lambda s: s["editing"], "the editor"); id = s["editing"]; a.type("Too slow"); a.key("\r", code=RETURN); s = a.do("state")
    eq(s["scopes"][id], "Whole clip"); close(s["time"], 1.0, 0.01); assert "time" not in note(a, id); a.key("n"); id = a.until(lambda s: s["editing"], "the editor")["editing"]; a.type("Here"); a.key("\r", code=RETURN); eq(a.do("state")["scopes"][id], "0:01.00")
    out = a.cli("pickup"); assert "- About the whole video, 0:03.00 long" in out and "Frames through the video" in out and "- At 0:01.00 in the video" in out, out

def test_slow_motion_and_loop_stay_in_the_stretch(a):
    coin(a); a.do("select", **{"from": 1.0, "to": 1.3}); a.do("speed", to=0.5); a.key("l"); a.key(" ", code=49); a.until(lambda s: s["playing"] and s["times"][0] > 1.01, "it to play"); seen = []; end = time.time() + 1.6
    while time.time() < end: seen.append(a.do("state")["times"][0]); time.sleep(0.01)
    assert min(seen) >= 0.98 and max(seen) <= 1.32, (min(seen), max(seen)); back = sum(q < p - 0.1 for p, q in zip(seen, seen[1:])); assert 2 <= back <= 3, f"looped {back} times in 1.6 s, half speed takes 0.6 s"
    a.key("l"); s = a.until(lambda s: not s["playing"], "it to stop at the end"); close(s["time"], 1.3, 0.02); a.key(" ", code=49); a.until(lambda s: s["playing"] and 1.01 < s["times"][0] < 1.25, "it to start over")  # the first moment still shows the end, until the jump back lands

def test_frames_and_sound(a):
    s = coin(a); eq(s["heard"], ""); a.do("seek", t=1.0)
    for i in range(6): a.key("."); time.sleep(0.03)
    close(a.do("state")["time"], 1.1, 0.002)
    for i in range(3): a.key(","); time.sleep(0.03)
    s = a.until(lambda s: abs(s["times"][0] - 1.05) < 0.003, "the picture to follow"); x, y, w, h = s["track"]; bar = x + w  # the sound button is the last thing in the bar
    a.click(bar + 48 + 8 + 32 + 44 + 4 + 20, y + 14); s = a.do("state"); eq(s["heard"], s["audible"][0]); a.key("", code=LEFT); a.until(lambda s: s["screen"] != "coin", "the screen before"); eq(a.do("state")["heard"], ""); a.key("", code=RIGHT); a.until(lambda s: s["heard"], "sound to be on again")

# Clearing

def press(a, right, wait=0.6):
    """The button that ends `right` points from the edge of the sheet."""
    time.sleep(0.5); w, h = a.do("state")["sheetSize"]; a.click(w - 24 - right, h - 24 - 16); a.until(lambda s: not s["sheet"], "the sheet to close"); time.sleep(0.1)

def test_clear_one_screen(a):
    goto(a, "s4"); ids = [write(a, "one"), write(a, "two", q=(0.4, 0.6))]; a.cli("note", "s4", "-m", "An agent wrote this"); a.cli("note", "s5", "-m", "x"); goto(a, "s5"); other = write(a, "other screen"); goto(a, "s4")
    a.do("menu", title="Clear notes on this screen…"); a.until(lambda s: s["sheet"], "the question"); time.sleep(0.5); a.key("\r", code=RETURN); a.until(lambda s: not s["sheet"], "Return to cancel"); eq(len(notes(a)), 5)
    a.do("menu", title="Clear notes on this screen…"); a.until(lambda s: s["sheet"], "the question"); time.sleep(0.5); a.key("\x1b", code=ESC); a.until(lambda s: not s["sheet"], "Escape to cancel"); eq(len(notes(a)), 5)
    a.do("menu", title="Clear notes on this screen…"); a.until(lambda s: s["sheet"], "the question"); press(a, 40); left = {n["id"] for n in notes(a)}; assert not left & set(ids) and other in left and len(left) == 3, left
    s = a.do("state"); eq(s["status"], "2 notes cleared"); eq(s["pins"], []); a.do("undo"); eq(len(notes(a)), 5); eq(len(a.do("state")["pins"]), 2); a.do("redo"); eq(len(notes(a)), 3); a.do("undo"); eq(len(notes(a)), 5)

def test_nothing_changes_behind_the_question(a):
    goto(a, "s4"); id = write(a, "one"); a.do("menu", title="Clear notes on this screen…"); a.until(lambda s: s["sheet"], "the question"); time.sleep(0.5)
    for mods in ("cmd", "cmd,shift"): a.key("z", mods, code=6); time.sleep(0.1); eq([n["id"] for n in notes(a)], [id]); eq(a.do("state")["sheet"], True)
    press(a, 40); eq(notes(a), []); a.key("z", "cmd", code=6); eq([n["id"] for n in notes(a)], [id])

def test_clearing_resets_screens_that_only_had_those_notes(a):
    goto(a, "s4"); write(a, "one"); eq(a.do("state")["verdicts"]["email-error"], "needs_work"); a.do("menu", title="Clear notes on this screen…"); a.until(lambda s: s["sheet"], "the question"); press(a, 40)
    eq(a.do("state")["verdicts"]["email-error"], "unreviewed"); a.do("undo"); eq(a.do("state")["verdicts"]["email-error"], "needs_work"); eq(a.do("menu", title="Clear notes on this screen…").get("clearing"), "s4")

def test_clear_the_project(a):
    a.cli("add", AFTER, "-p", "Fernway", "-v", "2.5", "--title", "Pay"); time.sleep(0.8); a.do("open", ref="v2"); a.until(lambda s: s["version"] == "2.5" and s["loaded"], "the other version"); time.sleep(0.4); a.do("state"); write(a, "in 2.5")
    a.do("open", ref="v1"); a.until(lambda s: s["version"] == "2.4.0", "the first version"); goto(a, "s4"); write(a, "in 2.4.0"); count = lambda: json.loads(a.cli("sql", "select count(*) n from note where archived_at is null"))[0]["n"]; eq(count(), 2)
    a.do("menu", title="Clear notes in this project…"); a.until(lambda s: s["sheet"], "the question"); press(a, 40); eq(count(), 1); a.do("undo"); eq(count(), 2)
    a.do("menu", title="Clear notes in this project…"); a.until(lambda s: s["sheet"], "the question"); time.sleep(0.5); a.click(32, 24 + 26 + 12 + 16 + 8 + 9); press(a, 40); eq(count(), 0); eq(a.do("state")["status"], "2 notes cleared"); a.do("undo"); eq(count(), 2)

def test_a_note_that_arrives_meanwhile_is_not_cleared_unseen(a):
    goto(a, "s4"); write(a, "one"); a.do("menu", title="Clear notes on this screen…"); a.until(lambda s: s["sheet"], "the question"); time.sleep(0.5); w, h = a.do("state")["sheetSize"]
    db = sqlite3.connect(f"{a.home}/reddle.sqlite"); db.execute("insert into note (version_id, target, screen_id, body, author, created_at, updated_at, reviewer_at) values (1, 'screen', 4, 'just now', 'reviewer', 1, 1, 1)"); db.commit(); db.close()
    a.click(w - 64, h - 40); time.sleep(0.2); eq(len(notes(a)), 2); eq(a.do("state")["sheet"], True); press(a, 40); eq(notes(a), [])

def test_tooltips_say_what_a_tool_does(a):
    goto(a, "s4"); over = lambda y, id: a.hover(42, y)
    over(445, "ellipse"); time.sleep(0.1); eq(a.do("state")["tip"], "")
    try: s = a.until(lambda s: s["tip"], "a tooltip", 1.5)
    except AssertionError:  # macOS does not always pass a made-up hover on to a window behind others, so tell the tooltips directly
        a.note = "without the hover itself, which macOS kept from this window"; over = lambda y, id: a.do("tip", to=id); over(445, "ellipse"); time.sleep(0.1); eq(a.do("state")["tip"], ""); s = a.until(lambda s: s["tip"], "a tooltip", 2)
    first = s["tip"]; over(480, "arrow"); s = a.until(lambda s: s["tip"] not in ("", first), "the next one at once", 0.3); a.click(42, 480); eq(a.do("state")["tip"], ""); a.hover(600, 300); time.sleep(0.5); eq(a.do("state")["tip"], "")

def test_crowded_pins_share_a_count_and_never_overlap(a):
    goto(a, "s14")
    ids = [json.loads(a.cli("note", "s14", f"note {i}", "--point", f"0.5,{0.5 + i * 0.002}", "--json"))["note"] for i in range(6)]
    s = a.until(lambda s: len(s["pins"]) == 4 and sum(len(p["note"].split(",")) for p in s["pins"]) == 6, "three pins and a count for all six notes"); more = [p["note"] for p in s["pins"] if p["note"][0] == "+"]; eq(len(more[0].split(",")), 3)
    c = [(p["rect"][0] + p["rect"][2] / 2, p["rect"][1] + p["rect"][3] / 2) for p in s["pins"]]
    assert all(max(abs(p[0] - q[0]), abs(p[1] - q[1])) >= 26 for i, p in enumerate(c) for q in c[i + 1:]), c
    a.do("open", ref=ids[5]); s = a.until(lambda s: s["selected"] == ids[5], "the last one"); assert ids[5] in [p["note"] for p in s["pins"]], "the selected note needs its own pin"

# Map

def test_map_only_import_opens_the_map(a):
    a.cli("new", "project", "Flows"); a.cli("new", "version", "1", "-p", "Flows"); a.cli("new", "decision", "Signed in?", "-p", "Flows", "-v", "1")
    a.until(lambda s: s["mode"] == "map" and s["nodes"], "the map")
test_map_only_import_opens_the_map.opts = {"seed": False}

def test_fitted_map_follows_the_window(a):
    goto(a, "s4"); a.key("m"); time.sleep(0.9); a.key("0", "cmd"); time.sleep(0.6); small = a.do("state")["zoom"]; a.do("size", w=1800, h=1100); time.sleep(0.2); big = a.do("state")["zoom"]
    assert int(big[:-1]) > int(small[:-1]), (small, big)

def test_map_notes_on_flow_arrow_step_and_version(a):
    goto(a, "s4"); a.key("m"); time.sleep(0.9); s = a.do("state"); eq(s["mode"], "map")
    a.key("0", "cmd"); time.sleep(0.6)
    def add(at, text):
        a.click(*at); a.until(lambda s: s["editing"] and s["focus"] == "Field", f"an editor for {text}"); a.type(text); a.key("\r", code=RETURN); a.until(lambda s: not s["editing"], "close")
    a.do("zoom", by=2, x=60, y=100); time.sleep(0.4)
    s = a.do("state"); h = s["headings"][0]; add((h[0] + 10, h[1] + 10), "flow")
    s = a.do("state"); w = next(w for w in s["wires"] if 150 < w["at"][0] < 1250 and 100 < w["at"][1] < 800); add((w["at"][0], w["at"][1]), "link")
    a.do("open", ref="s3"); time.sleep(0.7); s = a.do("state"); n = s["nodes"]["s3"]; add((n[0] + n[2] / 2, n[1] + n[3] / 2), "step")
    a.do("menu", title="Add version note"); a.until(lambda s: s["editing"] and s["focus"] == "Field", "a version note"); a.type("version"); a.key("\r", code=RETURN)
    eq({n["body"]: n["target"] for n in notes(a)}, {"flow": "flow", "link": "link", "step": "screen", "version": "version"})

def test_map_draws_on_a_capture_and_opens_it(a):
    goto(a, "s4"); a.key("m"); time.sleep(0.9); a.do("open", ref="f1"); time.sleep(0.6)
    s = a.do("state"); p = next(p for p in s["placed"] if p["screen"] == "s1"); x, y, w, h = p["rect"]
    a.key("r"); a.drag((x + w * .2, y + h * .3), (x + w * .7, y + h * .5)); a.until(lambda s: s["focus"] == "Field", "focus"); a.type("from the map"); a.key("\r", code=RETURN)
    n = notes(a)[0]; eq(n["screenId"], "s1"); close(n["marks"][0]["x"], .2, .02)
    a.key("v"); a.click(x + w / 2, y + h * .7, count=2); s = a.until(lambda s: s["mode"] == "screen", "the screen to open"); eq(s["screen"], "welcome")

def test_map_moves_with_the_mouse(a):
    goto(a, "s4"); a.key("m"); time.sleep(0.9); a.key("v"); b = a.do("state")["nodes"]["s4"]
    a.drag((660, 790), (560, 700)); s = a.do("state"); eq([s["nodes"]["s4"][0] - b[0], s["nodes"]["s4"][1] - b[1]], [-100, -90])

# Fixes

def fix(a, by="Codex"):
    goto(a, "s10"); id = write(a, "Say the amount", "r", (0.06, 0.88), (0.94, 0.95))
    a.cli("claim", id, "--as", by); a.cli("resolve", id, "-m", "Done", "--after", AFTER, "--as", by); a.until(lambda s: s["fixes"] == 1, "the fix to show up"); return id

def test_fix_shows_before_and_after_then_closes(a):
    id = fix(a); a.do("menu", title="Review fixes")
    s = a.until(lambda s: s["filter"] == "Resolved" and len(s["panes"]) == 2, "both captures"); time.sleep(0.5); s = a.do("state")
    l, r = a.pane(0), a.pane(-1); assert l[0] + l[2] <= r[0], "captures overlap"; close(l[2], r[2], 1); eq(l[1], r[1])
    a.key("\r", "cmd", code=RETURN); a.until(lambda s: note(a, id)["status"] == "closed", "the note to close")
    a.key("z", "cmd"); eq(note(a, id)["status"], "resolved")

def test_fix_can_be_sent_back(a):
    id = fix(a); a.do("menu", title="Review fixes"); a.until(lambda s: len(s["panes"]) == 2, "both captures")
    a.do("menu", title="Reopen"); eq(note(a, id)["status"], "open")
    assert id in a.cli("pickup", "--as", "Codex"), "a reopened note should be picked up again"

def test_compare_and_draw_on_the_after_side(a):
    a.cli("after", "s10", AFTER); goto(a, "s10"); a.key("c"); s = a.until(lambda s: s["comparing"], "compare"); time.sleep(0.5); s = a.do("state"); eq(len(s["placed"]), 2)
    id = write(a, "on the new one", "r", (0.1, 0.3), (0.5, 0.4)); eq(note(a, id)["captureId"], s["panes"][1])
    id = write(a, "on the old one", "r", (0.1, 0.3), (0.5, 0.4), i=0); eq(note(a, id)["captureId"], s["panes"][0])
    a.key("c"); time.sleep(0.4); eq(len(a.do("state")["placed"]), 1)

def test_compare_stays_at_the_moment_on_show(a):
    a.cli("after", "s7", VIDEO); goto(a, "s7"); a.until(lambda s: s["times"], "the clip"); time.sleep(0.4)
    for one, two in ((1.2, 2.1), (0.7, 0.3)):
        a.do("seek", t=one); a.key("c"); s = a.until(lambda s: len(s["times"]) == 2, "both clips"); close(s["time"], one, 0.02)
        a.do("seek", t=two); a.key("c"); s = a.until(lambda s: len(s["times"]) == 1, "one clip again"); close(s["time"], two, 0.02)

def test_new_capture_does_not_replace_the_one_being_marked(a):
    goto(a, "s10"); a.key("r"); a.drag(a.at(.1, .3), a.at(.5, .4)); a.until(lambda s: s["focus"] == "Field", "focus"); a.type("writing")
    before = a.do("state")["panes"]; a.cli("after", "s10", AFTER); time.sleep(0.9)
    s = a.do("state"); eq(s["panes"], before); assert s["older"], "should say this is an older capture"; eq(s["draft"], "writing")

def test_two_videos_play_together(a):
    a.cli("after", "s7", os.path.join(ROOT, "demo/shots/search-open-after.mp4")); goto(a, "s7"); a.key("c"); a.until(lambda s: len(s["times"]) == 2, "two players"); time.sleep(0.5)
    a.key(" ", code=49); s = a.until(lambda s: s["playing"] and s["time"] > 0.6, "playback"); close(s["times"][0], s["times"][1], 0.05); close(s["time"], s["times"][0], 0.12)
    a.key(" ", code=49); s = a.do("state"); eq(s["playing"], False)
    a.do("seek", t=0.5); time.sleep(0.3); s = a.do("state"); close(s["times"][0], 0.5, 0.04); close(s["times"][1], 0.5, 0.04)

def test_a_decision_never_lands_on_another_screen(a):
    id = fix(a); a.do("menu", title="Review fixes"); a.until(lambda s: s["fixing"] == id, "the fix")
    a.key("m"); s = a.until(lambda s: s["mode"] == "map", "the map"); eq(s["fixing"], "")
    a.do("open", ref="s5"); s = a.until(lambda s: s["screen"] == "code", "another screen"); eq([s["fixing"], s["filter"], s["selected"]], ["", "All", ""])
    a.key("\r", "cmd", code=RETURN); eq(note(a, id)["status"], "resolved")
    a.key("", code=LEFT); s = a.key("\r", code=RETURN); eq(s["editing"], "")

def test_a_reply_goes_with_the_decision(a):
    id = fix(a); a.do("menu", title="Review fixes"); a.until(lambda s: s["fixing"] == id, "the fix")
    a.do("reply", note=id, text=" Too small now "); a.do("menu", title="Reopen")
    n = note(a, id); eq(n["status"], "open"); eq([(r["author"], r["body"]) for r in n["replies"]][-1], ("reviewer", "Too small now"))

def test_accepting_the_last_fix_keeps_the_new_capture_on_show(a):
    id = fix(a); a.do("menu", title="Review fixes"); s = a.until(lambda s: s["fixing"] == id, "the fix"); new = s["panes"][1]
    a.key("\r", "cmd", code=RETURN); s = a.do("state"); eq(s["panes"], [new]); eq(s["older"], "")

def test_arrows_go_through_the_fixes(a):
    one = fix(a); a.do("state"); two = write(a, "another", "r", (0.1, 0.3), (0.5, 0.4)); a.cli("resolve", two, "-m", "ok"); a.until(lambda s: s["fixes"] == 2, "two fixes")
    a.do("menu", title="Review fixes"); s = a.until(lambda s: s["fixing"], "a fix"); first = s["fixing"]
    eq(first, two)  # it was the selected note
    s = a.key("", code=LEFT); eq(s["fixing"], one); eq(s["filter"], "Resolved"); eq(a.key("", code=RIGHT)["fixing"], two); eq(a.key("", code=RIGHT)["fixing"], two)

def test_slow_videos_do_not_hold_up_screenshots(a):
    for i in range(5):
        p = os.path.join(a.dir, f"v{i}.mp4"); open(p, "wb").write(open(VIDEO, "rb").read() + bytes([i])); a.cli("add", p, "-p", "Fernway", "-v", "2.4.0", "--flow", "Clips", "--title", f"Clip {i}")
    a.key("m"); a.key("0", "cmd"); time.sleep(1); t = time.time(); a.cli("after", "s10", AFTER); a.do("open", ref="s10")
    new = a.cli("sql", "select max(id) from capture").split(":")[1].split()[0]
    a.until(lambda s: s["panes"] == ["c" + new] and s["loaded"], "the new screenshot", 15); assert time.time() - t < 3, f"took {time.time() - t:.1f}s"
test_slow_videos_do_not_hold_up_screenshots.opts = {"env": {"REDDLE_SLOW_VIDEO": "6"}}

def test_a_fix_cannot_be_judged_before_it_shows(a):
    a.cli("note", "s10", "Say the amount", "--box", "0.06,0.88,0.88,0.06"); a.cli("resolve", "n1", "-m", "ok", "--after", AFTER); a.until(lambda s: s["fixes"] == 1, "the fix")
    a.do("menu", title="Review fixes"); s = a.until(lambda s: s["fixing"], "the fix"); eq(s["loaded"], False)
    a.key("\r", "cmd", code=RETURN); a.do("menu", title="Reopen"); eq(note(a, "n1")["status"], "resolved")
    a.key("r"); a.drag(a.at(0.1, 0.3), a.at(0.5, 0.5)); eq(a.do("state")["editing"], "")
    a.until(lambda s: s["loaded"], "both captures", 15); a.key("\r", "cmd", code=RETURN); a.until(lambda s: note(a, "n1")["status"] == "closed", "the note to close")
test_a_fix_cannot_be_judged_before_it_shows.opts = {"env": {"REDDLE_SLOW_IMAGE": "1.5"}}

def test_clicking_a_note_in_the_list_shows_it(a):
    goto(a, "s13"); a.cli("note", "s13", "Near the bottom", "--point", "0.5,0.9"); a.cli("note", "s4", "On the email screen", "--point", "0.5,0.3")
    a.key("n", "cmd shift"); a.until(lambda s: s["notesOpen"], "Notes"); time.sleep(0.5)
    pin = lambda s, id: next((p["rect"] for p in s["pins"] if p["note"] == id), None)
    for x, y in ((1080, 160), (1155, 182)):  # the heading and the text of the first row, the email screen
        a.click(x, y); s = a.until(lambda s: s["screen"] == "email-error" and s["selected"] == "n2" and pin(s, "n2"), "the first note")
        time.sleep(0.4); a.do("open", ref="s13"); a.until(lambda s: s["screen"] == "web-home", "the other screen"); time.sleep(0.4)
    a.click(1155, 254); s = a.until(lambda s: s["selected"] == "n1" and pin(s, "n1"), "the second note"); time.sleep(0.5)
    a.key("", code=115); time.sleep(0.5); eq(pin(a.do("state"), "n1"), None)  # Home scrolls away from it
    a.click(1155, 235); a.until(lambda s: pin(s, "n1") and pin(s, "n1")[1] < 780, "the mark again")

def test_opening_a_note_shows_hidden_marks(a):
    id = fix(a); a.key("h"); eq(a.do("state")["marksHidden"], True); a.do("menu", title="Review fixes"); s = a.until(lambda s: s["fixing"] == id, "the fix"); eq(s["marksHidden"], False)
    a.key("h"); eq(a.do("state")["marksHidden"], True)

# Handoff and agents

def test_undo_while_typing_only_undoes_typing(a):
    goto(a, "s4"); one = write(a, "keep me"); a.key("n"); a.until(lambda s: s["focus"] == "Field" and s["draft"] == "", "an empty box")
    a.type("some words"); a.key("z", "cmd"); eq(a.do("state")["draft"], ""); a.key("z", "cmd"); eq(note(a, one)["body"], "keep me")
    a.key("z", "cmd shift"); eq(a.do("state")["draft"], "some words")

def test_copy_prompt_then_only_changes(a):
    goto(a, "s4"); one = write(a, "first note"); two = write(a, "second note", "p", (0.5, 0.8))
    def copy():
        a.key("e", "cmd shift"); a.until(lambda s: s["sheet"], "the sheet"); time.sleep(0.3); a.key("\r", code=RETURN)
        a.until(lambda s: not s["sheet"], "the sheet to close", 12); return a.do("clipboard")
    p = copy(); path = next(w.strip("`.,") for w in p.split() if w.strip("`.,").endswith("review.md")); md = open(path).read()
    assert "first note" in md and "second note" in md; eq(note(a, one)["status"], "open")
    a.do("open", ref=two); a.until(lambda s: s["selected"] == two, "the note"); x, y, w, h = next(q for q in a.do("state")["pins"] if q["note"] == two)["rect"]
    a.click(x + w / 2, y + h / 2); a.until(lambda s: s["focus"] == "Field", "focus"); a.type(" now different"); a.key("\r", code=RETURN)
    p = copy(); path = next(w.strip("`.,") for w in p.split() if w.strip("`.,").endswith("review.md")); md = open(path).read()
    assert "now different" in md and "first note" not in md, f"only the changed note should go: {notes(a)} {md}"

def test_hand_off_only_the_notes_you_tick(a):
    goto(a, "s4"); one = write(a, "first note"); two = write(a, "second note", "p", (0.5, 0.8))
    a.key("e", "cmd shift"); a.until(lambda s: s["sheet"], "the sheet"); time.sleep(0.4)
    a.click(32, 137, wait=0.3); a.click(44, 176, wait=0.3); a.key("\r", code=RETURN); a.until(lambda s: not s["sheet"], "the sheet to close", 12)
    sent = [n["id"] for n in notes(a) if n.get("handedOffAt")]; eq(sent, [one])
    assert two in a.cli("pickup", "--changed", "--as", "Codex"), "the other note should still count as changed"

def test_agent_changes_show_up_live(a):
    goto(a, "s4"); a.cli("note", "s4", "Is this copy final?", "--as", "Codex"); a.cli("edit", "s4", "title=Email, renamed")
    id = notes(a)[0]["id"]; time.sleep(0.8); a.do("open", ref=id); eq(a.do("state")["selected"], id)
    a.cli("archive", "s4"); s = a.until(lambda s: s["screen"] != "email-error", "the next screen"); eq(s["screen"], "code")
    a.cli("restore", "s4"); a.until(lambda s: "s4" in s["nodes"], "the screen to come back")

def test_draft_survives_an_agent_removing_the_note(a):
    goto(a, "s4"); a.key("n"); s = a.until(lambda s: s["focus"] == "Field", "focus"); a.type("do not lose this"); time.sleep(0.4)
    a.cli("rm", s["editing"], "--yes"); s = a.until(lambda s: s["status"], "a message"); eq(s["status"], "An agent removed this note")

def test_an_open_note_does_not_undo_what_the_phone_wrote(a):
    import http.client, subprocess, uuid
    from test_phone import TOOL
    p = subprocess.Popen([TOOL, "serve", "--local", "--port", "0"], env=a.env, stdout=subprocess.PIPE, text=True); port = int(p.stdout.readline().rsplit(":", 1)[1])
    def phone(id, body, was):
        c = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
        c.request("POST", "/api/changes", json.dumps({"changes": [{"id": "x" + uuid.uuid4().hex, "act": {"text": {"note": id, "body": body, "was": was}}}]}), {"Reddle-Phone": "1"}); eq(c.getresponse().status, 200); c.close()
    def reopen(): x, y, w, h = a.do("state")["pins"][0]["rect"]; a.click(x + w / 2, y + h / 2); a.until(lambda s: s["editing"] == id and s["focus"] == "Field", "the note to open")
    try:
        goto(a, "s4"); id = write(a, "first"); reopen()
        # Nobody typed here, so the box follows and closing it changes nothing.
        phone(id, "from the phone", "first"); a.until(lambda s: s["draft"] == "from the phone", "the new words"); a.key("\r", code=RETURN); eq(note(a, id)["body"], "from the phone")
        # Both wrote. Nothing is lost, and nothing is there twice.
        reopen(); a.type(" and here"); a.until(lambda s: note(a, id)["body"] == "from the phone and here", "it is stored"); phone(id, "again", "from the phone and here"); a.until(lambda s: s["draft"] == "again", "the new words")
        a.type("!"); a.key("\r", code=RETURN); eq(note(a, id)["body"], "again!")
        reopen(); a.type(" A"); phone(id, "Theirs", "again!"); a.type("B"); a.type("C"); a.key("\r", code=RETURN)
        said = note(a, id)["body"]; eq(said.count("again! ABC"), 1); eq(said.count("Theirs"), 1)
    finally: p.kill()

def test_second_project_appears_and_switches(a):
    d = os.path.join(a.dir, "m.json"); json.dump({"project": "Other", "version": "1", "flows": [{"name": "A", "screens": [{"key": "x", "title": "X", "capture": AFTER}]}]}, open(d, "w"))
    goto(a, "s4"); a.cli("import", d); time.sleep(0.8); s = a.do("state"); eq(s["version"], "2.4.0"); eq(s["screen"], "email-error")
    a.do("open", ref="v2"); s = a.until(lambda s: s["screen"] == "x", "the other project"); a.key("o", "cmd"); eq(a.do("state")["popover"], True)

def test_the_branch_shows_next_to_the_version(a):
    eq(a.do("state")["place"], "")  # added from a folder that says nothing
    repo = os.path.join(a.dir, "app"); dark = os.path.join(a.dir, "dark"); os.makedirs(repo)
    git = lambda *c: subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.com", *c], cwd=repo, check=True, capture_output=True)
    git("init", "-q", "-b", "main"); git("commit", "-q", "--allow-empty", "-m", "x"); git("worktree", "add", "-q", "-b", "feature/dark-mode", dark)
    add = lambda at, v, *more: a.cli("add", AFTER, "-p", "Fernway", "-v", v, "--title", "Pay", *more, at=at)
    add(repo, "2.4.0"); a.until(lambda s: s["place"] == "main", "main, once an agent adds from git")
    for v, shows in (("2.5", "dark-mode"), ("2.5 dark-mode", "")):
        add(dark, v); id = json.loads(a.cli("sql", f"select id from version where name = '{v}'"))[0]["id"]
        a.do("open", ref=f"v{id}"); a.until(lambda s: s["version"] == v and s["place"] == shows, f"{v} with {shows or 'nothing'}")

def test_accurate_text_is_read_in_the_background(a):
    goto(a, "s4"); write(a, "x")
    db = sqlite3.connect(f"file:{a.home}/reddle.sqlite?mode=ro", uri=True)
    for _ in range(1200):  # A new build needs up to a minute the first time.
        t = db.execute("SELECT ocr FROM capture WHERE screen_id = 4").fetchone()[0]
        if t: break
        time.sleep(0.1)
    assert t and "email" in t.lower(), t

test_accurate_text_is_read_in_the_background.opts = {"env": {"REDDLE_READ": "1"}}

# Windows and looks

# Managing projects and deleting

def ask(a, ref):
    a.do("ask", ref=ref); a.until(lambda s: s["asked"], "the question"); time.sleep(0.45)
def answer(a, body=36):
    """Clicks the red button. `body` is the height of the text above it, in a list or in a sheet of its own."""
    s = a.do("state")
    if s["managing"]: a.click(24 + 162 + 372 - 40, 276 + (114 + body) / 2 - 16)
    else: press(a, 40)
ROW = lambda i: 112 + 60 * i + 30
def manage(a, tab="projects"): a.do("manage", tab=tab); a.until(lambda s: s["managing"] and s["sheet"] and s["used"], "Manage projects"); time.sleep(0.45)
def left(a): return [s["key"] for s in json.loads(a.cli("tree", "--json"))[0]["screens"]]
def esc(a): a.key("\x1b", code=ESC)

def test_delete_the_screen_on_show(a):
    write_on = goto(a, "s4") and write(a, "goes along")
    a.do("menu", title="Delete screen…"); a.until(lambda s: s["sheet"], "the question"); time.sleep(0.45); eq(a.do("state")["asked"], ["Delete screen “Email, error”?", "1 note", "Delete screen"])
    a.key("\r", code=RETURN); a.until(lambda s: not s["sheet"], "Return to cancel"); assert "email-error" in left(a)
    ask(a, "s4"); answer(a); s = a.until(lambda s: not s["sheet"], "the sheet to close"); eq(s["screen"], "code"); eq(s["status"], "Email, error deleted"); assert "email-error" not in left(a); eq(notes(a), [])
    a.do("undo"); s = a.until(lambda s: s["screen"] == "email-error" and len(s["pins"]) == 1, "the screen to come back"); eq(notes(a)[0]["id"], write_on); eq(s["status"], "Email, error restored")
    a.do("redo"); eq(a.do("state")["screen"], "code"); assert "email-error" not in left(a); a.do("undo"); eq(a.do("state")["screen"], "email-error")

def test_delete_a_flow_from_the_map(a):
    goto(a, "s1"); a.cli("claim", write(a, "busy")); a.key("m"); a.until(lambda s: s["mode"] == "map", "Map"); time.sleep(0.4)
    ask(a, "f1"); eq(a.state["asked"], ["Delete flow “Sign up”?", "4 screens · 1 note", "Delete flow"]); answer(a); s = a.until(lambda s: not s["sheet"], "the sheet to close")
    eq(s["mode"], "map"); eq(len(s["nodes"]), 9); eq(s["screen"], "explore"); a.do("undo"); s = a.do("state"); eq(len(s["nodes"]), 14); eq(s["mode"], "map"); eq(s["screen"], "welcome")

def test_delete_the_version_on_show(a):
    a.cli("new", "version", "2.5.0", "-p", "Fernway", "--from", "v1"); a.cli("import", os.path.join(ROOT, "demo/fernway.json"), "-p", "Other"); goto(a, "s4"); write(a, "older step"); eq(a.do("state")["version"], "2.4.0")
    manage(a); eq(a.state["expanded"], ["p1"]); eq(a.state["cursor"], "v1"); ask(a, "v1"); eq(a.state["asked"][0], "Delete version “2.4.0” from Fernway?"); answer(a)
    s = a.until(lambda s: not s["asked"], "the question to close"); eq([s["managing"], s["version"], s["removed"], s["status"]], [True, "2.5.0", ["v1"], "2.4.0 deleted"])
    a.key("z", "cmd"); s = a.until(lambda s: s["version"] == "2.4.0", "undo in the sheet"); eq(s["screen"], "email-error"); eq(s["removed"], []); a.key("z", "cmd"); eq(len(notes(a)), 1)
    a.key("z", "cmd shift"); s = a.until(lambda s: s["version"] == "2.5.0", "redo"); eq(s["removed"], ["v1"])
    ask(a, "v2"); eq(a.state["asked"][0], "Delete version “2.5.0” from Fernway?"); answer(a, 80); s = a.until(lambda s: not s["asked"], "the last version to go"); eq([s["removed"], s["library"]], [["p1"], [["Other", "2.4.0"]]])

def test_delete_everything_and_find_it_again(a):
    goto(a, "s4"); ask(a, "p1"); eq(a.state["asked"][1], "1 version · 13 screens · No notes"); answer(a); s = a.until(lambda s: not s["sheet"], "the sheet to close"); eq([s["library"], s["screen"], s["removed"]], [[], "", ["p1"]])
    time.sleep(0.4); a.click(660 - 180 + 60, 26 + 420 + 40); s = a.until(lambda s: s["managing"], "Manage projects from the empty window"); eq(s["tab"], "Deleted"); time.sleep(0.6)
    a.click(24 + 696 - 12 - 32 - 40, ROW(0)); s = a.until(lambda s: s["library"], "Put back"); eq([s["library"], s["removed"], s["status"], s["managing"]], [[["Fernway", "2.4.0"]], [], "Fernway restored", True])
    esc(a); a.until(lambda s: not s["sheet"] and s["placed"], "the project")

def test_rename(a):
    a.cli("new", "project", "Taken"); goto(a, "s4"); a.do("rename", ref="p1"); a.until(lambda s: s["naming"] and s["focus"] == "_SystemTextFieldFieldEditor", "the name field"); time.sleep(0.5)
    for text, why in (("taken", "That name is already in use"), (" ", "Enter a name")):
        a.key("a", "cmd"); a.type(text); a.key("\r", code=RETURN); eq(a.until(lambda s: s["naming"] and s["naming"][2], "why not")["naming"], ["p1", text, why])
    esc(a); s = a.do("state"); eq([s["naming"], s["managing"], s["library"][-1][0]], [[], True, "Fernway"])
    a.do("rename", ref="p1"); time.sleep(0.3); a.key("a", "cmd"); a.type("Alpine"); a.key("\r", code=RETURN); a.until(lambda s: ["Alpine", "2.4.0"] in s["library"] and not s["naming"], "the new name")
    a.do("rename", ref="v1"); time.sleep(0.3); eq(a.state["expanded"], ["p1"]); a.key("a", "cmd"); a.type("Launch"); a.click(300, ROW(2)); s = a.until(lambda s: ["Alpine", "Launch"] in s["library"], "leaving the field to keep the name"); eq(s["version"], "Launch")
    time.sleep(0.2); a.do("undo"); a.do("undo"); eq(a.do("state")["version"], "2.4.0"); assert ["Fernway", "2.4.0"] in a.state["library"]; assert "Fernway" in a.cli("status")

def test_put_back_beside_new_work(a):
    a.cli("rm", "p1", "--yes"); a.cli("add", AFTER, "-p", "Fernway", "-v", "2.4.0", "--title", "Fresh"); a.until(lambda s: s["screen"] == "fresh", "the new project")
    manage(a, "deleted"); a.click(24 + 696 - 12 - 32 - 40, ROW(0)); s = a.until(lambda s: s["naming"], "a name to restore under"); eq(s["naming"][:2], ["p1", "Fernway (restored)"]); a.until(lambda s: s["focus"] == "_SystemTextFieldFieldEditor", "the field"); time.sleep(0.4)
    a.key("\r", code=RETURN); s = a.until(lambda s: not s["removed"], "the old project"); eq(sorted(s["library"]), [["Fernway", "2.4.0"], ["Fernway (restored)", "2.4.0"]]); eq(s["screen"], "fresh")

def test_delete_for_good(a):
    media = os.path.join(a.home, "media"); files = lambda: sum(len(f) for _, _, f in os.walk(media))
    goto(a, "s4"); id = write(a, "Hush hush"); a.cli("pickup", id); a.cli("backup"); had = files(); ask(a, "s4"); answer(a); a.until(lambda s: not s["sheet"], "the sheet to close")
    a.cli("archive", "s13"); manage(a, "deleted"); eq(sorted(a.do("state")["removed"]), ["s13", "s4"]); a.do("good", refs=["s4"]); a.until(lambda s: s["asked"], "the question"); time.sleep(0.4); eq(a.state["asked"], ["Delete screen “Email, error” for good?", "1 note", "Delete for good"])
    a.key("\r", code=RETURN); a.until(lambda s: not s["asked"], "Return to cancel"); eq(files(), had); a.do("good", refs=["s4"]); time.sleep(0.4); answer(a); s = a.until(lambda s: not s["asked"] and not s["erasing"], "it to go"); eq(s["removed"], ["s13"]); eq(files(), had - 1); assert s["status"].endswith("freed"), s["status"]
    eq([p for p, _, fs in os.walk(a.home) for f in fs if b"Hush hush" in open(os.path.join(p, f), "rb").read()], [])
    a.do("undo"); eq(a.do("state")["removed"], ["s13"])  # nothing left to put back
    a.click(24 + 696 - 56 - 8 - 70, 24 + 32 + 16 + 32 + 8 + 360 + 16 + 20); a.until(lambda s: s["asked"], "Delete all"); time.sleep(0.4); answer(a); s = a.until(lambda s: not s["removed"], "the rest to go"); eq(files(), had - 2); esc(a); a.until(lambda s: not s["sheet"], "the sheet to close"); eq(a.do("state")["mode"], "screen")

def test_for_good_names_everything_that_goes(a):
    a.cli("import", os.path.join(ROOT, "demo/fernway.json"), "-v", "2.5.0"); a.cli("archive", "v1")
    r = a.cli("rm", "v2", "--forever", "--yes", ok=False); assert r.returncode and "last version in p1" in r.stderr, r.stderr; a.cli("rm", "p1", "--yes")
    r = a.cli("rm", "p1", "--forever", ok=False); assert r.returncode and "2 versions, 26 screens. That includes 1 item deleted or archived earlier" in r.stderr, r.stderr
    r = a.cli("rm", "s14", "--forever", "--yes", ok=False); assert r.returncode and "part of p1" in r.stderr, r.stderr
    a.until(lambda s: s["removed"] == ["p1"], "nothing more to go"); manage(a, "deleted"); a.do("good", refs=["p1"]); s = a.until(lambda s: s["asked"], "the question"); eq([s["asked"][1], s["earlier"]], ["2 versions · 26 screens · No notes", 1])

def test_same_names_stay_apart_when_deleting(a):
    a.cli("import", os.path.join(ROOT, "demo/fernway.json"), "-p", "Other", "-v", "7"); a.cli("rm", "s4", "s18", "--yes"); manage(a, "deleted")
    def where(ref):
        a.do("good", refs=[ref]); s = a.until(lambda s: s["asked"], "the question"); assert s["asked"][0] in ("Delete screen “Email, error” for good?", f"Delete screen {ref} “Email, error” for good?"), s["asked"]; time.sleep(0.3); a.key("\x1b", code=ESC); a.until(lambda s: not s["asked"], "Escape"); return s["where"]
    eq([where("s4"), where("s18")], ["Fernway / 2.4.0", "Other / 7"]); a.cli("import", os.path.join(ROOT, "demo/fernway.json")); a.cli("rm", "s29", "--yes"); a.until(lambda s: "s29" in s["removed"], "its twin")
    assert where("s29").startswith("Fernway / 2.4.0 · Deleted "), a.state["where"]; eq(where("s18"), "Other / 7")
    # Gone in the same minute, so only the id is left to tell them apart.
    db = sqlite3.connect(f"{a.home}/reddle.sqlite"); db.execute("update screen set archived_at = (select deleted_at from screen where id = 4), deleted_at = (select deleted_at from screen where id = 4) where id = 29"); db.commit(); db.close(); time.sleep(0.6)
    for ref in ("s4", "s29"):
        a.do("good", refs=[ref]); s = a.until(lambda s: s["asked"], "the question"); eq(s["asked"][0], f"Delete screen {ref} “Email, error” for good?"); time.sleep(0.3); a.key("\x1b", code=ESC); a.until(lambda s: not s["asked"], "Escape")
    said = [r[1] for r in a.ax()]; assert sum("Screen s29 · Fernway / 2.4.0" in w for w in said) and sum(w.startswith("Put back Email, error, screen s4, Fernway / 2.4.0") for w in said) == 1, said

def test_voiceover_hears_one_list_at_a_time(a):
    a.cli("rm", "s4", "--yes"); a.cli("archive", "s13"); manage(a)
    def words():
        t = a.ax(); at = next(i for i, r in enumerate(t) if r[0] == "AXSheet"); return t[at + 1:]
    t = words(); eq(sum(r[0] == "AXScrollArea" for r in t), 1); assert not any("Put back" in r[1] for r in t), t; eq([r for r in t if r[0] == "AXButton" and not r[1]], [])
    manage(a, "deleted"); t = words(); eq(sum(r[0] == "AXScrollArea" for r in t), 1); eq(sorted(r[1] for r in t if "Put back" in r[1]), ["Put back Email, error", "Put back Home page"]); eq([r for r in t if r[0] == "AXButton" and not r[1]], [])
    a.do("good", refs=["s4"]); a.until(lambda s: s["asked"], "the question"); time.sleep(0.3); t = words(); eq([r[1] for r in t if r[0] == "AXButton"], ["Cancel", "Delete for good"]); eq(sum(r[0] == "AXScrollArea" for r in t), 0)
    eq([r[2] for r in a.ax() if r[1] == "Looks good"], [""])

def test_what_changed_meanwhile_is_asked_again(a):
    goto(a, "s4"); ask(a, "s4"); a.cli("note", "s4", "-m", "new one"); time.sleep(0.7); w, h = a.state["sheetSize"]; a.click(w - 64, h - 40); s = a.until(lambda s: s["asked"] and s["asked"][1] == "1 note", "the new count"); assert "email-error" in left(a); time.sleep(0.2); answer(a); a.until(lambda s: not s["sheet"], "the sheet to close"); assert "email-error" not in left(a)

def test_manage_with_the_keyboard(a):
    a.cli("import", os.path.join(ROOT, "demo/fernway.json"), "-p", "Other", "-v", "7"); goto(a, "s4"); a.do("menu", title="Manage projects…"); a.until(lambda s: s["managing"] and s["sheet"], "Manage projects"); time.sleep(0.5)
    a.key("\uf700"); eq(a.do("state")["cursor"], "p1"); a.key("\uf702"); eq(a.do("state")["expanded"], []); a.key("\uf700"); eq(a.do("state")["cursor"], "p2"); a.key("\uf703"); eq(a.do("state")["expanded"], ["p2"])
    a.key("\uf701"); eq(a.do("state")["cursor"], "v2"); a.key("\r", code=RETURN); s = a.until(lambda s: not s["sheet"], "Return to open it"); eq(s["version"], "7")
    manage(a); a.type("2.4"); time.sleep(0.2); a.click(300, ROW(1), 2); s = a.until(lambda s: not s["sheet"], "a double-click to open it"); eq(s["version"], "2.4.0")

def test_agents_hear_that_something_was_deleted(a):
    goto(a, "s4"); id = write(a, "never mind"); ask(a, "f1"); answer(a); a.until(lambda s: not s["sheet"], "the sheet to close")
    for c in (["resolve", id, "-m", "done"], ["after", "s4", AFTER], ["pickup", id]):
        r = a.cli(*c, ok=False); assert r.returncode and "deleted" in r.stderr, r.stderr
    a.do("open", ref="s4"); a.do("state"); assert "was deleted" in a.state["status"], a.state["status"]
    a.cli("restore", "f1"); a.until(lambda s: len(s["verdicts"]) == 14, "the flow")

def test_sheets_and_popovers_open_and_close(a):
    goto(a, "s4"); a.key("?", "shift"); a.until(lambda s: s["sheet"], "help"); time.sleep(0.3); a.key("\r", code=RETURN); a.until(lambda s: not s["sheet"], "help to close")
    a.key("j", "cmd"); eq(a.do("state")["popover"], True)

def test_escape_closes_help(a):
    goto(a, "s4"); a.key("?", "shift"); a.until(lambda s: s["sheet"], "help"); time.sleep(0.3); a.key("\x1b", code=ESC); a.until(lambda s: not s["sheet"], "help to close")

def test_window_buttons_stay_put_when_the_look_changes(a):
    y = a.do("state")["lights"]; a.do("look", to="dark"); time.sleep(0.3); eq(a.do("state")["lights"], y); eq(y, 26)

def test_title_bar_clicks(a):
    goto(a, "s4"); a.click(710, 26); a.until(lambda s: s["mode"] == "map", "Map"); a.click(620, 26); a.until(lambda s: s["mode"] == "screen", "Screen")
    a.click(1155, 26); a.until(lambda s: s["notesOpen"], "Notes"); a.click(1155, 26); a.until(lambda s: not s["notesOpen"], "Notes to close")
    write(a, "something to send"); a.click(1260, 26); a.until(lambda s: s["sheet"], "the handoff sheet"); time.sleep(0.3); a.key("\x1b", code=ESC); a.until(lambda s: not s["sheet"], "the sheet to close")

def test_connect_iphone(a):
    """The sheet does what `reddle phone` does. Stand-ins take the place of Tailscale and launchctl."""
    from test_phone import free_port, stand_ins
    tools = os.path.join(a.dir, "tools"); state = stand_ins(tools); a.env.update(REDDLE_TOOLS=tools, REDDLE_PHONE_PORT=str(free_port())); a.quit(); a.launch()
    phone = lambda: json.loads(a.cli("phone", "--json"))
    def open_(): a.do("menu", title="Connect iPhone…"); a.until(lambda s: s["sheet"], "the sheet"); time.sleep(1.2); return a.do("state")["sheetSize"][1]
    def shut(): a.key("\x1b", code=ESC); a.until(lambda s: not s["sheet"], "the sheet to close")
    state(https=False); h = open_(); a.key("\r", code=RETURN); a.until(lambda s: s["sheetSize"][1] > h, "the reason why not"); eq(phone()["on"], False)
    said = [w for _, w, *_ in a.ax()]; assert any(w.startswith("Turn on HTTPS certificates in Tailscale") for w in said), said; shut()
    state(); eq(open_(), h); a.key("\r", code=RETURN); a.until(lambda s: s["sheetSize"][1] > h + 100, "the code to scan", 15); eq(phone()["address"], "https://mac.tail1.ts.net:8444")
    a.key("\r", code=RETURN); a.until(lambda s: not s["sheet"], "Return to close it"); assert open_() > h + 100; shut()
    # Tailscale is gone while it is turned off here. The way on is to turn off again, never on.
    leads = lambda: json.load(open(os.path.join(tools, "serve.json")))
    size = open_(); state(silent=True); a.click(45, size - 38); a.until(lambda s: s["sheetSize"][1] < size - 100, "off, with what is left to do", 15); state(); assert leads(); a.key("\r", code=RETURN); a.until(lambda s: s["sheetSize"][1] == h, "off for good", 15); eq((leads(), phone()["on"]), ({}, False)); shut()
    # The same when the window only finds out later.
    a.cli("phone", "on"); state(silent=True); a.cli("phone", "off", ok=False); state(); assert phone()["stray"] and leads(); open_(); a.key("\r", code=RETURN); a.until(lambda s: s["sheetSize"][1] == h, "off for good", 15); eq((leads(), phone()["on"]), ({}, False)); shut()
    a.cli("phone", "off"); eq(open_(), h); shut()  # this also stops the server

def test_first_launch_waits_for_an_agent(a):
    eq(a.do("state")["screen"], ""); a.key("m"); a.key("g"); a.key("n"); a.key("", code=RIGHT); eq(a.do("state")["mode"], "screen")
    a.cli("import", os.path.join(ROOT, "demo/fernway.json")); s = a.until(lambda s: s["placed"], "the first project"); eq(s["screen"], "welcome")
test_first_launch_waits_for_an_agent.opts = {"seed": False}

def run(name):
    f, t = globals()[name], time.time()
    a = None
    try:
        a = App(**getattr(f, "opts", {}))
        f(a)
        log = open(os.path.join(a.dir, "log")).read()
        bad = [l for l in log.splitlines() if any(w in l for w in ("AttributeGraph", "Fatal", "error:", "constraint", "exception"))]
        return name + (f" ({a.note})" if hasattr(a, "note") else ""), time.time() - t, "\n".join(bad[:5]) and "app log: " + "\n".join(bad[:5])
    except Exception: return name, time.time() - t, traceback.format_exc(limit=-3)
    finally:
        if a: a.close()

if __name__ == "__main__":
    want = sys.argv[1:]
    names = [n for n in globals() if n.startswith("test_") and (not want or any(w in n for w in want))]
    names.sort(key=lambda n: "accurate" not in n)  # the slowest first, so the rest run beside it
    t, failed = time.time(), 0
    with ProcessPoolExecutor(int(os.environ.get("JOBS", 5))) as pool:
        for f in as_completed([pool.submit(run, n) for n in names]):
            name, took, err = f.result(); failed += bool(err)
            print(f"{'FAIL' if err else 'ok  '} {name[5:].replace('_', ' ')}  {took:.1f}s" + (f"\n{err}" if err else ""), flush=True)
    print(f"{len(names) - failed} of {len(names)} passed in {time.time() - t:.0f}s")
    sys.exit(bool(failed))
