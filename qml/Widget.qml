import QtQuick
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
  moduleName: "ryanbromati.omafx"
  ipcTarget: "ryanbromati.omafx"
  // We own the IpcHandler so it can carry next/prev/set/bypass methods.
  manageIpc: false

  readonly property string backend: decodeURIComponent(Qt.resolvedUrl("../bin/omafx").toString().replace(/^file:\/\//, ""))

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
  property string error: ""
  property string notice: ""   // result of the last import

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
  property var device: ({ name: "", description: "", route: "" })
  property var autoloadRules: []
  readonly property bool autoloadActive: {
    for (var i = 0; i < autoloadRules.length; i++) {
      var r = autoloadRules[i]
      if (r.device === device.name && r.route === device.route && r.preset === tabLoaded) return true
    }
    return false
  }
  property int cursor: -1
  property string namingMode: ""   // "" | "create" | "saveAs"
  property string deleteTarget: "" // preset awaiting delete confirmation
  // No name prompt or delete confirmation is open.
  readonly property bool idle: namingMode === "" && deleteTarget === ""
  // An EQ edit waiting to be written, bound to the preset it was made on so
  // a tab or preset switch inside the debounce window cannot redirect it.
  property var pendingEdit: null
  readonly property var shownBands: pendingEdit && pendingEdit.tab === tab && pendingEdit.name === tabLoaded
    ? pendingEdit.bands : bands
  readonly property bool hasEqualizer: Model.hasEqualizer(presetData, tab)
  property bool cycling: false
  property string cycleCurrent: ""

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
      property int code: 0
      function finish() {
        if (!exitedDone || !outDone || !errDone) return
        if (callback) callback(code, String(out.text || ""), String(err.text || ""))
        proc.destroy()
      }
      stdout: StdioCollector { id: out; waitForEnd: true; onStreamFinished: { proc.outDone = true; proc.finish() } }
      stderr: StdioCollector { id: err; waitForEnd: true; onStreamFinished: { proc.errDone = true; proc.finish() } }
      onExited: function(exitCode) { proc.code = exitCode; proc.exitedDone = true; proc.finish() }
    }
  }

  function run(args, callback) {
    runCommand([root.backend].concat(args), callback)
  }

  function runCommand(command, callback) {
    var p = runnerComponent.createObject(root, { command: command, callback: callback || null })
    p.running = true
  }

  // Runs a state-changing command, then refreshes everything it may touch.
  function act(args, after) {
    root.busy = true
    run(args, function(code, out, err) {
      root.busy = false
      root.error = code === 0 ? "" : (Model.parseError(err) || err.trim().slice(0, 200))
      if (after) after(code, out)
      refresh()
    })
  }

  function refresh() {
    run(["status"], function(code, out) {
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
    run(["list"], function(code, out) { root.presets = Model.parseList(out) })
    run(["device", root.tab], function(code, out) {
      var d = Model.parseJson(out, {})
      root.device = { name: String(d.name || ""), description: String(d.description || ""), route: String(d.route || "") }
    })
    run(["autoload", "list", root.tab], function(code, out) {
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
    run(["read", tab, name], function(code, out) {
      if (name === root.tabLoaded && tab === root.tab && !root.pendingEdit)
        root.presetData = code === 0 ? Model.parseJson(out, null) : null
    })
  }

  // ---------- Actions ----------
  function loadPreset(name, announce) {
    root.deleteTarget = ""
    if (!name || name === root.tabLoaded && !announce) return
    act(["load", root.tab, name], function(code) {
      if (code === 0 && announce) notify(strings.t("presetChanged").arg(name))
    })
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
    var favs = root.favorites.slice()
    var idx = favs.indexOf(name)
    if (idx >= 0) favs.splice(idx, 1); else favs.push(name)
    root.settings = Object.assign({}, root.settings, { favorites: favs })
    if (root.bar && root.bar.shell) root.bar.shell.updateEntryInline(root.moduleName, root.settings)
  }

  function toggleEffect(effect) {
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

  function applyShape(shape) {
    var base = root.shownBands.length > 0 ? root.shownBands : Model.defaultBands()
    setBands(Model.applyShape(base, shape))
  }

  function toggleAutoload() {
    if (!root.device.name || !root.tabLoaded) return
    if (root.autoloadActive) act(["autoload", "clear", root.tab])
    else act(["autoload", "set", root.tab, root.tabLoaded])
  }

  function submitName(name) {
    name = String(name || "").trim()
    if (!name) { root.namingMode = ""; return }
    var mode = root.namingMode
    root.namingMode = ""
    var args = mode === "saveAs" ? ["save-as", root.tab, root.tabLoaded, name] : ["create", root.tab, name]
    act(args, function(code) { if (code === 0) root.act(["load", root.tab, name]) })
  }

  function askDelete(name) {
    if (!name) return
    root.namingMode = ""
    root.deleteTarget = name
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
      root.cursor = -1
      if (tab === root.tab && name === root.tabLoaded) root.presetData = null
    })
  }

  // Opens the desktop file chooser, then copies the picked presets in. Each
  // file says whether it is an output or an input preset.
  function importPresets() {
    root.notice = ""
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
        root.notice = strings.tn("imported", imported.length).arg(Commons.I18n.formatNumber(imported.length))
          + (missing.length > 0 ? " " + strings.t("missingImpulses").arg(missing.join(", ")) : "")
      })
    })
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
    root.cursor = -1
    resetModes()
    refresh()
  }

  function resetModes() {
    root.namingMode = ""
    root.deleteTarget = ""
  }

  function moveCursor(dx, dy) {
    // Moving away from the preset being confirmed cancels the confirmation,
    // so Enter never deletes something other than what the cursor shows.
    root.deleteTarget = ""
    if (dx !== 0) { switchTab(dx > 0 ? "input" : "output"); return }
    var n = root.tabPresets.length
    if (n === 0) return
    root.cursor = root.cursor < 0 ? Math.max(0, root.tabPresets.indexOf(root.tabLoaded)) : (root.cursor + dy + n) % n
  }

  // ---------- IPC: omarchy-shell ryanbromati.omafx <method> ----------
  ShellIpc {
    target: "ryanbromati.omafx"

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
  // Cheap status poll so the icon follows changes made elsewhere; faster
  // while the panel is open.
  Timer { interval: root.opened ? 3000 : 10000; running: true; repeat: true; triggeredOnStart: true; onTriggered: root.refresh() }

  onOpenedChanged: {
    if (opened) {
      root.tab = "output"
      root.cursor = -1
      resetModes()
      refresh()
    }
  }
  onTabLoadedChanged: {
    if (eqDebounce.running) flushBands()
    if (opened) refreshPreset()
  }

  // The preset's (first) equalizer in the chain, if it has one.
  readonly property var eqEffect: {
    for (var i = 0; i < effects.length; i++) if (effects[i].base === "equalizer") return effects[i]
    return null
  }
  // Whether equalizer edits are heard right now.
  readonly property bool eqAudible: running && !bypass && eqEffect !== null && eqEffect.enabled
  readonly property string eqHint: {
    if (shownBands.length === 0) return ""
    if (bypass) return strings.t("bypassedHint")
    if (eqEffect !== null && !eqEffect.enabled) return strings.t("eqOffHint")
    return ""
  }

  // ---------- Bar icon ----------
  readonly property string iconGlyph: !root.running ? "\u{F066A}" : (root.bypass ? "\u{F0EA3}" : "\u{F0EA2}")
  readonly property string tooltip: {
    if (!root.installed) return strings.t("notInstalled")
    if (!root.running) return strings.t("notRunning")
    var lines = [strings.t("tooltip").arg(strings.t("output")).arg(root.loadedOutput || strings.t("none")),
                 strings.t("tooltip").arg(strings.t("input")).arg(root.loadedInput || strings.t("none"))]
    return root.bypass ? strings.t("tooltipBypass").arg(lines.join("\n")) : lines.join("\n")
  }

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
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      blocked: root.namingMode !== ""
      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      onActivateRequested: {
        if (root.deleteTarget !== "") root.confirmDelete()
        else if (root.cursor >= 0) root.loadPreset(root.tabPresets[root.cursor])
      }
      onCloseRequested: {
        if (root.deleteTarget !== "") root.deleteTarget = ""
        else root.close()
      }
      onDeleteRequested: if (root.cursor >= 0) root.askDelete(root.tabPresets[root.cursor])
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "b") root.toggleBypass()
        else if (t === "f" && root.tab === "output" && root.cursor >= 0) root.toggleFavorite(root.tabPresets[root.cursor])
      }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(12)

        // ---------- Hero: icon · title/status · bypass switch ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, bypassSwitch.implicitHeight)

          PlainText {
            id: heroIcon
            text: root.iconGlyph
            font.pixelSize: Style.font.display
            opacity: root.running && !root.bypass ? 1 : 0.5
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(14)
            anchors.right: bypassSwitch.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            PlainText {
              text: strings.t("title")
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }
            PlainText {
              text: (!root.installed ? strings.t("notInstalled")
                    : !root.running ? strings.t("notRunning")
                    : root.bypass ? strings.t("effectsOff") : strings.t("effectsOn")).toUpperCase()
              opacity: 0.6
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
              elide: Text.ElideRight
              width: parent.width
            }
          }

          ToggleSwitch {
            id: bypassSwitch
            visible: root.running
            checked: !root.bypass
            busy: root.busy
            foreground: root.bar.foreground
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            onToggled: root.toggleBypass()
          }
        }

        // ---------- Not installed / not running ----------
        Column {
          visible: !root.running
          width: parent.width
          spacing: Style.space(8)

          PlainText {
            visible: !root.installed
            text: strings.t("installHint")
            opacity: 0.7
            font.pixelSize: Style.font.bodySmall
            width: parent.width
            wrapMode: Text.Wrap
          }
          Row {
            visible: root.installed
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
        }

        // ---------- Running: tabs, presets, autoload, EQ, effects ----------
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

          PanelSectionHeader {
            text: strings.t("presets")
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          PlainText {
            visible: root.tabPresets.length === 0
            text: strings.t("noPresets")
            opacity: 0.6
            font.pixelSize: Style.font.bodySmall
          }

          Flickable {
            id: presetScroll
            visible: root.tabPresets.length > 0
            width: parent.width
            height: Math.min(presetColumn.implicitHeight, Style.space(240))
            contentHeight: presetColumn.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            Column {
              id: presetColumn
              width: parent.width
              spacing: Style.space(2)

              Repeater {
                model: root.tabPresets

                Item {
                  id: row
                  required property var modelData
                  required property int index
                  readonly property bool loaded: modelData === root.tabLoaded
                  readonly property bool favorite: root.favorites.indexOf(modelData) >= 0
                  width: presetColumn.width
                  height: presetButton.implicitHeight

                  Button {
                    id: presetButton
                    anchors.left: parent.left
                    anchors.right: star.left
                    anchors.rightMargin: Style.space(4)
                    leftAlign: true
                    text: row.modelData
                    iconText: row.loaded ? "\u{F0EA2}" : ""
                    active: row.loaded
                    hasCursor: root.cursor === row.index
                    foreground: root.bar.foreground
                    fontFamily: root.bar.fontFamily
                    fontSize: Style.font.bodySmall
                    onClicked: root.loadPreset(row.modelData)
                    onHovered: function(h) { if (h) root.cursor = row.index }
                  }

                  Button {
                    id: star
                    visible: root.tab === "output"
                    width: visible ? implicitWidth : 0
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    iconText: row.favorite ? "\u{F04CE}" : "\u{F04D2}"
                    tooltipText: strings.t("favorite")
                    foreground: root.bar.foreground
                    fontFamily: root.bar.fontFamily
                    opacity: row.favorite ? 1 : 0.45
                    onClicked: root.toggleFavorite(row.modelData)
                  }
                }
              }
            }
          }

          // Create / save-as name prompt.
          Flow {
            width: parent.width
            spacing: Style.space(6)

            Button {
              visible: root.idle
              text: strings.t("createPreset")
              iconText: "\u{F0415}"
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.bodySmall
              onClicked: { root.namingMode = "create"; nameField.text = ""; nameField.forceActiveFocus() }
            }
            Button {
              visible: root.idle && root.tabLoaded !== ""
              text: strings.t("saveAs")
              iconText: "\u{F0193}"
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.bodySmall
              onClicked: { root.namingMode = "saveAs"; nameField.text = root.tabLoaded + " 2"; nameField.forceActiveFocus(); nameField.selectAll() }
            }
            Button {
              visible: root.idle && root.tabLoaded !== ""
              text: strings.t("delete")
              iconText: "\u{F0A7A}"
              tooltipText: strings.t("deleteHint")
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.bodySmall
              onClicked: root.askDelete(root.tabLoaded)
            }
            Button {
              visible: root.idle
              text: strings.t("import")
              iconText: "\u{F0552}"
              tooltipText: strings.t("importHint")
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.bodySmall
              onClicked: root.importPresets()
            }
            TextField {
              id: nameField
              visible: root.namingMode !== ""
              width: parent.width - saveButton.width - cancelButton.width - parent.spacing * 2
              placeholderText: strings.t("newPresetName")
              foreground: root.bar.foreground
              maximumLength: 64
              onAccepted: root.submitName(text)
              Keys.onEscapePressed: root.namingMode = ""
            }
            Button {
              id: saveButton
              visible: root.namingMode !== ""
              width: visible ? implicitWidth : 0
              text: strings.t("save")
              bordered: true
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.bodySmall
              onClicked: root.submitName(nameField.text)
            }
            Button {
              id: cancelButton
              visible: root.namingMode !== ""
              width: visible ? implicitWidth : 0
              text: strings.t("cancel")
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.bodySmall
              onClicked: root.namingMode = ""
            }
          }

          // Delete confirmation, inline so it reads with the list above.
          Item {
            visible: root.deleteTarget !== ""
            width: parent.width
            implicitHeight: Math.max(deleteQuestion.implicitHeight, deleteButtons.implicitHeight)

            PlainText {
              id: deleteQuestion
              text: strings.t("deleteConfirm").arg(root.deleteTarget)
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.Wrap
              anchors.left: parent.left
              anchors.right: deleteButtons.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
            }
            Row {
              id: deleteButtons
              spacing: Style.space(6)
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              Button {
                text: strings.t("delete")
                bordered: true
                foreground: root.bar.urgent
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.bodySmall
                onClicked: root.confirmDelete()
              }
              Button {
                text: strings.t("cancel")
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.bodySmall
                onClicked: root.deleteTarget = ""
              }
            }
          }

          PlainText {
            visible: root.notice !== ""
            text: root.notice
            opacity: 0.7
            font.pixelSize: Style.font.caption
            width: parent.width
            wrapMode: Text.Wrap
          }

          // Autoload on the current device (EasyEffects' own autoload files).
          Toggle {
            visible: root.tabLoaded !== ""
            width: parent.width
            label: strings.t("autoload")
            description: !root.device.name ? strings.t("noDevice")
              : (root.autoloadActive ? strings.t("autoloadOn") : strings.t("autoloadOff"))
                  .arg(root.device.description + " · " + root.device.route)
            checked: root.autoloadActive
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            titleSize: Style.font.bodySmall
            onClicked: root.toggleAutoload()
          }

          // ---------- Equalizer ----------
          PanelSeparator { visible: root.tabLoaded !== ""; foreground: root.bar.foreground }

          Column {
            visible: root.tabLoaded !== ""
            width: parent.width
            spacing: Style.space(8)

            // The equalizer's own on/off sits beside its title, so the curve
            // never looks live while it is switched off.
            Item {
              width: parent.width
              implicitHeight: Math.max(eqHeader.implicitHeight, eqSwitch.implicitHeight)
              PanelSectionHeader {
                id: eqHeader
                text: strings.t("equalizer")
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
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

            PlainText {
              visible: root.eqHint !== ""
              text: root.eqHint
              opacity: 0.7
              font.pixelSize: Style.font.caption
              width: parent.width
              wrapMode: Text.Wrap
            }

            EqCurve {
              visible: root.shownBands.length > 0
              opacity: root.eqAudible ? 1 : 0.45
              width: parent.width
              height: Style.space(150)
              bands: root.shownBands
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              onEdited: function(next) { root.setBands(next) }
            }

            PlainText {
              visible: root.hasEqualizer && root.shownBands.length === 0
              text: strings.t("eqUnsupported")
              opacity: 0.6
              font.pixelSize: Style.font.bodySmall
              width: parent.width
              wrapMode: Text.Wrap
            }

            PlainText {
              visible: root.shownBands.length > 0
              text: strings.t("quickShapes")
              opacity: 0.6
              font.pixelSize: Style.font.caption
            }

            Flow {
              width: parent.width
              spacing: Style.space(4)
              opacity: root.eqAudible || root.shownBands.length === 0 ? 1 : 0.45

              Repeater {
                model: Model.SHAPES
                Button {
                  required property var modelData
                  text: strings.t("shape." + modelData)
                  tooltipText: strings.t("shapeHint." + modelData)
                  visible: root.shownBands.length > 0
                  bordered: true
                  foreground: root.bar.foreground
                  fontFamily: root.bar.fontFamily
                  fontSize: Style.font.caption
                  onClicked: root.applyShape(modelData)
                }
              }
              Button {
                visible: !root.hasEqualizer && root.shownBands.length === 0
                text: strings.t("addEqualizer")
                iconText: "\u{F0415}"
                bordered: true
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.bodySmall
                onClicked: root.applyShape("flat")
              }
            }
          }

          // ---------- Effects chain ----------
          Column {
            visible: root.tabLoaded !== ""
            opacity: root.bypass ? 0.55 : 1
            width: parent.width
            spacing: Style.space(6)

            PanelSectionHeader {
              text: strings.t("effects")
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
            }
            PlainText {
              visible: root.effects.length === 0
              text: strings.t("noEffects")
              opacity: 0.6
              font.pixelSize: Style.font.bodySmall
            }
            Repeater {
              model: root.effects
              Item {
                id: effectRow
                required property var modelData
                width: parent.width
                height: Math.max(effectName.implicitHeight, effectSwitch.implicitHeight)

                PlainText {
                  id: effectName
                  text: strings.t("effect." + effectRow.modelData.base, effectRow.modelData.label)
                  font.pixelSize: Style.font.bodySmall
                  opacity: effectRow.modelData.enabled ? 1 : 0.55
                  anchors.left: parent.left
                  anchors.right: effectSwitch.left
                  anchors.verticalCenter: parent.verticalCenter
                  elide: Text.ElideRight
                }
                ToggleSwitch {
                  id: effectSwitch
                  checked: effectRow.modelData.enabled
                  busy: root.busy
                  foreground: root.bar.foreground
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  onToggled: root.toggleEffect(effectRow.modelData)
                }
              }
            }
          }
        }

        PlainText {
          visible: root.error !== ""
          text: strings.t("error").arg(root.error)
          color: root.bar ? root.bar.urgent : Commons.Color.urgent
          font.pixelSize: Style.font.caption
          width: parent.width
          wrapMode: Text.Wrap
        }
      }
    }
  }

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.bar ? root.bar.foreground : Commons.Color.foreground
    font.family: root.bar ? root.bar.fontFamily : Style.font.family
    font.pixelSize: Style.font.body
  }
}
