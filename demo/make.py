#!/usr/bin/env python3
"""Draws the sample project (a made-up travel app) with headless Chrome and ffmpeg. Output goes to demo/shots."""
import os, subprocess, tempfile
from concurrent.futures import ThreadPoolExecutor
here = os.path.dirname(os.path.abspath(__file__))
out = os.path.join(here, "shots")
os.makedirs(out, exist_ok=True)
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

BASE = """<!doctype html><meta charset=utf-8><style>
*{box-sizing:border-box;margin:0}body{font:16px/1.45 -apple-system,system-ui;color:#14201b;background:#fff;-webkit-font-smoothing:antialiased}
.ph{width:393px;height:852px;position:relative;overflow:hidden;background:#fff}
.sb{height:54px;display:flex;justify-content:space-between;align-items:center;padding:12px 28px 0;font-weight:600;font-size:15px}
.p{padding:0 24px}h1{font-size:30px;line-height:1.15;letter-spacing:-.5px;margin:18px 0 8px}p{color:#56645d}
.btn{position:absolute;left:24px;right:24px;bottom:44px;height:54px;border-radius:14px;background:#0f7a55;color:#fff;font-weight:600;display:grid;place-items:center;font-size:17px}
.f{height:54px;border:1.5px solid #ccd5d0;border-radius:12px;padding:0 16px;display:flex;align-items:center;margin-top:20px;font-size:17px}
.home{position:absolute;bottom:9px;left:127px;width:139px;height:5px;border-radius:3px;background:#14201b}
.card{border-radius:16px;overflow:hidden;border:1px solid #e3e8e5;margin-top:14px}.im{height:150px}
.row{display:flex;justify-content:space-between;align-items:center}.s{font-size:13px;color:#77847d}
.tab{position:absolute;bottom:0;left:0;right:0;height:84px;border-top:1px solid #e3e8e5;display:flex;justify-content:space-around;padding-top:12px;font-size:11px;color:#77847d;background:#fff}
</style>"""
def sky(a, b, c): return f"background:radial-gradient(60px 60px at 78% 30%,#fff6 99%,#0000),linear-gradient(175deg,{a} 0 45%,{b} 45% 62%,{c} 62%)"
SB = '<div class=sb><span>9:41</span><span>5G 100%</span></div>'
def phone(body, dark=False):
    st = 'style="background:#0e1512;color:#eef3f0"' if dark else ''
    return BASE + f'<div class=ph {st}>{SB}{body}<div class=home {"style=background:#eef3f0" if dark else ""}></div></div>'
def stay(n, pr, a, b, c, h=150): return f'<div class=card><div class=im style="height:{h}px;{sky(a,b,c)}"></div><div style="padding:12px 14px" class=row><div><b>{n}</b><div class=s>4.8, 212 reviews</div></div><b>{pr}</b></div></div>'
S1, S2, S3 = ("#f3b98b", "#c9735a", "#5b4a5e"), ("#9fd0e6", "#4f93a8", "#2c5f58"), ("#c7d7f0", "#7f9cc9", "#e8e2d4")
TAB = '<div class=tab><b style="color:#0f7a55">Explore</b><span>Saved</span><span>Trips</span><span>Inbox</span></div>'

