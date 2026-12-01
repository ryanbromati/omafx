import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Omafx: EasyEffects in the Omarchy bar. All EasyEffects access goes through
// bin/omafx, which prints JSON; this file keeps state and draws it.
Panel {
  id: root
  moduleName: "io.github.ryanbromati.omafx"
  ipcTarget: "io.github.ryanbromati.omafx"
  // We own the IpcHandler so it can carry next/prev/set/bypass methods.
  manageIpc: false

  readonly property string backend: decodeURIComponent(Qt.resolvedUrl("../bin/omafx").toString().replace(/^file:\/\//, ""))
  // Every process the panel starts goes through the guard: a deadline and a
  // hard stdout cap per call (Model.limitsFor), enforced before QML reads it.
  readonly property string guard: decodeURIComponent(Qt.resolvedUrl("../bin/omafx-guard").toString().replace(/^file:\/\//, ""))
  // Refresh calls still running, by resource; a tick skips those instead of
  // piling up processes behind a slow or hung helper.
  property var inflight: ({})

  // ---------- Settings ----------
  readonly property var favorites: Model.cleanList(setting("favorites", []))
  readonly property string scrollAction: String(setting("scrollAction", "Favorites"))
  readonly property bool notifyOnChange: setting("notifyOnChange", true) === true
  readonly property bool showPresetName: setting("showPresetName", false) === true

  // ---------- EasyEffects state ----------
  property bool installed: true
  property bool running: false
  property bool bypass: false
  property string loadedOutput: ""
  property string loadedInput: ""
  property var presets: ({ output: [], input: [] })
  property bool busy: false
  property string error: ""      // the backend's own error text
  property string errorKind: ""  // "timeout" | "overflow" from the guard, translated in the binding
  property string errorSource: "" // "status" or "action": a later success only clears its own kind
  // Result of the last import or AutoEQ correction, kept as data and turned
  // into text in a binding so a language switch re-renders it.
  property var noticeData: null
  readonly property string notice: {
    var n = noticeData
    if (!n) return ""
    if (n.kind === "imported")
      return strings.tn("imported", n.count).arg(Commons.I18n.formatNumber(n.count))
        + (n.missing.length > 0 ? " " + strings.t("missingImpulses").arg(n.missing.join(", ")) : "")
    if (n.kind === "autoeqApplied") return strings.t("autoeqApplied").arg(n.preset).arg(n.source)
    return ""
  }

  // ---------- Panel state ----------
  property string tab: "output"
  readonly property var tabPresets: presets[tab] || []
  // EasyEffects keeps reporting a preset as loaded after its file is deleted;
  // only a preset that still exists counts, so delete, save-as, autoload and
  // the EQ never act on a missing file.
  readonly property string tabLoaded: {
    var name = tab === "output" ? loadedOutput : loadedInput
    return tabPresets.indexOf(name) >= 0 ? name : ""
  }
  property var presetData: null
  readonly property var bands: Model.readBands(presetData, tab)
  readonly property var effects: Model.readEffects(presetData, tab)
  property var device: ({ name: "", description: "", route: "", systemDefault: "" })
  // The system default points at EasyEffects' own virtual device while a
  // real one is in use: harmless, but confusing, and it hides the hardware.
  readonly property bool virtualDefault: running && device.name !== "" && device.systemDefault.indexOf("easyeffects_") === 0
  property var autoloadRules: []
  // The preset the current device auto-loads, if any.
  readonly property string autoloadPreset: {
    for (var i = 0; i < autoloadRules.length; i++) {
      var r = autoloadRules[i]
      if (r.device === device.name && r.route === device.route) return String(r.preset || "")
    }
    return ""
  }
  readonly property bool autoloadActive: tabLoaded !== "" && autoloadPreset === tabLoaded
  readonly property bool noMic: tab === "input" && device.name === ""

  property string namingMode: ""   // "" | "create" | "saveAs"
  property string deleteTarget: "" // preset awaiting delete confirmation
  property string renameTarget: "" // preset being renamed in its row
  property string renameText: ""   // what the rename field holds now
  property Item renameField: null  // the field itself, to tell clicks on it from clicks elsewhere
  // No name prompt, rename or delete confirmation is open.
  readonly property bool idle: namingMode === "" && deleteTarget === "" && renameTarget === ""
  // An EQ edit waiting to be written, bound to the preset it was made on so
  // a tab or preset switch inside the debounce window cannot redirect it.
  property var pendingEdit: null
  readonly property var shownBands: pendingEdit && pendingEdit.tab === tab && pendingEdit.name === tabLoaded
    ? pendingEdit.bands : bands
  readonly property bool hasEqualizer: Model.hasEqualizer(presetData, tab)
  property bool cycling: false
  property string cycleCurrent: ""

  // The preset's (first) equalizer; it has its own switch in the EQ header,
  // so the effects list leaves it out.
  readonly property var eqEffect: {
    for (var i = 0; i < effects.length; i++) if (effects[i].base === "equalizer") return effects[i]
    return null
  }
  readonly property var otherEffects: effects.filter(function(e) { return eqEffect === null || e.id !== eqEffect.id })
  // Whether equalizer edits are heard right now.
  readonly property bool eqAudible: running && !bypass && eqEffect !== null && eqEffect.enabled
  readonly property bool showEq: running && tabLoaded !== "" && !noMic

  // ---------- AutoEQ ----------
  property string autoeqQuery: ""
  property var autoeqResults: []
  property string autoeqState: ""   // "" | "loading" | "none" | "offline"
  property int autoeqSeq: 0
  readonly property bool showAutoeq: running && tab === "output"

  // ---------- Keyboard cursor ----------
  // One highlight at a time across sections; the mouse moves it too.
  property bool cursorActive: false
  property string section: "presets"  // presets | search | results | eq | effects | autoload
  property int index: 0
  property int eqBand: -1             // band picked in the EQ section, or -1
  readonly property var sections: {
    // Same order as on screen.
    var list = ["presets"]
    if (showEq && shownBands.length > 0) list.push("eq")
    if (showAutoeq) list.push("search")
    if (showAutoeq && autoeqResults.length > 0) list.push("results")
    if (showEq && otherEffects.length > 0) list.push("effects")
    if (showEq && device.name !== "") list.push("autoload")
    return list
  }

  readonly property color dim: root.bar ? Qt.darker(root.bar.foreground, 1.4) : Qt.darker(Commons.Color.foreground, 1.4)

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("../i18n") }

  // ---------- Backend runner ----------
  Component {
    id: runnerComponent
    Process {
      id: proc
      property var callback: null
      property bool exitedDone: false
      property bool outDone: false
      property bool errDone: false
      property bool done: false
      property int code: 0
      property int deadlineMs: 5000
      // Calls back exactly once and is always destroyed. A timeout, an
      // overflow or a forced finish fails closed: the output is dropped, so
      // callers keep their previous state.
      function finish(force, verdict) {
        if (done || (!force && (!exitedDone || !outDone || !errDone))) return
        done = true
        var errText = verdict ? verdict : String(err.text || "")
        var kind = Model.failureKind(code, errText)
        var failed = force || kind === "timeout" || kind === "overflow"
        var resultCode = force && code === 0 ? -1 : code
        try {
          if (callback) callback(resultCode, failed ? "" : String(out.text || ""), errText.slice(0, 4200))
        } finally {
          if (running) running = false
          proc.destroy()
        }
      }
      stdout: StdioCollector { id: out; waitForEnd: true; onStreamFinished: { proc.outDone = true; proc.finish(false) } }
      stderr: StdioCollector { id: err; waitForEnd: true; onStreamFinished: { proc.errDone = true; proc.finish(false) } }
      onExited: function(exitCode) { proc.code = exitCode; proc.exitedDone = true; proc.finish(false) }
      // Streams normally close with the process; never wait on them forever.
      // (Process takes no child items, so the timer is held in a property.)
      property Timer streamGrace: Timer {
        interval: 2000
        running: proc.exitedDone && !proc.done
        onTriggered: proc.finish(true, "")
      }
      // A last resort on this side too: the guard's deadline plus margin.
      property Timer watchdog: Timer {
        interval: proc.deadlineMs + 6000
        running: !proc.done
        onTriggered: proc.finish(true, "omafx-guard: timeout")
      }
    }
  }

  function run(args, callback) {
    runGuarded([root.backend].concat(args), Model.limitsFor(args), callback)
  }

  function runCommand(command, callback) {
    runGuarded(command, Model.limitsFor(command), callback)
  }

  function runGuarded(command, limits, callback) {
    var guarded = [root.guard, String(limits.seconds), String(limits.bytes)].concat(command)
    var p = null
    try {
      p = runnerComponent.createObject(root, { command: guarded, callback: callback || null,
                                                deadlineMs: limits.seconds * 1000 })
      p.running = true
    } catch (e) {
      if (p) p.destroy()
      if (callback) callback(-1, "", '{"error":"could not start the backend"}')
    }
  }

  // Refresh one resource (key) at a time: skipped while its previous call
  // still runs. The flag clears whatever the callback does.
  function runIfIdle(key, args, callback) {
    if (root.inflight[key]) return
    root.inflight[key] = true
    run(args, function(code, out, err) {
      root.inflight[key] = false
      callback(code, out, err)
    })
  }

  // Records a failed call for the error line: the guard's verdicts by kind
  // (translated in the binding), the backend's own message as text.
  function setFailure(code, err, source) {
    var kind = Model.failureKind(code, err)
    root.errorSource = source || "action"
    root.errorKind = kind === "timeout" || kind === "overflow" ? kind : ""
    root.error = root.errorKind ? "" : (Model.parseError(err) || String(err || "").trim().slice(0, 200))
  }

  function clearFailure(source) {
    if (source && root.errorSource !== source) return
    root.error = ""
    root.errorKind = ""
    root.errorSource = ""
  }

  // Runs a state-changing command, then refreshes everything it may touch.
  // A new action clears the previous notice.
  function act(args, after) {
    root.busy = true
    root.noticeData = null
    run(args, function(code, out, err) {
      root.busy = false
      if (code === 0) clearFailure(); else setFailure(code, err)
      if (after) after(code, out)
      refresh()
    })
  }

  // Each resource keeps its last good state when a call fails or times out.
  function refresh() {
    runIfIdle("status", ["status"], function(code, out, err) {
      if (code !== 0) { if (root.opened) setFailure(code, err, "status"); return }
      clearFailure("status")
      var s = Model.parseStatus(out)
      root.installed = s.installed
      root.running = s.running
      root.bypass = s.bypass
      root.loadedOutput = s.output
      if (!root.cycling) root.cycleCurrent = ""
      root.loadedInput = s.input
      if (root.opened) refreshPreset()
    })
    if (!root.opened) return
    runIfIdle("list", ["list"], function(code, out) { if (code === 0) root.presets = Model.parseList(out) })
    var tab = root.tab
    runIfIdle("device:" + tab, ["device", tab], function(code, out) {
      if (code !== 0 || tab !== root.tab) return
      var d = Model.parseJson(out, {})
      root.device = { name: String(d.name || ""), description: String(d.description || ""),
                      route: String(d.route || ""), systemDefault: String(d.systemDefault || "") }
    })
    runIfIdle("autoload:" + tab, ["autoload", "list", tab], function(code, out) {
      if (code !== 0 || tab !== root.tab) return
      var list = Model.parseJson(out, [])
      root.autoloadRules = Array.isArray(list) ? list.slice(0, 200) : []
    })
  }

  function refreshPreset() {
    var name = root.tabLoaded
    var tab = root.tab
    if (!name || root.pendingEdit) {
      if (!name) root.presetData = null
      return
    }
    runIfIdle("read:" + tab + ":" + name, ["read", tab, name], function(code, out, err) {
      if (name !== root.tabLoaded || tab !== root.tab || root.pendingEdit) return
      if (code === 0) root.presetData = Model.parseJson(out, null)
      else if (Model.failureKind(code, err) === "error" && code > 0) root.presetData = null  // the preset is gone or broken
    })
  }

  // ---------- Actions ----------
  function loadPreset(name) {
    root.deleteTarget = ""
    if (!name || name === root.tabLoaded) return
    act(["load", root.tab, name])
  }

  function loadOutput(name) {
    if (!name) return
    act(["load", "output", name], function(code) {
      if (code === 0) notify(strings.t("presetChanged").arg(name))
    })
  }

  // One step at a time: wheel ticks that arrive while a step is still in
  // flight are dropped, and each step starts from the preset the previous one
  // sent, not from loadedOutput, which lags until the next status poll.
  function cycle(delta) {
    if (root.cycling) return
    root.cycling = true
    var pool = root.scrollAction === "All presets" ? [] : root.favorites
    // The list may be stale while the panel is closed; fetch it first.
    run(["list"], function(code, out) {
      if (code !== 0) { root.cycling = false; return }  // keep the known list
      root.presets = Model.parseList(out)
      var target = Model.cyclePreset(root.presets.output, pool, root.cycleCurrent || root.loadedOutput, delta)
      if (!target) { root.cycling = false; return }
      root.cycleCurrent = target
      act(["load", "output", target], function(c) {
        root.cycling = false
        if (c === 0) notify(strings.t("presetChanged").arg(target))
        else root.cycleCurrent = ""
      })
    })
  }

  function toggleBypass() { act(["bypass", "toggle"]) }
  function startEasyEffects() { act(["start"]) }
  function openApp() { Quickshell.execDetached(["easyeffects"]) }

  function toggleFavorite(name) {
    if (!name) return
    var favs = root.favorites.slice()
    var idx = favs.indexOf(name)
    if (idx >= 0) favs.splice(idx, 1); else favs.push(name)
    root.settings = Object.assign({}, root.settings, { favorites: favs })
    if (root.bar && root.bar.shell) root.bar.shell.updateEntryInline(root.moduleName, root.settings)
  }

  function toggleEffect(effect) {
    if (!effect || !root.tabLoaded) return
    act(["set-effect", root.tab, root.tabLoaded, effect.id, effect.enabled ? "off" : "on"],
        function(code, out) { if (code === 0) root.presetData = Model.parseJson(out, root.presetData) })
  }

  function setBands(next) {
    if (!root.tabLoaded) return
    root.pendingEdit = { tab: root.tab, name: root.tabLoaded, bands: next }
    eqDebounce.restart()
  }

  function flushBands() {
    eqDebounce.stop()
    var edit = root.pendingEdit
    if (!edit) return
    act(["set-eq", edit.tab, edit.name, JSON.stringify(edit.bands)], function(code, out) {
      // A newer edit may have been queued while this one was being written.
      if (root.pendingEdit !== edit) return
      root.pendingEdit = null
      if (code === 0 && edit.tab === root.tab && edit.name === root.tabLoaded)
        root.presetData = Model.parseJson(out, root.presetData)
    })
  }

  function copyBands() {
    return root.shownBands.map(function(b) { return { type: b.type, frequency: b.frequency, gain: b.gain, q: b.q } })
  }

  function resetEq() {
    var next = copyBands()
    for (var i = 0; i < next.length; i++) next[i].gain = 0
    if (next.length > 0) setBands(next)
  }

  function addEqualizer() { setBands(Model.defaultBands()) }

  function nudgeBand(i, delta) {
    var next = copyBands()
    if (i < 0 || i >= next.length) return
    next[i].gain = Math.max(-36, Math.min(36, Model.roundGain(next[i].gain + delta)))
    setBands(next)
  }

  function resetBand(i) {
    var next = copyBands()
    if (i < 0 || i >= next.length || next[i].gain === 0) return
    next[i].gain = 0
    setBands(next)
  }

  function useRealDevice() {
    act(["device", "use", root.tab])
  }

  function toggleAutoload() {
    if (!root.device.name || !root.tabLoaded) return
    if (root.autoloadActive) act(["autoload", "clear", root.tab])
    else act(["autoload", "set", root.tab, root.tabLoaded])
  }

  function nameTaken(name) {
    return root.tabPresets.indexOf(String(name || "").trim()) >= 0
  }

  function startNaming(mode) {
    root.deleteTarget = ""
    root.namingMode = mode
    var f = field("nameField")
    if (!f) return
    f.text = mode === "saveAs" ? root.tabLoaded + " 2" : ""
    f.forceActiveFocus()
    if (mode === "saveAs") f.selectAll()
  }

  function submitName(name) {
    name = String(name || "").trim()
    if (!name) { root.namingMode = ""; focusPanel(); return }
    if (nameTaken(name)) return
    var mode = root.namingMode
    root.namingMode = ""
    focusPanel()
    var args = mode === "saveAs" ? ["save-as", root.tab, root.tabLoaded, name] : ["create", root.tab, name]
    act(args, function(code) { if (code === 0) root.act(["load", root.tab, name]) })
  }

  function cancelNaming() {
    root.namingMode = ""
    focusPanel()
  }

  function askDelete(name) {
    if (!name) return
    root.namingMode = ""
    root.renameTarget = ""
    root.deleteTarget = name
  }

  function startRename(name) {
    if (!name) return
    root.namingMode = ""
    root.deleteTarget = ""
    root.renameTarget = name
  }

  function cancelRename() {
    root.renameTarget = ""
    focusPanel()
  }

  // Any press inside the panel that is not on the field being edited ends a
  // rename (saving it) and takes focus out of the search field, so a click
  // on empty space never leaves the panel stuck in a text field.
  function panelPressed(scenePos) {
    if (root.renameTarget !== "" && !inside(root.renameField, scenePos)) finishRename(root.renameText)
    var search = field("searchField")
    if (search && search.activeFocus && !inside(search, scenePos)) focusPanel()
  }

  function inside(item, scenePos) {
    if (!item || !item.visible) return false
    var p = item.mapFromItem(null, scenePos.x, scenePos.y)
    return p.x >= 0 && p.y >= 0 && p.x <= item.width && p.y <= item.height
  }

  function finishRename(text) {
    var name = String(text || "").trim()
    if (!name || name === root.renameTarget || nameTaken(name)) cancelRename()
    else submitRename(name)
  }

  function submitRename(text) {
    var old = root.renameTarget
    var name = String(text || "").trim()
    if (!old) return
    if (!name || name === old) { cancelRename(); return }
    if (nameTaken(name)) return
    var tab = root.tab
    root.renameTarget = ""
    focusPanel()
    act(["rename", tab, old, name], function(code) {
      if (code !== 0 || tab !== "output") return
      // The favorite follows the preset to its new name.
      var favs = root.favorites.slice()
      var i = favs.indexOf(old)
      if (i < 0) return
      favs[i] = name
      root.settings = Object.assign({}, root.settings, { favorites: favs })
      if (root.bar && root.bar.shell) root.bar.shell.updateEntryInline(root.moduleName, root.settings)
    })
  }

  function confirmDelete() {
    var name = root.deleteTarget
    var tab = root.tab
    root.deleteTarget = ""
    if (!name) return
    act(["delete", tab, name], function(code) {
      if (code !== 0) return
      if (tab === "output" && root.favorites.indexOf(name) >= 0) root.toggleFavorite(name)
      // Rows shift after a delete; park the cursor rather than land on a
      // different preset.
      root.cursorActive = false
      if (tab === root.tab && name === root.tabLoaded) root.presetData = null
    })
  }

  // Opens the desktop file chooser, then copies the picked presets in. Each
  // file says whether it is an output or an input preset.
  function importPresets() {
    root.noticeData = null
    root.resetModes()
    runCommand(["omarchy-file-select", "--title", strings.t("importTitle"), "--multiple", "--extensions", "json"],
               function(code, out) {
      if (code !== 0) return  // nothing picked, or no chooser
      var paths = String(out).split("\n").filter(function(p) { return p.length > 0 && p.length < 4096 }).slice(0, 50)
      if (paths.length === 0) return
      act(["import"].concat(paths), function(c, o) {
        if (c !== 0) return
        var result = Model.parseJson(o, {})
        var imported = Array.isArray(result.imported) ? result.imported : []
        if (imported.length === 0) return
        var missing = []
        for (var i = 0; i < imported.length; i++) {
          var m = Array.isArray(imported[i].missingImpulses) ? imported[i].missingImpulses : []
          for (var j = 0; j < m.length && missing.length < 10; j++) missing.push(Model.cleanName(m[j]))
        }
        var type = imported[0].type === "input" ? "input" : "output"
        if (type !== root.tab) root.switchTab(type)
        root.noticeData = { kind: "imported", count: imported.length, missing: missing }
      })
    })
  }

  // ---------- AutoEQ ----------
  function searchAutoeq() {
    var q = root.autoeqQuery.trim()
    var seq = ++root.autoeqSeq
    if (q.length < 2) { root.autoeqResults = []; root.autoeqState = ""; return }
    // One search at a time; a query typed meanwhile runs right after.
    if (root.inflight.autoeq) { searchDebounce.restart(); return }
    root.autoeqState = "loading"
    runIfIdle("autoeq", ["autoeq", "search", q], function(code, out) {
      if (seq !== root.autoeqSeq) return  // a newer search is under way
      if (code !== 0) { root.autoeqResults = []; root.autoeqState = "offline"; return }
      root.autoeqResults = Model.parseAutoeq(out)
      root.autoeqState = root.autoeqResults.length === 0 ? "none" : ""
    })
  }

  // The backend creates the correction's preset, or loads it when this
  // measurement was applied before.
  function applyAutoeq(entry) {
    if (!entry) return
    act(["autoeq", "apply", entry.path], function(code, out) {
      if (code !== 0) return
      clearSearch()
      focusPanel()
      var r = Model.parseJson(out, {})
      if (r.existed !== true)
        root.noticeData = { kind: "autoeqApplied", preset: Model.cleanName(r.preset), source: Model.cleanName(r.source) }
    })
  }

  function clearSearch() {
    var f = field("searchField")
    if (f) f.text = ""
    root.autoeqResults = []
    root.autoeqState = ""
  }

  function notify(message) {
    if (!root.notifyOnChange || root.opened) return
    Quickshell.execDetached(["notify-send", "-a", "Omafx", "-t", "1500", "-h", "string:x-canonical-private-synchronous:omafx",
                             strings.t("title"), Model.escapeMarkup(message)])
  }

  function switchTab(next) {
    if (next === root.tab) return
    if (eqDebounce.running) flushBands()
    root.tab = next
    root.presetData = null
    // The other tab's device and rules are wrong here until refresh answers.
    root.device = { name: "", description: "", route: "", systemDefault: "" }
    root.autoloadRules = []
    root.cursorActive = false
    root.section = "presets"
    root.index = 0
    root.eqBand = -1
    resetModes()
    focusPanel()  // a hidden search or name field must not keep the keys
    refresh()
  }

  function resetModes() {
    root.namingMode = ""
    root.deleteTarget = ""
    root.renameTarget = ""
  }

  function focusPanel() {
    if (panel.loadedContent) panel.loadedContent.forceActiveFocus()
  }

  function field(name) {
    return panel.loadedContent ? panel.loadedContent[name] : null
  }

  // ---------- Keyboard navigation ----------
  function sectionLength(name) {
    switch (name) {
      case "presets": return root.tabPresets.length
      case "results": return root.autoeqResults.length
      case "effects": return root.otherEffects.length
      case "search": case "eq": case "autoload": return 1
    }
    return 0
  }

  function enterSection(name, fromBelow) {
    root.section = name
    root.index = fromBelow ? Math.max(0, sectionLength(name) - 1) : 0
    root.eqBand = -1
    var f = field("searchField")
    if (name === "search" && f) f.forceActiveFocus()
    else focusPanel()
  }

  function step(dy) {
    var len = sectionLength(root.section)
    var next = root.index + dy
    if (next >= 0 && next < len) { root.index = next; return }
    var at = root.sections.indexOf(root.section)
    var target = root.sections[at + (dy > 0 ? 1 : -1)]
    if (target !== undefined) enterSection(target, dy < 0)
  }

  function moveCursor(dx, dy) {
    // Moving away from the preset being confirmed cancels the confirmation,
    // so Enter never deletes something other than what the cursor shows.
    root.deleteTarget = ""
    if (!root.cursorActive || root.sections.indexOf(root.section) < 0) {
      root.cursorActive = true
      root.section = "presets"
      root.index = Math.max(0, root.tabPresets.indexOf(root.tabLoaded))
      root.eqBand = -1
      return
    }
    if (root.section === "eq") {
      var n = root.shownBands.length
      if (dx !== 0 && n > 0) { root.eqBand = root.eqBand < 0 ? (dx > 0 ? 0 : n - 1) : Math.max(0, Math.min(n - 1, root.eqBand + dx)); return }
      if (dy !== 0 && root.eqBand >= 0) { nudgeBand(root.eqBand, dy > 0 ? -0.5 : 0.5); return }
    }
    if (dx !== 0) { switchTab(dx > 0 ? "input" : "output"); return }
    if (dy !== 0) step(dy)
  }

  function activate() {
    if (!root.cursorActive) return
    switch (root.section) {
      case "presets":
        if (root.deleteTarget !== "") confirmDelete()
        else loadPreset(root.tabPresets[root.index])
        break
      case "results": applyAutoeq(root.autoeqResults[root.index]); break
      case "eq": root.eqBand = root.eqBand < 0 ? 0 : -1; break
      case "effects": toggleEffect(root.otherEffects[root.index]); break
      case "autoload": toggleAutoload(); break
    }
  }

  function handleEscape() {
    if (root.deleteTarget !== "") { root.deleteTarget = ""; return }
    if (root.section === "eq" && root.eqBand >= 0) { root.eqBand = -1; return }
    root.close()
  }

  function hoverRow(name, i) {
    // Pointing at another row cancels a pending delete, as moving the
    // keyboard cursor does.
    if (root.deleteTarget !== "" && (name !== "presets" || root.tabPresets[i] !== root.deleteTarget))
      root.deleteTarget = ""
    root.cursorActive = true
    root.section = name
    root.index = i
    if (name !== "eq") root.eqBand = -1
  }

  function hasCursor(name, i) {
    return root.cursorActive && root.section === name && root.index === i
  }

  // Keeps the cursor row inside the scrolled panel.
  function reveal(item) {
    if (!item || !panel.loadedContent) return
    var flick = panel.loadedContent.scrollFlick
    if (!flick) return
    var p = item.mapToItem(flick.contentItem, 0, 0)
    if (p.y < flick.contentY) flick.contentY = p.y
    else if (p.y + item.height > flick.contentY + flick.height) flick.contentY = p.y + item.height - flick.height
  }

  // ---------- IPC: omarchy-shell io.github.ryanbromati.omafx <method> ----------
  ShellIpc {
    target: "io.github.ryanbromati.omafx"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function next(): void { root.cycle(1) }
    function prev(): void { root.cycle(-1) }
    function set(name: string): void { root.loadOutput(name) }
    function bypassToggle(): void { root.toggleBypass() }
  }

  Timer { id: eqDebounce; interval: 250; onTriggered: root.flushBands() }
  Timer { id: searchDebounce; interval: 300; onTriggered: root.searchAutoeq() }
  // Cheap status poll so the icon follows changes made elsewhere; faster
  // while the panel is open.
  Timer { interval: root.opened ? 3000 : 10000; running: true; repeat: true; triggeredOnStart: true; onTriggered: root.refresh() }

  // Every opening starts clean: no stale notice, search or text focus, so
  // the first keys move the cursor.
  onOpenedChanged: {
    // Closing the panel (a click outside) ends a rename like any other blur.
    if (!opened && root.renameTarget !== "") finishRename(root.renameText)
    if (opened) {
      root.tab = "output"
      root.cursorActive = false
      root.section = "presets"
      root.eqBand = -1
      root.noticeData = null
      clearFailure()
      resetModes()
      clearSearch()
      focusPanel()
      refresh()
    }
  }
  onTabLoadedChanged: {
    if (eqDebounce.running) flushBands()
    root.eqBand = -1
    if (opened) refreshPreset()
  }
  onSectionsChanged: if (root.cursorActive && root.sections.indexOf(root.section) < 0) root.cursorActive = false

  // ---------- Bar icon ----------
  readonly property string iconGlyph: !root.running ? "\u{F066A}" : (root.bypass ? "\u{F0EA3}" : "\u{F0EA2}")
  readonly property string tooltip: {
    if (!root.installed) return strings.t("notInstalled")
    if (!root.running) return strings.t("notRunning")
    var lines = [strings.t("tooltip").arg(strings.t("output")).arg(root.loadedOutput || strings.t("none")),
                 strings.t("tooltip").arg(strings.t("input")).arg(root.loadedInput || strings.t("none"))]
    return root.bypass ? strings.t("tooltipBypass").arg(lines.join("\n")) : lines.join("\n")
  }
  readonly property string stateWord: !root.installed ? strings.t("stateMissing")
    : !root.running ? strings.t("stateStopped")
    : root.bypass ? strings.t("stateBypassed") : strings.t("stateOn")

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.iconGlyph
    dimmed: !root.running || root.bypass
    labelText: root.showPresetName && root.running && !vertical ? root.loadedOutput : ""
    slotSize: Style.bar.iconSlot * (labelText !== "" ? Math.min(6, 1 + labelText.length * 0.45) : 1)
    tooltipText: root.opened ? "" : root.tooltip
    onPressed: function(b) {
      if (b === Qt.MiddleButton) root.toggleBypass()
      else if (b === Qt.RightButton) root.openApp()
      else root.toggle()
    }
    onWheelMoved: function(delta) {
      if (root.scrollAction !== "Nothing" && root.running) root.cycle(delta > 0 ? -1 : 1)
    }
  }

  // ---------- Panel ----------
  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(640))

    content: PanelKeyCatcher {
      id: keys
      property alias scrollFlick: scrollArea.contentItem
      // Reached from the root's functions, which cannot see ids in here.
      property alias nameField: nameField
      property alias searchField: searchField
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      blocked: nameField.activeFocus || searchField.activeFocus || root.renameTarget !== ""
      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      onActivateRequested: root.activate()
      onCloseRequested: root.handleEscape()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onDeleteRequested: if (root.cursorActive && root.section === "presets") root.askDelete(root.tabPresets[root.index])
      onTextKey: function(t) {
        if (t === "b") root.toggleBypass()
        else if (t === "f" && root.tab === "output" && root.cursorActive && root.section === "presets") root.toggleFavorite(root.tabPresets[root.index])
        else if (t === "/" && root.showAutoeq) { root.cursorActive = true; root.enterSection("search", false) }
        else if (t === "r" && root.cursorActive && root.section === "presets") root.startRename(root.tabPresets[root.index])
        else if (t === "0" && root.section === "eq" && root.eqBand >= 0) root.resetBand(root.eqBand)
      }

      ScrollView {
        id: scrollArea
        anchors.fill: parent
        clip: true
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        ScrollBar.vertical.policy: column.implicitHeight > height ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
        Binding {
          target: scrollArea.contentItem
          property: "interactive"
          value: column.implicitHeight > scrollArea.height
        }

        Column {
          id: column
          width: scrollArea.availableWidth
          spacing: Style.space(12)

          // Watches presses without taking them: buttons and rows still work.
          PointHandler {
            id: pressWatch
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            onActiveChanged: if (active) root.panelPressed(pressWatch.point.scenePosition)
          }

          // ---------- Hero: loaded preset · state · bypass ----------
          PanelHero {
            width: parent.width
            title: root.running ? (root.tabLoaded || strings.t("noPreset")) : strings.t("title")
            meta: strings.t("heroMeta").arg(root.stateWord).toUpperCase()
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            iconOpacity: root.running && !root.bypass ? 1 : 0.5
            iconComponent: Text {
              textFormat: Text.PlainText
              text: root.iconGlyph
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.display
            }
            trailingControl: Item {
              visible: root.running
              implicitWidth: bypassSwitch.implicitWidth
              implicitHeight: bypassSwitch.implicitHeight
              property bool hovered: false
              ToggleSwitch {
                id: bypassSwitch
                anchors.centerIn: parent
                checked: !root.bypass
                busy: root.busy
                foreground: root.bar.foreground
                onToggled: root.toggleBypass()
                onHovered: function(h) { parent.hovered = h }
              }
              PanelToolTip {
                visible: parent.hovered
                text: strings.t("bypassTip")
                fontFamily: root.bar.fontFamily
              }
            }
          }

          PlainText {
            visible: root.error !== "" || root.errorKind !== ""
            text: root.errorKind === "timeout" ? strings.t("errTimeout")
              : root.errorKind === "overflow" ? strings.t("errOverflow")
              : strings.t("error").arg(root.error)
            color: root.bar.urgent
            font.pixelSize: Style.font.caption
            width: parent.width
            wrapMode: Text.Wrap
          }

          PlainText {
            visible: root.notice !== ""
            text: root.notice
            color: root.dim
            font.pixelSize: Style.font.caption
            width: parent.width
            wrapMode: Text.Wrap
          }

          // ---------- Not installed / not running ----------
          PlainText {
            visible: !root.installed
            text: strings.t("installHint")
            color: root.dim
            font.pixelSize: Style.font.bodySmall
            width: parent.width
            wrapMode: Text.Wrap
          }
          Row {
            visible: root.installed && !root.running
            spacing: Style.space(6)
            Button {
              text: strings.t("start")
              bordered: true
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.bodySmall
              onClicked: root.startEasyEffects()
            }
            Button {
              text: strings.t("openApp")
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.bodySmall
              onClicked: root.openApp()
            }
          }

          // ---------- Running ----------
          Column {
            visible: root.running
            width: parent.width
            spacing: Style.space(12)

            ButtonGroup {
              width: parent.width
              options: [{ value: "output", label: strings.t("output") }, { value: "input", label: strings.t("input") }]
              value: root.tab
              focusable: false
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.bodySmall
              onChanged: function(v) { root.switchTab(v) }
            }

            // Where the processed sound goes (or comes from), and a nudge
            // when the system default is EasyEffects' own virtual device.
            PlainText {
              visible: root.device.name !== ""
              text: strings.t(root.tab === "output" ? "playingThrough" : "recordingFrom").arg(root.device.description)
              color: root.dim
              font.pixelSize: Style.font.caption
              width: parent.width
              elide: Text.ElideRight
            }
            Column {
              visible: root.virtualDefault
              width: parent.width
              spacing: Style.space(4)
              PlainText {
                text: strings.t(root.tab === "output" ? "virtualDefaultOutput" : "virtualDefaultInput")
                color: root.dim
                font.pixelSize: Style.font.caption
                width: parent.width
                wrapMode: Text.Wrap
              }
              Button {
                text: strings.t("useDevice").arg(root.device.description)
                bordered: true
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.caption
                onClicked: root.useRealDevice()
              }
            }

            // ---------- Presets ----------
            Column {
              width: parent.width
              spacing: Style.space(4)

              PanelSectionHeader {
                text: strings.t("presets")
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
              }

              PlainText {
                visible: root.noMic
                text: strings.t("noMic")
                color: root.dim
                font.pixelSize: Style.font.bodySmall
              }
              PlainText {
                visible: root.tabPresets.length === 0
                text: strings.t(root.tab === "output" ? "noOutputPresets" : "noInputPresets")
                color: root.dim
                font.pixelSize: Style.font.bodySmall
              }

              Flickable {
                id: presetFlick
                visible: root.tabPresets.length > 0
                width: parent.width
                readonly property real rowHeight: Style.spacing.controlHeight
                height: Math.min(presetColumn.implicitHeight, rowHeight * 5 + presetColumn.spacing * 4)
                contentHeight: presetColumn.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                interactive: contentHeight > height

                Column {
                  id: presetColumn
                  width: presetFlick.width
                  spacing: Style.space(2)

                  Repeater {
                    model: root.tabPresets
                    PresetRow { list: presetColumn; flick: presetFlick }
                  }
                }
              }

              // Actions, or the name prompt in their place.
              Row {
                visible: root.namingMode === ""
                spacing: Style.space(6)
                Button {
                  text: strings.t("createPreset")
                  iconText: "\u{F0415}"
                  foreground: root.bar.foreground
                  fontFamily: root.bar.fontFamily
                  fontSize: Style.font.bodySmall
                  onClicked: root.startNaming("create")
                }
                Button {
                  visible: root.tabLoaded !== ""
                  text: strings.t("saveAs")
                  iconText: "\u{F0818}"
                  foreground: root.bar.foreground
                  fontFamily: root.bar.fontFamily
                  fontSize: Style.font.bodySmall
                  onClicked: root.startNaming("saveAs")
                }
                Button {
                  text: strings.t("import")
                  iconText: "\u{F0552}"
                  tooltipText: strings.t("importHint")
                  foreground: root.bar.foreground
                  fontFamily: root.bar.fontFamily
                  fontSize: Style.font.bodySmall
                  onClicked: root.importPresets()
                }
              }

              Item {
                visible: root.namingMode !== ""
                width: parent.width
                implicitHeight: Math.max(nameField.implicitHeight, saveButton.implicitHeight)

                TextField {
                  id: nameField
                  anchors.left: parent.left
                  anchors.right: cancelButton.left
                  anchors.rightMargin: Style.space(6)
                  anchors.verticalCenter: parent.verticalCenter
                  placeholderText: strings.t("newPresetName")
                  foreground: root.bar.foreground
                  maximumLength: 100
                  onAccepted: root.submitName(text)
                  Keys.onEscapePressed: root.cancelNaming()
                }
                Button {
                  id: cancelButton
                  anchors.right: saveButton.left
                  anchors.rightMargin: Style.space(6)
                  anchors.verticalCenter: parent.verticalCenter
                  text: strings.t("cancel")
                  foreground: root.bar.foreground
                  fontFamily: root.bar.fontFamily
                  fontSize: Style.font.bodySmall
                  onClicked: root.cancelNaming()
                }
                Button {
                  id: saveButton
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  text: strings.t("save")
                  bordered: true
                  enabled: nameField.text.trim() !== "" && !root.nameTaken(nameField.text)
                  foreground: root.bar.foreground
                  fontFamily: root.bar.fontFamily
                  fontSize: Style.font.bodySmall
                  onClicked: root.submitName(nameField.text)
                }
              }
              PlainText {
                visible: root.namingMode !== "" && root.nameTaken(nameField.text)
                text: strings.t("nameTaken")
                color: root.bar.urgent
                font.pixelSize: Style.font.caption
              }
            }

            // ---------- Equalizer ----------
            PanelSeparator { visible: root.showEq; foreground: root.bar.foreground }

            Column {
              visible: root.showEq
              width: parent.width
              spacing: Style.space(6)

              // Title, live readout, reset and the equalizer's own switch.
              CursorSurface {
                id: eqHeader
                width: parent.width
                implicitHeight: eqHeaderRow.implicitHeight + Style.space(6)
                hasCursor: root.cursorActive && root.section === "eq" && root.eqBand < 0
                foreground: root.bar.foreground
                onHasCursorChanged: if (hasCursor) root.reveal(eqHeader)

                Item {
                  id: eqHeaderRow
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  anchors.leftMargin: Style.space(4)
                  anchors.rightMargin: Style.space(4)
                  implicitHeight: Math.max(eqTitle.implicitHeight, eqSwitch.implicitHeight)

                  PanelSectionHeader {
                    id: eqTitle
                    text: strings.t("equalizer")
                    foreground: root.bar.foreground
                    fontFamily: root.bar.fontFamily
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  PlainText {
                    visible: root.shownBands.length > 0
                    text: curve.activeBand
                      ? strings.t("eqReadout").arg(Model.formatFrequencyUnit(curve.activeBand.frequency, Commons.I18n.formatNumber))
                          .arg(Model.formatGain(curve.activeBand.gain, Commons.I18n.formatNumber))
                      : strings.t("eqHelp")
                    color: root.dim
                    font.pixelSize: Style.font.caption
                    horizontalAlignment: Text.AlignRight
                    elide: Text.ElideRight
                    anchors.left: eqTitle.right
                    anchors.leftMargin: Style.space(8)
                    anchors.right: resetButton.left
                    anchors.rightMargin: Style.space(4)
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  PanelActionButton {
                    id: resetButton
                    visible: root.shownBands.length > 0
                    iconText: "\u{F099B}"
                    tooltipText: strings.t("resetEq")
                    foreground: root.bar.foreground
                    fontFamily: root.bar.fontFamily
                    anchors.right: eqSwitch.left
                    anchors.rightMargin: Style.space(6)
                    anchors.verticalCenter: parent.verticalCenter
                    onClicked: root.resetEq()
                  }
                  ToggleSwitch {
                    id: eqSwitch
                    visible: root.eqEffect !== null
                    checked: root.eqEffect !== null && root.eqEffect.enabled
                    busy: root.busy
                    foreground: root.bar.foreground
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    onToggled: root.toggleEffect(root.eqEffect)
                  }
                }
              }

              Row {
                visible: root.bypass && root.shownBands.length > 0
                spacing: Style.space(8)
                PlainText {
                  text: strings.t("bypassNotice")
                  color: root.dim
                  font.pixelSize: Style.font.caption
                  anchors.verticalCenter: parent.verticalCenter
                }
                Button {
                  text: strings.t("turnOn")
                  bordered: true
                  foreground: root.bar.foreground
                  fontFamily: root.bar.fontFamily
                  fontSize: Style.font.caption
                  anchors.verticalCenter: parent.verticalCenter
                  onClicked: root.toggleBypass()
                }
              }

              EqCurve {
                id: curve
                visible: root.shownBands.length > 0
                width: parent.width
                height: Style.space(120)
                bands: root.shownBands
                muted: !root.eqAudible
                cursorIndex: root.section === "eq" ? root.eqBand : -1
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                onEdited: function(next) { root.setBands(next) }
              }

              PlainText {
                visible: root.hasEqualizer && root.shownBands.length === 0
                text: strings.t("eqUnsupported")
                color: root.dim
                font.pixelSize: Style.font.bodySmall
                width: parent.width
                wrapMode: Text.Wrap
              }
              Button {
                visible: !root.hasEqualizer && root.shownBands.length === 0
                text: strings.t("addEqualizer")
                iconText: "\u{F0415}"
                bordered: true
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.bodySmall
                onClicked: root.addEqualizer()
              }
            }

            // ---------- AutoEQ headphone correction ----------
            Column {
              visible: root.showAutoeq
              width: parent.width
              spacing: Style.space(4)

              TextField {
                id: searchField
                width: parent.width
                placeholderText: strings.t("autoeqSearch")
                foreground: root.bar.foreground
                maximumLength: 100
                leftPadding: Style.space(26)
                onTextChanged: {
                  root.autoeqQuery = text
                  searchDebounce.restart()
                }
                onActiveFocusChanged: if (activeFocus) { root.cursorActive = true; root.section = "search"; root.index = 0 }
                onAccepted: if (root.autoeqResults.length > 0) root.applyAutoeq(root.autoeqResults[0])
                Keys.onDownPressed: {
                  if (root.autoeqResults.length > 0) root.enterSection("results", false)
                  else root.step(1)
                }
                Keys.onUpPressed: root.step(-1)
                Keys.onEscapePressed: {
                  if (text !== "") root.clearSearch()
                  else root.focusPanel()
                }

                Text {
                  textFormat: Text.PlainText
                  text: "\u{F0349}"
                  color: root.dim
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.body
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                }
              }

              PlainText {
                visible: root.autoeqState !== ""
                text: root.autoeqState === "loading" ? strings.t("autoeqLoading")
                  : root.autoeqState === "offline" ? strings.t("autoeqOffline")
                  : strings.t("autoeqNoMatch").arg(root.autoeqQuery.trim())
                color: root.dim
                font.pixelSize: Style.font.caption
                width: parent.width
                elide: Text.ElideRight
              }

              Repeater {
                model: root.autoeqResults
                ResultRow {}
              }

              PlainText {
                visible: root.autoeqResults.length > 0 || root.autoeqState !== ""
                text: strings.t("autoeqCredit")
                color: root.dim
                font.pixelSize: Style.font.caption
                width: parent.width
                wrapMode: Text.Wrap
              }
            }

            // ---------- Effects chain ----------
            Column {
              visible: root.showEq && root.otherEffects.length > 0
              width: parent.width
              spacing: Style.space(2)

              PanelSectionHeader {
                text: strings.t("effects")
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
              }
              Repeater {
                model: root.otherEffects
                EffectRow {}
              }
            }

            // ---------- Auto-load on this device ----------
            PanelSeparator { visible: root.showEq && root.device.name !== ""; foreground: root.bar.foreground }

            CursorSurface {
              id: autoloadRow
              visible: root.showEq && root.device.name !== ""
              width: parent.width
              implicitHeight: autoloadContent.implicitHeight + Style.space(8)
              hasCursor: root.hasCursor("autoload", 0)
              foreground: root.bar.foreground
              onHasCursorChanged: if (hasCursor) root.reveal(autoloadRow)

              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onContainsMouseChanged: if (containsMouse) root.hoverRow("autoload", 0)
                onClicked: root.toggleAutoload()
              }

              Item {
                id: autoloadContent
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Style.space(8)
                anchors.rightMargin: Style.space(8)
                implicitHeight: Math.max(autoloadLabels.implicitHeight, autoloadSwitch.implicitHeight)

                Column {
                  id: autoloadLabels
                  anchors.left: parent.left
                  anchors.right: autoloadSwitch.left
                  anchors.rightMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(1)
                  PlainText {
                    text: strings.t("autoload")
                    font.pixelSize: Style.font.bodySmall
                    width: parent.width
                    elide: Text.ElideRight
                  }
                  PlainText {
                    text: root.device.description + (root.device.route ? " · " + root.device.route : "")
                    color: root.dim
                    font.pixelSize: Style.font.caption
                    width: parent.width
                    elide: Text.ElideRight
                  }
                }
                ToggleSwitch {
                  id: autoloadSwitch
                  checked: root.autoloadActive
                  busy: root.busy
                  foreground: root.bar.foreground
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  onToggled: root.toggleAutoload()
                }
              }
            }
          }
        }
      }
    }
  }

  // ---------- Rows ----------
  component PresetRow: CursorSurface {
    id: row
    required property var modelData
    required property int index
    property Item list: null
    property Flickable flick: null
    readonly property string name: modelData
    readonly property bool loaded: name === root.tabLoaded
    readonly property bool favorite: root.favorites.indexOf(name) >= 0
    readonly property bool hot: rowMouse.containsMouse || hasCursor
    readonly property bool confirming: root.deleteTarget === name
    readonly property bool renaming: root.renameTarget === name

    width: list ? list.width : 0
    // A fixed height keeps the list's five-row cap exact.
    implicitHeight: Style.spacing.controlHeight
    // While confirming, the row drops its cursor chrome for a soft alert
    // tint, so no border sits beside the buttons.
    hasCursor: !confirming && root.hasCursor("presets", index)
    current: loaded && !confirming
    foreground: root.bar.foreground
    color: confirming ? Qt.rgba(root.bar.urgent.r, root.bar.urgent.g, root.bar.urgent.b, 0.12)
      : (hasCursor ? fill : (current ? currentFill : "transparent"))
    borderSpec: confirming ? Border.none()
      : (hasCursor ? Border.controlSpec("hover-cursor", foreground, accent)
        : (current ? Border.controlSpec("selected", foreground, accent) : Border.none()))
    onHasCursorChanged: if (hasCursor && list && flick) {
      var p = row.mapToItem(list, 0, 0)
      if (p.y < flick.contentY) flick.contentY = p.y
      else if (p.y + row.height > flick.contentY + flick.height) flick.contentY = p.y + row.height - flick.height
      root.reveal(flick)
    }

    MouseArea {
      id: rowMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onContainsMouseChanged: if (containsMouse && !row.confirming && !row.renaming) root.hoverRow("presets", row.index)
      onClicked: if (!row.confirming && !row.renaming) root.loadPreset(row.name)
      onDoubleClicked: if (!row.confirming) root.startRename(row.name)
    }

    // Inline rename: the name becomes an editable field in place.
    TextField {
      id: renameField
      visible: row.renaming
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(4)
      anchors.rightMargin: Style.space(4)
      verticalPadding: Style.space(2)
      foreground: root.bar.foreground
      maximumLength: 100
      onVisibleChanged: if (visible) { root.renameField = renameField; text = row.name; forceActiveFocus(); selectAll() }
      onTextChanged: if (row.renaming) root.renameText = text
      onAccepted: root.submitRename(text)
      Keys.onEscapePressed: root.cancelRename()
      // Clicking elsewhere ends the rename and keeps the new name; a name
      // that cannot be saved just closes the field, so it never traps focus.
      onActiveFocusChanged: if (!activeFocus && row.renaming) root.finishRename(text)
    }
    PlainText {
      visible: row.renaming && renameField.text.trim() !== row.name && root.nameTaken(renameField.text)
      text: strings.t("nameTaken")
      color: root.bar.urgent
      font.pixelSize: Style.font.caption
      anchors.right: renameField.right
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
    }

    Item {
      id: rowContent
      visible: !row.confirming && !row.renaming
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(4)
      implicitHeight: Math.max(nameText.implicitHeight, trash.implicitHeight)

      Text {
        id: loadedGlyph
        textFormat: Text.PlainText
        text: row.loaded ? "\u{F0EA2}" : ""
        width: Style.space(18)
        color: Commons.Color.accent
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.bodySmall
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
      }
      PlainText {
        id: nameText
        text: row.name
        font.pixelSize: Style.font.bodySmall
        font.bold: row.loaded
        elide: Text.ElideRight
        anchors.left: loadedGlyph.right
        anchors.right: linkGlyph.left
        anchors.rightMargin: Style.space(4)
        anchors.verticalCenter: parent.verticalCenter
      }
      Text {
        id: linkGlyph
        textFormat: Text.PlainText
        visible: root.autoloadPreset === row.name
        text: visible ? "\u{F0339}" : ""
        color: root.dim
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.bodySmall
        anchors.right: star.left
        anchors.rightMargin: Style.space(4)
        anchors.verticalCenter: parent.verticalCenter
      }
      PanelActionButton {
        id: star
        visible: root.tab === "output" && (row.favorite || row.hot)
        width: visible ? implicitWidth : 0
        iconText: row.favorite ? "\u{F04CE}" : "\u{F04D2}"
        tooltipText: strings.t("favorite")
        foreground: row.favorite ? root.bar.foreground : root.dim
        fontFamily: root.bar.fontFamily
        anchors.right: trash.left
        anchors.rightMargin: Style.space(2)
        anchors.verticalCenter: parent.verticalCenter
        onClicked: root.toggleFavorite(row.name)
      }
      PanelActionButton {
        id: trash
        visible: row.hot
        width: visible ? implicitWidth : 0
        iconText: "\u{F09E7}"
        tooltipText: strings.t("deleteHint")
        foreground: root.dim
        hoverColor: root.bar.urgent
        fontFamily: root.bar.fontFamily
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        onClicked: root.askDelete(row.name)
      }
    }

    // Inline confirmation in place of the row; the destructive button last.
    Item {
      visible: row.confirming
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      implicitHeight: Math.max(confirmText.implicitHeight, confirmButtons.implicitHeight)

      PlainText {
        id: confirmText
        text: strings.t("deleteConfirm").arg(row.name)
        font.pixelSize: Style.font.caption
        elide: Text.ElideMiddle
        anchors.left: parent.left
        anchors.right: confirmButtons.left
        anchors.rightMargin: Style.space(6)
        anchors.verticalCenter: parent.verticalCenter
      }
      // Text actions without borders, sized to the row; the destructive one
      // last and in the alert color.
      Row {
        id: confirmButtons
        spacing: Style.space(12)
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        TextAction {
          text: strings.t("cancel")
          color: root.dim
          onClicked: root.deleteTarget = ""
        }
        TextAction {
          text: strings.t("delete")
          color: root.bar.urgent
          font.bold: true
          onClicked: root.confirmDelete()
        }
      }
    }
  }

  component ResultRow: CursorSurface {
    id: result
    required property var modelData
    required property int index
    readonly property string presetName: modelData.preset
    readonly property bool have: root.presets.output.indexOf(presetName) >= 0
    readonly property bool isLoaded: presetName === root.loadedOutput

    width: parent ? parent.width : 0
    implicitHeight: resultContent.implicitHeight + Style.space(8)
    hasCursor: root.hasCursor("results", index)
    current: isLoaded
    foreground: root.bar.foreground
    onHasCursorChanged: if (hasCursor) root.reveal(result)

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onContainsMouseChanged: if (containsMouse) root.hoverRow("results", result.index)
      onClicked: root.applyAutoeq(result.modelData)
    }

    Item {
      id: resultContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      implicitHeight: resultName.implicitHeight

      PlainText {
        id: resultName
        text: result.modelData.name
        font.pixelSize: Style.font.bodySmall
        elide: Text.ElideRight
        anchors.left: parent.left
        anchors.right: resultMeta.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
      }
      PlainText {
        id: resultMeta
        readonly property string measuredBy: result.modelData.source + (result.modelData.rig ? " " + result.modelData.rig : "")
        text: !result.have ? measuredBy
          : strings.t(result.isLoaded ? "resultLoaded" : "resultLoad").arg(measuredBy)
        color: root.dim
        font.pixelSize: Style.font.caption
        width: Math.min(implicitWidth, resultContent.width * 0.5)
        elide: Text.ElideLeft
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
      }
    }
  }

  component EffectRow: CursorSurface {
    id: effect
    required property var modelData
    required property int index

    width: parent ? parent.width : 0
    implicitHeight: Math.max(effectName.implicitHeight, effectSwitch.implicitHeight) + Style.space(6)
    hasCursor: root.hasCursor("effects", index)
    foreground: root.bar.foreground
    onHasCursorChanged: if (hasCursor) root.reveal(effect)

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onContainsMouseChanged: if (containsMouse) root.hoverRow("effects", effect.index)
      onClicked: root.toggleEffect(effect.modelData)
    }

    PlainText {
      id: effectName
      text: strings.t("effect." + effect.modelData.base, effect.modelData.label)
      color: effect.modelData.enabled ? root.bar.foreground : root.dim
      font.pixelSize: Style.font.bodySmall
      elide: Text.ElideRight
      anchors.left: parent.left
      anchors.leftMargin: Style.space(8)
      anchors.right: effectSwitch.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
    }
    ToggleSwitch {
      id: effectSwitch
      checked: effect.modelData.enabled
      busy: root.busy
      foreground: root.bar.foreground
      anchors.right: parent.right
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      onToggled: root.toggleEffect(effect.modelData)
    }
  }

  component TextAction: Text {
    id: action
    signal clicked()
    textFormat: Text.PlainText
    font.family: root.bar ? root.bar.fontFamily : Style.font.family
    font.pixelSize: Style.font.caption
    font.underline: actionMouse.containsMouse
    MouseArea {
      id: actionMouse
      anchors.fill: parent
      anchors.margins: -Style.space(4)
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: action.clicked()
    }
  }

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.bar ? root.bar.foreground : Commons.Color.foreground
    font.family: root.bar ? root.bar.fontFamily : Style.font.family
    font.pixelSize: Style.font.body
  }
}
