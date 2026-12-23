# Posts to the server's bot channels through their webhooks (webhooks.txt):
#   python discord_posts.py release [v1.2.0] [--ping]
#       #releases: one post - the rotating shiny Teddiursa centred over the version,
#                  the GitHub release's notes under it, Download / Release page
#                  buttons; pings Release Ping only with --ping
#   python discord_posts.py daily-test
#       #daily-log:   the spinning shiny Teddiursa on top, then a placeholder box
#                     (the real 24h text comes from the bot later)
import argparse, datetime, json, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from sync_readme import call, say, Fail
import readme_to_discord as R2D

REPO = "w0pgsc/autocrystal-Shiny-Hunting-Toolkit"
GH = r"C:\Program Files\GitHub CLI\gh.exe"
SPACER = os.path.join(HERE, "..", "bot", "data", "sprites", "spacer_280.png")
FILES = HERE if "daily-test" in sys.argv else os.path.join(HERE, "live")
hooks = dict(l.strip().split("=", 1) for l in open(os.path.join(FILES, "webhooks.txt"), encoding="utf-8") if "=" in l)
state = json.load(open(os.path.join(FILES, "state.json" if FILES != HERE else "server_state.json"), encoding="utf-8"))

# ---- the box, as the shiny card draws it -----------------------
ESC = "\u001b"
COL = {"grey": "30", "red": "31", "green": "32", "yellow": "33", "blue": "34", "pink": "35", "cyan": "36", "white": "37"}
c = lambda col, s: "%s[%sm%s%s[0m" % (ESC, COL[col], s, ESC)
vis = lambda s: len(re.sub(ESC + r"\[[\d;]*m", "", s))
BOX = 26
def rule(l, title, r):
    if not title: return c("grey", l + "─" * BOX + r)
    return c("grey", l + "─ ") + c("white", title) + c("grey", " " + "─" * (BOX - len(title) - 3) + r)
def boxed(sections):
    out = []
    for i, (title, rows) in enumerate(sections):
        if i: out.append(c("grey", "│") + " " * BOX + c("grey", "│"))
        out.append(rule("┌" if i == 0 else "├", title, "┐" if i == 0 else "┤"))
        for r in rows: out.append(c("grey", "│") + " " + r + " " * max(0, BOX - 1 - vis(r)) + c("grey", "│"))
    out.append(rule("└", None, "┘"))
    assert all(vis(l) == BOX + 2 for l in out), "a row is wider than the box"
    return "```ansi\n" + "\n".join(out) + "\n```"
def lr(label, value, col=None):
    return label + " " * max(1, BOX - 2 - len(label) - len(value)) + (c(col, value) if col else value)


def post(channel, body, files=(), components=False):
    url = hooks[channel] + "?wait=true" + ("&with_components=true" if components else "")
    body.setdefault("allowed_mentions", {"parse": []})
    if files: body["attachments"] = [{"id": i, "filename": f[0]} for i, f in enumerate(files)]
    x = call("POST", url, body, list(files))
    say(" posted to #%s" % channel)
    return x


def release(tag, ping):
    args = [GH, "release", "view", "--repo", REPO, "--json", "tagName,name,url,body,assets,publishedAt"] + ([tag] if tag else [])
    r = json.loads(subprocess.run(args, capture_output=True, check=True).stdout.decode("utf-8"))
    tag = r["tagName"]
    zipurl = next((a["url"] for a in r.get("assets", []) if a["name"].endswith(".zip")), r["url"])
    role = state["roles"]["Release Ping"]
    # The notes as plain messages, not cards: a card is never wider than about
    # 520 px, a message takes the chat's whole width. Headings, bold and bullets render
    # the same. Each message up to 2,000 letters (readme_to_discord splits them).
    # The zip's SHA-256 line goes up into the title card, with the Download /
    # Release page buttons under it; the notes go without it.
    notes, sha = r["body"], None
    m = re.search(r"^[^\n]*SHA-256[^\n]*`[0-9a-fA-F]{64}`[^\n]*$", notes, re.M)
    if m:
        sha = m.group(0).strip()
        notes = (notes[:m.start()] + notes[m.end():]).strip()
    msgs = [m["content"] for m in R2D.convert(notes, 0) if m["content"].strip()]
    GREEN = 0x8BC34A
    head = {"content": "<@&%s>" % role,
            "embeds": [{"color": GREEN, "title": "autocrystal %s" % tag, "url": r["url"], "image": {"url": "attachment://release_teddy.gif"},
                        "footer": {"text": "autocrystal · Windows · Gold, Silver & Crystal"}}]}
    if sha: head["embeds"][0]["description"] = sha
    if r.get("publishedAt"): head["embeds"][0]["timestamp"] = r["publishedAt"]
    if ping: head["allowed_mentions"] = {"roles": [role]}
    buttons = [{"type": 1, "components": [
        {"type": 2, "style": 5, "label": "Download " + tag, "url": zipurl},
        {"type": 2, "style": 5, "label": "Release page", "url": r["url"]}]}]
    teddy = [("release_teddy.gif", open(os.path.join(HERE, "art", "release_teddy_400.gif"), "rb").read())]
    try:
        post("releases", dict(head, components=buttons), teddy, components=True)
    except Fail as e:
        say(" (buttons refused: %s - the links go in the card)" % str(e)[:120])
        head["embeds"][0]["description"] = ((sha + "\n\n") if sha else "") + "**[Download %s](<%s>) · [Release page](<%s>)**" % (tag, zipurl, r["url"])
        post("releases", head, teddy)
    # A big heading over the notes, in the first
    # message if it still fits Discord's 2,000 letters, else on its own.
    heading = "# Patch notes %s" % tag
    if msgs and len(heading) + 1 + len(msgs[0]) <= 2000: msgs[0] = heading + "\n" + msgs[0]
    else: msgs.insert(0, heading)
    SUPPRESS_EMBEDS = 4      # (no link previews under the notes)
    for text in msgs:
        post("releases", {"content": text, "flags": SUPPRESS_EMBEDS})