P = {
 "01-welcome": phone(f'<div style="position:absolute;inset:0;{sky(*S1)}"></div><div style="position:absolute;left:0;right:0;bottom:0;background:#fff;border-radius:28px 28px 0 0;padding:8px 24px 150px"><h1>Stay somewhere with a story</h1><p>Small places, picked by people who slept there.</p></div><div class=btn>Get started</div>'),
 "02-email": phone('<div class=p><h1>What is your email?</h1><p>We use it to send your booking.</p><div class=f style="color:#9aa69f">name@example.com</div></div><div class=btn style="background:#b9c7c0">Continue</div>'),
 "03-email-error": phone('<div class=p><h1>What is your email?</h1><p>We use it to send your booking.</p><div class=f style="border-color:#d9a08f">maya@fernway</div><p style="color:#d9a08f;font-size:12px;margin-top:22px">Invalid input. Error 422.</p></div><div class=btn>Continue</div>'),
 "04-code": phone('<div class=p><h1>Enter the code</h1><p>Sent to maya@example.com</p><div class=row style="margin-top:22px;gap:8px">' + "".join(f'<div class=f style="flex:1;justify-content:center;margin:0;font-size:24px;padding:0">{d}</div>' for d in ["4","1","9","","",""]) + '</div><p class=s style="margin-top:16px">Send again in 0:24</p></div><div class=btn style="background:#b9c7c0">Verify</div>'),
 "05-explore": phone(f'<div class=p><h1>Explore</h1><div class=f style="margin-top:10px;color:#77847d">Where to?</div>{stay("Lighthouse at Skagen","$184",*S1)}{stay("Pine cabin, Lofoten","$142",*S2)}{stay("Old mill, Provence","$210",*S3)}</div>{TAB}'),
 "06-explore-empty": phone(f'<div class=p><h1>Explore</h1><div class=f style="margin-top:10px">Atlantis</div><div style="text-align:center;margin-top:150px"><b style="font-size:19px">No stays in Atlantis</b><p>Try a nearby city or a wider map area.</p></div></div>{TAB}'),
 "07-stay": phone(f'<div style="position:absolute;top:0;left:0;right:0;height:340px;{sky(*S2)}"></div><div class=p style="padding-top:290px"><h1>Pine cabin, Lofoten</h1><p>Two rooms, a wood stove and a rowing boat. The nearest shop is 4 km away.</p><div class=row style="margin-top:20px"><div><b>12 to 15 May</b><div class=s>3 nights, 2 guests</div></div><u>Change</u></div><div class=row style="margin-top:16px"><b>Hosted by Ingrid</b><span class=s>Replies in an hour</span></div></div><div class=btn>Reserve for $426</div>'),
 "08-pay": phone('<div class=p><h1>Confirm and pay</h1><div class=card style="padding:14px"><div class=row><span>3 nights</span><span>$426</span></div><div class=row style="margin-top:8px"><span>Cleaning</span><span>$40</span></div><div class=row style="margin-top:8px"><span>Service fee</span><span>$38</span></div><div class=row style="margin-top:12px;font-weight:700"><span>Total</span><span>$504</span></div></div><div class=f>Visa ending 4242</div><p class=s style="margin-top:14px">Free cancellation until 5 May.</p></div><div class=btn>Pay</div>'),
 "08-pay-after": phone('<div class=p><h1>Confirm and pay</h1><div class=card style="padding:14px"><div class=row><span>3 nights</span><span>$426</span></div><div class=row style="margin-top:8px"><span>Cleaning</span><span>$40</span></div><div class=row style="margin-top:8px"><span>Service fee</span><span>$38</span></div><div class=row style="margin-top:12px;font-weight:700"><span>Total</span><span>$504</span></div></div><div class=f>Visa ending 4242<span style="margin-left:auto;color:#0f7a55">Change</span></div><p class=s style="margin-top:14px">Free cancellation until 5 May.</p></div><div class=btn>Pay $504</div>'),
 "09-declined": phone('<div class=p><h1>Confirm and pay</h1><div style="background:#fdecea;color:#8c1d18;border-radius:12px;padding:14px;margin-top:14px"><b>Your bank said no</b><br>Try another card, or call your bank. You have not been charged.</div><div class=f style="border-color:#c5362c">Visa ending 4242</div></div><div class=btn>Try again</div>'),
 "10-booked": phone(f'<div class=p style="text-align:center;padding-top:150px"><div style="width:84px;height:84px;border-radius:50%;background:#123c2c;color:#4fd3a0;display:grid;place-items:center;margin:auto;font-size:40px">✓</div><h1>You are going to Lofoten</h1><p style="color:#9fb0a8">Ingrid will send the door code on 11 May.</p></div><div class=btn>See the trip</div>', dark=True),
}
DASH = BASE + '<style>td,th{padding:14px 10px;text-align:left;border-bottom:1px solid #e3e8e5}</style><div style="width:1440px;height:900px;display:flex"><div style="width:220px;background:#f4f7f5;padding:26px 20px;line-height:2.5"><b>Fernway hosts</b><div style="margin-top:14px;font-weight:600;color:#0f7a55">Today</div><div>Calendar</div><div>Stays</div><div>Payouts</div><div>Messages</div></div><div style="flex:1;padding:34px 44px"><h1 style="margin-top:0">Today</h1><div style="display:flex;gap:18px;margin:18px 0 26px">' + "".join(f'<div class=card style="flex:1;padding:18px;margin:0"><div class=s>{a}</div><b style="font-size:28px">{b}</b></div>' for a, b in [("Arriving","3"),("Staying","11"),("Leaving","2"),("Payout Friday","$2,184")]) + '</div><table style="width:100%;border-collapse:collapse"><tr class=s><th>Guest<th>Stay<th>Nights<th>Status<th>Total</tr>' + "".join(f'<tr><td><b>{g}</b><td>{s}<td>{n}<td>{t}<td>{p}</tr>' for g, s, n, t, p in [("Maya Okafor","Pine cabin","3","Arriving 16:00","$426"),("Tom Lind","Boathouse","2","Checked in","$310"),("Ana Ruiz","Pine cabin","5","Leaving 11:00","$710"),("Kei Tanaka","Attic room","1","Needs a reply","$95"),("Priya Nair","Boathouse","4","Confirmed","$620")]) + '</table></div></div>'
LONG = BASE + f'<div style="width:1280px"><div class=row style="padding:22px 60px"><b style="font-size:20px">Fernway</b><span>Stays &nbsp; Hosts &nbsp; Journal &nbsp; <b>Log in</b></span></div><div style="height:560px;{sky(*S1)};color:#fff;padding:180px 60px"><h1 style="font-size:64px;max-width:760px">Stay somewhere with a story</h1></div>' + "".join(f'<div style="padding:70px 60px"><h1 style="font-size:36px">{t}</h1><p style="max-width:620px">{d}</p><div style="display:flex;gap:24px;margin-top:20px">' + "".join(f'<div style="flex:1">{stay(n, pr, *c, h=260)}</div>' for n, pr, c in [("Lighthouse at Skagen","$184",S1),("Pine cabin, Lofoten","$142",S2),("Old mill, Provence","$210",S3)]) + '</div></div>' for t, d in [("By the water","Boathouses, lighthouses and one retired ferry."),("Up high","Cabins where the road ends and the path starts."),("In the old town","Rooms above bakeries. You will wake up early and not mind."),("For a long week","Places with a proper kitchen and a table that seats eight."),("Just added","New this month.")]) + '<div style="background:#14201b;color:#cfdad4;padding:60px;height:260px">Fernway. Help, terms, privacy.</div></div>'

