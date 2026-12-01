// Pure helpers for the Omafx widget: parsing backend JSON, equalizer math and
// quick EQ shapes. No QML types here so it runs under node for tests.

var MAX_NAME_LEN = 128
var MAX_LIST = 500
var MIN_FREQ = 20
var MAX_FREQ = 20000
var GAIN_RANGE = 12

function parseJson(text, fallback) {
  try {
    var value = JSON.parse(String(text || ""))
    return value === null || value === undefined ? fallback : value
  } catch (e) {
    return fallback
  }
}

function cleanName(value) {
  var s = String(value === undefined || value === null ? "" : value)
  return s.length > MAX_NAME_LEN ? s.slice(0, MAX_NAME_LEN) : s
}

function cleanList(list) {
  if (!Array.isArray(list)) return []
  var out = []
  for (var i = 0; i < list.length && out.length < MAX_LIST; i++) {
    if (typeof list[i] === "string" && list[i].length > 0 && list[i].length <= MAX_NAME_LEN) out.push(list[i])
  }
  return out
}

function parseStatus(text) {
  var s = parseJson(text, {})
  return {
    installed: s.installed !== false,
    running: s.running === true,
    bypass: s.bypass === true,
    output: cleanName(s.output),
    input: cleanName(s.input)
  }
}

function parseList(text) {
  var l = parseJson(text, {})
  return { output: cleanList(l.output), input: cleanList(l.input) }
}

function parseError(text) {
  var e = parseJson(text, {})
  return typeof e.error === "string" ? cleanName(e.error) : ""
}

// Next/previous preset, cycling over favorites when there are any.
function cyclePreset(presets, favorites, current, delta) {
  var pool = []
  var favs = Array.isArray(favorites) ? favorites : []
  for (var i = 0; i < favs.length; i++) if (presets.indexOf(favs[i]) >= 0) pool.push(favs[i])
  if (pool.length === 0) pool = presets.slice()
  if (pool.length === 0) return ""
  var idx = pool.indexOf(current)
  if (idx < 0) return delta >= 0 ? pool[0] : pool[pool.length - 1]
  return pool[(idx + (delta >= 0 ? 1 : -1) + pool.length) % pool.length]
}

function hasEqualizer(preset, type) {
  return equalizerKey(pipelineOf(preset, type)) !== ""
}

function pipelineOf(preset, type) {
  return preset && typeof preset === "object" && preset[type] && typeof preset[type] === "object" ? preset[type] : null
}

function equalizerKey(pipeline) {
  if (!pipeline) return ""
  var order = Array.isArray(pipeline.plugins_order) ? pipeline.plugins_order : []
  for (var i = 0; i < order.length; i++) {
    if (String(order[i]).indexOf("equalizer#") === 0 && pipeline[order[i]]) return order[i]
  }
  return ""
}

function num(value, fallback) {
  var n = Number(value)
  return isFinite(n) ? n : fallback
}

// Bands of the preset's first equalizer, left channel, in preset order: the
// backend writes band i of an edit back over band i, so the order must hold.
function readBands(preset, type) {
  var p = pipelineOf(preset, type)
  var key = equalizerKey(p)
  if (!key) return []
  var eq = p[key]
  var side = eq.left && typeof eq.left === "object" ? eq.left : {}
  var count = Math.min(32, Math.max(0, Math.floor(num(eq["num-bands"], 0))))
  var bands = []
  for (var i = 0; i < count; i++) {
    var b = side["band" + i]
    // A gap would shift later bands onto the wrong index when written back;
    // leave such an equalizer to EasyEffects.
    if (!b || typeof b !== "object") return []
    bands.push({
      type: String(b.type || "Bell"),
      frequency: clamp(num(b.frequency, 1000), 10, 24000),
      gain: clamp(num(b.gain, 0), -36, 36),
      q: clamp(num(b.q, 1), 0.01, 100)
    })
  }
  return bands
}

var EFFECT_NAMES = {
  autogain: "Autogain", bass_enhancer: "Bass Enhancer", bass_loudness: "Bass Loudness",
  compressor: "Compressor", convolver: "Convolver", crossfeed: "Crossfeed", crystalizer: "Crystalizer",
  deepfilternet: "DeepFilterNet", deesser: "Deesser", delay: "Delay", echo_canceller: "Echo Canceller",
  equalizer: "Equalizer", exciter: "Exciter", expander: "Expander", filter: "Filter", gate: "Gate",
  level_meter: "Level Meter", limiter: "Limiter", loudness: "Loudness", maximizer: "Maximizer",
  multiband_compressor: "Multiband Compressor", multiband_gate: "Multiband Gate", pitch: "Pitch",
  reverb: "Reverb", rnnoise: "Noise Reduction", speex: "Speex", stereo_tools: "Stereo Tools",
  voice_suppressor: "Voice Suppressor"
}

