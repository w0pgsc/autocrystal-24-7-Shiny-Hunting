const { test } = require("node:test");
const assert = require("node:assert/strict");
const html = require("node:fs").readFileSync(__dirname + "/scene.html", "utf8");
const source = html.match(/function targetCard\([\s\S]*?\n  \}/)[0];

test("target odds use all encounters per shiny, counting zero shinies as one", () => {
  for (const [met, shinies, expected] of [
    [8192, 0, "1.0X"], [500, 1, "0.06X"], [700, 1, "0.09X"],
    [16384, 2, "1.0X"], [24576, 1, "3.0X"], [0, 0, "0X"],
  ]) {
    const labels = [];
    require("node:vm").runInNewContext(source + "\ntargetCard(0, 0, 45, 14)", {
      state: { target_luck: [{ species: 41, met, shinies }] },
      centred() {}, name: () => "ZUBAT", up: String, fmt: String,
      bars: [], icons: [], T: 16, SCALE: 2,
      s: { text(x, y, label) { labels.push(label); } },
    });
    assert.equal(labels.at(-1), expected);
  }
});

test("no team card while the starter is soft-reset for", () => {
  const panel = html.match(/function wildPanel\([\s\S]*?\r?\n  \}/)[0];
  const shows = (party, statics) => {
    let n = null;
    require("node:vm").runInNewContext(panel + "\nwildPanel(0, 0, 45, 14, {})", {
      state: { party, here: statics && { statics } }, params: new Map(),
      has: a => Array.isArray(a) && a.length > 0, wildCards: () => [() => {}], teamCard() {},
      cardSec: () => 10, cardNow: (sec, count) => { n = count; return 0; },
    });
    return n === 2;
  };
  const regular = [{ species: 158 }], shiny = [{ species: 158, shiny: true }];
  assert.equal(shows(regular, [{ species: 158, resets: 5 }]), false);
  assert.equal(shows(shiny, [{ species: 158, resets: 5 }]), true);
  assert.equal(shows(shiny, [{ species: 185, resets: 5 }]), true);    // (Sudowoodo: the team stays)
  assert.equal(shows([{ species: 12 }], [{ species: 133 }]), true);
  assert.equal(shows(regular, []), true);
  assert.equal(shows(regular, undefined), true);
  assert.equal(shows([], []), false);
});

test("while soft resetting the heading goes by the clock's time of day", () => {
  const line = html.match(/const todOf = .*/)[0];
  const tod = (here, time_of_day) => require("node:vm").runInNewContext(line + "\ntodOf(here)",
    { here, state: { time_of_day }, has: a => Array.isArray(a) && a.length > 0 });
  assert.equal(tod({ now: "MORN", statics: [{ species: 158 }] }, "DAY"), "DAY");
  assert.equal(tod({ now: "MORN", statics: [{ species: 158 }] }, undefined), "MORN");
  assert.equal(tod({ now: "NITE", statics: [] }, "DAY"), "NITE");
  assert.equal(tod({}, "DAY"), "DAY");
});