def shoot(name, html, w, h, scale):
    with tempfile.TemporaryDirectory() as d:
        f = os.path.join(d, "p.html"); open(f, "w").write(html)
        subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars", f"--user-data-dir={d}/u", f"--force-device-scale-factor={scale}", f"--window-size={w},{h}", f"--screenshot={out}/{name}.png", "file://" + f], check=True, capture_output=True, timeout=60)
    print(name)

jobs = [(n, h, 393, 852, 2) for n, h in P.items()] + [("host-today", DASH, 1440, 900, 1), ("web-home", LONG, 1280, 4060, 1)]
with ThreadPoolExecutor(4) as pool:
    list(pool.map(lambda j: shoot(*j), jobs))

# Search opening, as a video: the list slides up. "after" is quicker.
for name, dur in [("search-open", 1.6), ("search-open-after", 0.5)]:
    a, b = f"{out}/05-explore.png", f"{out}/06-explore-empty.png"
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-loop", "1", "-t", "1.5", "-i", a, "-loop", "1", "-t", str(2.5 + dur), "-i", b, "-filter_complex",
      f"[0]scale=590:1280,fps=30,format=yuv420p[x];[1]scale=590:1280,fps=30,format=yuv420p[y];[x][y]xfade=transition=slideup:duration={dur}:offset={1.5-dur if dur<1.5 else 0}[o]",
      "-map", "[o]", "-c:v", "libx264", "-pix_fmt", "yuv420p", f"{out}/{name}.mp4"], check=True)
    print(name)
