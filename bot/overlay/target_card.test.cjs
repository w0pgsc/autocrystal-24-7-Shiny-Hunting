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
