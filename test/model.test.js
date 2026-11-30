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
  assert.deepEqual(M.applyShape(bands, "flat").map(b => b.type), ["Hi-shelf", "Lo-shelf"])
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

test("applyShape keeps frequency and q; flat zeroes gains", () => {
  const bands = M.defaultBands()
  const flat = M.applyShape(bands.map(b => ({ ...b, gain: 5 })), "flat")
  assert.ok(flat.every(b => b.gain === 0))
  const bass = M.applyShape(bands, "bass")
  assert.ok(bass[0].gain > 0 && bass[9].gain === 0)
  assert.deepEqual(bass.map(b => b.frequency), bands.map(b => b.frequency))
  for (const s of M.SHAPES) assert.ok(M.applyShape(bands, s).every(b => Math.abs(b.gain) <= 12))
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