function effectBase(id) { return String(id).split("#")[0] }

function effectLabel(id) {
  var parts = String(id).split("#")
  var base = EFFECT_NAMES[parts[0]] || parts[0].replace(/_/g, " ")
  var n = parseInt(parts[1], 10)
  return n > 0 ? base + " " + (n + 1) : base
}

function readEffects(preset, type) {
  var p = pipelineOf(preset, type)
  if (!p) return []
  var order = Array.isArray(p.plugins_order) ? p.plugins_order : []
  var out = []
  for (var i = 0; i < order.length && out.length < 64; i++) {
    var id = String(order[i])
    if (!/^[a-z_]+#[0-9]+$/.test(id) || !p[id]) continue
    out.push({ id: id, base: effectBase(id), label: effectLabel(id), enabled: p[id].bypass !== true })
  }
  return out
}

function clamp(v, lo, hi) { return Math.max(lo, Math.min(hi, v)) }

// Log-frequency axis mapping, 20 Hz .. 20 kHz across [0, width].
function freqToX(freq, width) {
  var lo = Math.log(MIN_FREQ), hi = Math.log(MAX_FREQ)
  return (Math.log(clamp(freq, MIN_FREQ, MAX_FREQ)) - lo) / (hi - lo) * width
}

function xToFreq(x, width) {
  var lo = Math.log(MIN_FREQ), hi = Math.log(MAX_FREQ)
  return Math.exp(lo + clamp(x / Math.max(1, width), 0, 1) * (hi - lo))
}

function gainToY(gain, height, range) {
  var r = range || GAIN_RANGE
  return (1 - (clamp(gain, -r, r) + r) / (2 * r)) * height
}

function yToGain(y, height, range) {
  var r = range || GAIN_RANGE
  return clamp((1 - y / Math.max(1, height)) * 2 * r - r, -r, r)
}

function roundGain(g) { return Math.round(g * 2) / 2 }

// Magnitude (dB) of one band at frequency f: the exact response of the
// biquad EasyEffects runs for it (RBJ Audio EQ Cookbook, as in its APO filter
// mode), evaluated at 48 kHz. Pass and notch filters are not drawn.
var SAMPLE_RATE = 48000

function bandResponse(band, f) {
  var type = String(band.type || "Bell")
  var shelf = type === "Lo-shelf" || type === "Hi-shelf"
  if (!shelf && type !== "Bell") return 0
  var fs = SAMPLE_RATE
  var f0 = clamp(band.frequency, 1, fs * 0.49)
  var A = Math.pow(10, band.gain / 40)
  var w0 = 2 * Math.PI * f0 / fs
  var c = Math.cos(w0)
  var alpha = Math.sin(w0) / (2 * Math.max(0.01, band.q))
  var b0, b1, b2, a0, a1, a2
  if (type === "Bell") {
    b0 = 1 + alpha * A; b1 = -2 * c; b2 = 1 - alpha * A
    a0 = 1 + alpha / A; a1 = -2 * c; a2 = 1 - alpha / A
  } else {
    var sq = 2 * Math.sqrt(A) * alpha
    if (type === "Lo-shelf") {
      b0 = A * ((A + 1) - (A - 1) * c + sq); b1 = 2 * A * ((A - 1) - (A + 1) * c); b2 = A * ((A + 1) - (A - 1) * c - sq)
      a0 = (A + 1) + (A - 1) * c + sq; a1 = -2 * ((A - 1) + (A + 1) * c); a2 = (A + 1) + (A - 1) * c - sq
    } else {
      b0 = A * ((A + 1) + (A - 1) * c + sq); b1 = -2 * A * ((A - 1) + (A + 1) * c); b2 = A * ((A + 1) + (A - 1) * c - sq)
      a0 = (A + 1) - (A - 1) * c + sq; a1 = 2 * ((A - 1) - (A + 1) * c); a2 = (A + 1) - (A - 1) * c - sq
    }
  }
  var w = 2 * Math.PI * clamp(f, 1, fs * 0.49) / fs
  var cw = Math.cos(w), sw = Math.sin(w), c2 = Math.cos(2 * w), s2 = Math.sin(2 * w)
  var nr = b0 + b1 * cw + b2 * c2, ni = -(b1 * sw + b2 * s2)
  var dr = a0 + a1 * cw + a2 * c2, di = -(a1 * sw + a2 * s2)
  return 10 * Math.log10((nr * nr + ni * ni) / (dr * dr + di * di))
}

function responseAt(bands, f) {
  var sum = 0
  for (var i = 0; i < bands.length; i++) sum += bandResponse(bands[i], f)
  return sum
}

// Ten-band default for presets that have no equalizer yet.
function defaultBands() {
  var freqs = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
  return freqs.map(function(f) { return { frequency: f, gain: 0, q: 1.41 } })
}

function formatFrequency(freq, formatNumber) {
  var fmt = formatNumber || function(v, d) { return Number(v).toFixed(d || 0) }
  return freq >= 1000 ? fmt(freq / 1000, freq % 1000 === 0 ? 0 : 1) + "k" : fmt(Math.round(freq), 0)
}

// "125 Hz", "1 kHz", "12.5 kHz" for the EQ header readout.
function formatFrequencyUnit(freq, formatNumber) {
  var fmt = formatNumber || function(v, d) { return Number(v).toFixed(d || 0) }
  if (freq >= 1000) {
    var k = Math.round(freq / 100) / 10
    return fmt(k, k % 1 === 0 ? 0 : 1) + " kHz"
  }
  return fmt(Math.round(freq), 0) + " Hz"
}

function formatGain(gain, formatNumber) {
  var fmt = formatNumber || function(v, d) { return Number(v).toFixed(d || 0) }
  var g = roundGain(gain)
  return (g > 0 ? "+" : "") + fmt(g, g % 1 === 0 ? 0 : 1)
}

if (typeof module !== "undefined") {
  module.exports = {
    parseJson: parseJson, parseStatus: parseStatus, parseList: parseList, parseError: parseError,
    cyclePreset: cyclePreset, readBands: readBands, hasEqualizer: hasEqualizer, readEffects: readEffects, effectLabel: effectLabel,
    freqToX: freqToX, xToFreq: xToFreq, gainToY: gainToY, yToGain: yToGain, roundGain: roundGain,
    responseAt: responseAt, defaultBands: defaultBands,
    formatFrequency: formatFrequency, formatGain: formatGain, cleanList: cleanList
  }
}

// AutoEQ search results, bounded and with every field a plain string.
function parseAutoeq(text) {
  var list = parseJson(text, [])
  if (!Array.isArray(list)) return []
  var out = []
  for (var i = 0; i < list.length && out.length < 8; i++) {
    var e = list[i]
    if (!e || typeof e.path !== "string" || typeof e.name !== "string") continue
    out.push({ name: cleanName(e.name), source: cleanName(e.source), rig: cleanName(e.rig),
               preset: cleanName(e.preset), path: e.path.slice(0, 300) })
  }
  return out
}

// Deadline (seconds) and stdout cap (bytes) for each backend call, enforced
// by bin/omafx-guard before anything reaches QML. Unknown calls get the
// tightest budget.
var KIB = 1024
var CALL_LIMITS = {
  quick: { seconds: 5, bytes: 64 * KIB },
  list: { seconds: 5, bytes: 512 * KIB },
  read: { seconds: 5, bytes: 1536 * KIB },
  action: { seconds: 15, bytes: 1536 * KIB },
  start: { seconds: 15, bytes: 64 * KIB },
  search: { seconds: 45, bytes: 256 * KIB },
  apply: { seconds: 45, bytes: 1536 * KIB },
  chooser: { seconds: 610, bytes: 64 * KIB }
}
var ACTIONS = ["load", "bypass", "set-eq", "set-effect", "create", "save-as", "rename", "delete", "import"]

function limitsFor(args) {
  var a = Array.isArray(args) ? args : []
  var cmd = String(a[0] || "")
  if (cmd === "status") return CALL_LIMITS.quick
  if (cmd === "list") return CALL_LIMITS.list
  if (cmd === "read") return CALL_LIMITS.read
  if (cmd === "start") return CALL_LIMITS.start
  if (cmd === "device") return a[1] === "use" ? CALL_LIMITS.action : CALL_LIMITS.quick
  if (cmd === "autoload") return a[1] === "list" ? CALL_LIMITS.quick : CALL_LIMITS.action
  if (cmd === "autoeq") return a[1] === "apply" ? CALL_LIMITS.apply : CALL_LIMITS.search
  if (cmd === "omarchy-file-select") return CALL_LIMITS.chooser
  if (ACTIONS.indexOf(cmd) >= 0) return CALL_LIMITS.action
  return CALL_LIMITS.quick
}

// What a guarded call's result means. The guard's own verdicts are told by
// its stderr markers, so a command that exits 124 or 125 itself is still an
// ordinary "error".
function failureKind(code, err) {
  var e = String(err || "")
  if (e.indexOf("omafx-guard: timeout") >= 0) return "timeout"
  if (e.indexOf("omafx-guard: overflow") >= 0) return "overflow"
  return code === 0 ? "" : "error"
}

// notify-send bodies may be rendered as markup by the notification daemon.
function escapeMarkup(text) {
  return String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
}

if (typeof module !== "undefined") {
  module.exports.escapeMarkup = escapeMarkup
  module.exports.formatFrequencyUnit = formatFrequencyUnit
  module.exports.limitsFor = limitsFor
  module.exports.failureKind = failureKind
  module.exports.parseAutoeq = parseAutoeq
}
