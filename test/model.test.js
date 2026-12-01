const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")
const M = require("../qml/Model.js")

const music = JSON.parse(fs.readFileSync(path.join(__dirname, "fixtures/output/Music.json"), "utf8"))

test("parseStatus tolerates garbage and keeps markup as plain data", () => {
  assert.deepEqual(M.parseStatus("not json"), { installed: true, running: false, bypass: false, output: "", input: "" })
  assert.equal(M.parseStatus('{"installed":false}').installed, false)
  const s = M.parseStatus('{"installed":true,"running":true,"bypass":false,"output":"<img src=x>","input":""}')
  assert.equal(s.output, "<img src=x>")
  assert.equal(s.running, true)
})

test("parseList drops non-strings and oversized names", () => {
  const l = M.parseList(JSON.stringify({ output: ["A", 3, null, "x".repeat(200), "B"], input: "nope" }))
  assert.deepEqual(l.output, ["A", "B"])
  assert.deepEqual(l.input, [])
})

test("parseError reads backend errors", () => {
  assert.equal(M.parseError('{"error":"EasyEffects is not running"}'), "EasyEffects is not running")
  assert.equal(M.parseError(""), "")
})

test("cyclePreset walks favorites, falls back to all presets, wraps", () => {
  const all = ["A", "B", "C", "D"]
  assert.equal(M.cyclePreset(all, [], "D", 1), "A")
  assert.equal(M.cyclePreset(all, [], "A", -1), "D")
  assert.equal(M.cyclePreset(all, ["B", "D", "gone"], "B", 1), "D")
  assert.equal(M.cyclePreset(all, ["B", "D"], "A", 1), "B")
  assert.equal(M.cyclePreset([], [], "", 1), "")
})

test("readBands keeps preset order so edits map back to the same band", () => {
  const preset = { output: { plugins_order: ["equalizer#0"], "equalizer#0": { "num-bands": 2, left: {
    band0: { frequency: 8000, gain: 2, q: 0.7, type: "Hi-shelf" }, band1: { frequency: 80, gain: 4, q: 0.7, type: "Lo-shelf" } } } } }
  const bands = M.readBands(preset, "output")
  assert.deepEqual(bands.map(b => [b.frequency, b.type]), [[8000, "Hi-shelf"], [80, "Lo-shelf"]])
})

test("readBands returns the bands of the first equalizer", () => {
  const bands = M.readBands(music, "output")
  assert.equal(bands.length, 4)
  assert.deepEqual(bands.map(b => b.frequency), [60, 250, 4000, 12000])
  assert.equal(bands[0].gain, 3)
  assert.deepEqual(M.readBands({ output: { plugins_order: [] } }, "output"), [])
  assert.deepEqual(M.readBands(null, "output"), [])
})

test("readEffects lists the chain with enabled state and labels", () => {
  const preset = { input: { plugins_order: ["rnnoise#0", "compressor#1", "bad id"], "rnnoise#0": { bypass: true }, "compressor#1": {} } }
  assert.deepEqual(M.readEffects(preset, "input"), [
    { id: "rnnoise#0", base: "rnnoise", label: "Noise Reduction", enabled: false },
    { id: "compressor#1", base: "compressor", label: "Compressor 2", enabled: true }
  ])
})

test("axis mapping round-trips", () => {
  for (const f of [20, 100, 1000, 20000]) assert.ok(Math.abs(M.xToFreq(M.freqToX(f, 300), 300) - f) / f < 1e-9)
  assert.equal(M.gainToY(0, 100), 50)
  assert.equal(M.yToGain(0, 100), 12)
  assert.equal(M.yToGain(100, 100), -12)
  assert.equal(M.roundGain(1.26), 1.5)
})

test("responseAt peaks at band frequency", () => {
  const bands = [{ frequency: 1000, gain: 6, q: 1 }]
  assert.ok(Math.abs(M.responseAt(bands, 1000) - 6) < 1e-9)
  assert.ok(M.responseAt(bands, 100) < 1)
})

test("bell response is exact: full gain at its frequency, flat far away", () => {
  const bell = [{ type: "Bell", frequency: 1000, gain: -4, q: 1.4 }]
  assert.ok(Math.abs(M.responseAt(bell, 1000) + 4) < 1e-6)
  assert.ok(Math.abs(M.responseAt(bell, 20)) < 0.05)
  assert.ok(Math.abs(M.responseAt(bell, 20000)) < 0.1)
})

test("shelves reach their gain past the corner and half of it at the corner", () => {
  const low = [{ type: "Lo-shelf", frequency: 105, gain: 6.5, q: 0.7 }]
  assert.ok(M.responseAt(low, 20) > 6)
  assert.ok(Math.abs(M.responseAt(low, 105) - 3.25) < 0.05)
  assert.ok(Math.abs(M.responseAt(low, 10000)) < 0.05)
  const high = [{ type: "Hi-shelf", frequency: 10000, gain: -3, q: 0.7 }]
  assert.ok(Math.abs(M.responseAt(high, 10000) + 1.5) < 0.05)
  assert.ok(Math.abs(M.responseAt(high, 100)) < 0.05)
})