def daily_test(icon="teddy"):
    # (placeholder numbers - the real ones come from the dev bot's day recap and
    # its rare-event lines: almost shiny, four of a kind, DV records, streaks)
    now = datetime.datetime.now()
    day = [lr("ENCOUNTERS", "4,812"), lr("SHINIES", "1 · GASTLY", "yellow"),
           lr("NEAR MISSES", "2", "cyan"), lr("PERFECT · 0/0/0/0", "0"),
           lr("FOUR OF A KIND", "1"), lr("LONGEST STREAK", "9 PIDGEY"),
           lr("BEST DVS", "56/60 HOOTHOOT"), lr("WORST DVS", "3/60 ZUBAT"),
           lr("MONEY FROM JOEY", "+¥3,200", "green"), lr("EXP FROM JOEY", "+2,400", "green"),
           lr("HOURS HUNTED", "24.0")]
    # (each moment on two lines: the name, then what it was - one line didn't fit 28)
    rare = [c("cyan", "ALMOST SHINY"), "  SENTRET 3/10/10/10",
            c("cyan", "ALMOST SHINY"), "  RATTATA 12/10/10/10",
            c("yellow", "FOUR OF A KIND"), "  GEODUDE 7/7/7/7", "  " + c("grey", "1 IN 4,681"),
            c("yellow", "9 PIDGEY IN A ROW"), "  " + c("grey", "1 IN 2,300")]
    tot = [lr("ENCOUNTERS", "72,502"), lr("TOTAL SHINIES", "9"), lr("UNIQUE SHINIES", "7"),
           lr("SINCE LAST SHINY", "8,424", "yellow"), c("grey", "36% OF HUNTS RUN LONGER")]
    stamp = now.astimezone().isoformat(timespec="seconds")
    pic = {"teddy": "daily_teddy_280.gif", "ball": "daily_ball_280.gif"}[icon]
    body = {"embeds": [
        {"color": 0x8BC34A, "author": {"name": "📊 Daily log · %s" % now.strftime("%a %d %b %Y")},
         "image": {"url": "attachment://daily_icon.gif"}},
        {"color": 0x8BC34A, "description": boxed([("LAST 24 HOURS", day), ("RARE MOMENTS", rare), ("ALL TIME", tot)]),
         "image": {"url": "attachment://spacer_280.png"},
         "footer": {"text": "TEST · placeholder data"}, "timestamp": stamp}]}
    files = [("daily_icon.gif", open(os.path.join(HERE, "art", pic), "rb").read()),
             ("spacer_280.png", open(SPACER, "rb").read())]
    post("daily-log", body, files)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("what", choices=["release", "daily-test"])
    ap.add_argument("tag", nargs="?")
    ap.add_argument("--ping", action="store_true", help="release: really ping Release Ping")
    ap.add_argument("--icon", default="teddy", choices=["teddy", "ball"], help="daily-test: the picture on top")
    a = ap.parse_args()
    try:
        release(a.tag, a.ping) if a.what == "release" else daily_test(a.icon)
    except Fail as e:
        raise SystemExit(str(e))
