// maint.js - the maintenance card: the Pokegear's clock card with
// MAINTENANCE in the top button, PAUSED and the time it stopped, and the
// text box saying "Paused at 9:28 PM, back to hunting shortly. Why: a
// quick hotfix." letter by letter, over and over. Switched off, it's gone
// at once.
//
// Switched on and off through the overlay relay's "maint" - {why, since
// (Unix seconds)} or null: maintenance.ps1 next to this file (by hand, or
// over SSH for a hotfix), the launcher (a crash on, a start off).
//
//   const card = AC_MAINT.create(gsc);
//   card.set(data.maint);                 // each poll
//   const s = card.screen(Date.now());    // a 20x18 Screen, or null: nothing to show
//
// Drawn from the time alone, so any page can call screen() every frame.

const AC_MAINT = (() => {
  const LINE = 18;           // letters per text box line
  const LETTER_MS = 30;      // as the radio card types
  const PAGE_HOLD_MS = 2500; // a full page stays this long
  const LOOP_GAP_MS = 600;

  const clock = d => `${(d.getHours() % 12) || 12}:${String(d.getMinutes()).padStart(2, "0")} ${d.getHours() < 12 ? "AM" : "PM"}`;

  // The game's text box: two lines of 18 a page, words kept whole.
  function wrap(text) {
    const lines = [];
    let line = "";
    for (let word of String(text).split(/\s+/).filter(Boolean)) {
      while (word.length > LINE) { if (line) { lines.push(line); line = ""; } lines.push(word.slice(0, LINE)); word = word.slice(LINE); }
      if (!line) line = word;
      else if (line.length + 1 + word.length <= LINE) line += " " + word;
      else { lines.push(line); line = word; }
    }
    if (line) lines.push(line);
    const pages = [];
    for (let i = 0; i < lines.length; i += 2) pages.push([lines[i], lines[i + 1] || ""]);
    return pages.length ? pages : [["", ""]];
  }

  // Which page, how many of its letters, and the arrow, at ms into the loop.
  function typed(pages, ms, loop) {
    const lens = pages.map(p => (p[0].length + p[1].length) * LETTER_MS + PAGE_HOLD_MS);
    const cycle = lens.reduce((a, b) => a + b, 0) + (loop ? LOOP_GAP_MS : 0);
    let t = loop ? ms % cycle : Math.min(ms, cycle - 1);
    for (let i = 0; i < pages.length; i++) {
      if (t < lens[i] || i === pages.length - 1) {
        const n = Math.floor(t / LETTER_MS);
        const a = pages[i][0], b = pages[i][1];
        return { lines: [a.slice(0, n), b.slice(0, Math.max(0, n - a.length))], done: n >= a.length + b.length };
      }
      t -= lens[i];
    }
    return { lines: ["", ""], done: true };
  }

  function create(gsc) {
    let on = null;          // the relay's maint while it's on
    let onSince = 0;        // when this page first saw it (the typing starts there)

    function set(m) {
      const valid = m && typeof m === "object";
      if (valid) {
        const key = JSON.stringify(m);
        if (!on || JSON.stringify(on) !== key) onSince = Date.now();
        on = m;
      } else {
        on = null;
      }
    }

    function screen(now) {
      if (!on) return null;
      const s = gsc.pokegearScreen("clock");
      // The SWITCH button (tiles $30-$33 at 12-19, rows 0-2), wider to the
      // left so MAINTENANCE fits: corners at 8 and 19.
      const P = (x, y) => s.pal[y * 20 + x];
      const corner = [P(12, 0), P(19, 0), P(12, 2), P(19, 2)], inside = P(13, 0);
      for (let x = 8; x <= 19; x++) for (let y = 0; y <= 2; y++) s.put(x, y, 0x7f, inside);
      s.put(8, 0, 0x30, corner[0]); s.put(19, 0, 0x31, corner[1]); s.put(8, 2, 0x32, corner[2]); s.put(19, 2, 0x33, corner[3]);
      s.text(9, 1, "MAINTENANCE", inside);
      const since = new Date(Number(on.since) > 0 ? Number(on.since) * 1000 : onSince);
      const why = String(on.why || "a quick fix").trim().replace(/[.!]+$/, "");
      s.text(4, 5, clock(since).padStart(8, " "));
      s.text(6, 8, "PAUSED");
      const text = `Paused at ${clock(since)}, back to hunting shortly. Why: ${why}.`;
      const t = typed(wrap(text), now - onSince, true);
      s.text(1, 14, t.lines[0]);
      s.text(1, 16, t.lines[1]);
      if (t.done && Math.floor(now / 450) % 2 === 0) s.put(18, 17, GSC.CHARS["▼"]);
      return s;
    }

    return { set, screen, active: () => !!on };
  }

  return { create, wrap, typed };
})();