test("overlapping filters sum: the curve, not the band gain, is what you hear", () => {
  const shp = [{ type: "Lo-shelf", frequency: 105, gain: 6.5, q: 0.7 }, { type: "Bell", frequency: 110, gain: -3, q: 0.81 }]
  const at105 = M.responseAt(shp, 105)
  assert.ok(at105 > 0 && at105 < 6.5 - 3 + 1, "got " + at105)
  assert.equal(M.responseAt([{ type: "Lo-pass", frequency: 1000, gain: 0, q: 1 }], 100), 0)
})

test("formatting", () => {
  assert.equal(M.formatFrequency(16000), "16k")
  assert.equal(M.formatFrequency(1500), "1.5k")
  assert.equal(M.formatFrequency(64), "64")
  assert.equal(M.formatGain(3), "+3")
  assert.equal(M.formatGain(-1.5), "-1.5")
})

test("escapeMarkup neutralizes markup for notification bodies", () => {
  assert.equal(M.escapeMarkup('<img src="x">&'), '&lt;img src="x"&gt;&amp;')
})

test("readBands refuses equalizers with band gaps; hasEqualizer still sees them", () => {
  const preset = { output: { plugins_order: ["equalizer#0"], "equalizer#0": { "num-bands": 3, left: {
    band0: { frequency: 100, gain: 1 }, band2: { frequency: 5000, gain: 2 } } } } }
  assert.deepEqual(M.readBands(preset, "output"), [])
  assert.equal(M.hasEqualizer(preset, "output"), true)
  assert.equal(M.hasEqualizer({ output: { plugins_order: [] } }, "output"), false)
})

test("formatFrequencyUnit picks Hz or kHz", () => {
  assert.equal(M.formatFrequencyUnit(125), "125 Hz")
  assert.equal(M.formatFrequencyUnit(1000), "1 kHz")
  assert.equal(M.formatFrequencyUnit(12500), "12.5 kHz")
})

test("parseAutoeq keeps at most 8 well-formed entries", () => {
  const many = Array.from({ length: 20 }, (_, i) => ({ name: "P" + i, source: "s", rig: "", path: "s/p" + i }))
  assert.equal(M.parseAutoeq(JSON.stringify(many)).length, 8)
  assert.deepEqual(M.parseAutoeq('[{"name":1,"path":"x"},{"name":"<b>","source":"s","preset":"<b> (AutoEQ s)","path":"a/b"}]'),
    [{ name: "<b>", source: "s", rig: "", preset: "<b> (AutoEQ s)", path: "a/b" }])
  assert.deepEqual(M.parseAutoeq("nope"), [])
})

test("every literal strings.t/tn key used in QML exists in en.json", () => {
  const en = JSON.parse(fs.readFileSync(path.join(__dirname, "../i18n/en.json"), "utf8"))
  const qmlDir = path.join(__dirname, "../qml")
  const missing = []
  for (const f of fs.readdirSync(qmlDir).filter(f => f.endsWith(".qml"))) {
    const src = fs.readFileSync(path.join(qmlDir, f), "utf8")
    // Only whole literal keys: "effect." + base is a prefix with its own fallback.
    for (const m of src.matchAll(/strings\.tn?\("([^"]+)"\s*[,)]/g)) if (!(m[1] in en)) missing.push(f + ": " + m[1])
  }
  assert.deepEqual(missing, [])
})

test("every backend call the panel makes has a finite deadline and cap", () => {
  const calls = [["status"], ["list"], ["device", "output"], ["autoload", "list", "output"], ["read", "output", "x"],
    ["load", "output", "x"], ["bypass", "toggle"], ["set-eq", "output", "x", "[]"], ["set-effect", "output", "x", "e#0", "on"],
    ["create", "output", "x"], ["save-as", "output", "a", "b"], ["rename", "output", "a", "b"], ["delete", "output", "x"],
    ["import", "/f.json"], ["device", "use", "output"], ["autoload", "set", "output", "x"], ["autoload", "clear", "output"],
    ["start"], ["autoeq", "search", "hd"], ["autoeq", "apply", "p"], ["omarchy-file-select"]]
  for (const c of calls) {
    const l = M.limitsFor(c)
    assert.ok(l.seconds >= 1 && l.seconds <= 610 && l.bytes >= 1024 && l.bytes <= 1536 * 1024, c.join(" "))
  }
  assert.equal(M.limitsFor(["status"]).seconds, 5)
  assert.equal(M.limitsFor(["read", "output", "x"]).bytes, 1536 * 1024)
  assert.deepEqual(M.limitsFor(["mystery"]), M.limitsFor(["status"]))
  assert.deepEqual(M.limitsFor(null), M.limitsFor(["status"]))
})

test("failureKind reads the guard's markers, not bare exit codes", () => {
  assert.equal(M.failureKind(0, ""), "")
  assert.equal(M.failureKind(124, "omafx-guard: timeout\n{}"), "timeout")
  assert.equal(M.failureKind(125, "omafx-guard: overflow\n{}"), "overflow")
  assert.equal(M.failureKind(124, ""), "error")
  assert.equal(M.failureKind(125, '{"error":"x"}'), "error")
  assert.equal(M.failureKind(1, null), "error")
})
