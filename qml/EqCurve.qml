import QtQuick
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

// Equalizer response curve with one draggable handle per band. Handles sit
// on the curve (the summed response you hear) at their band's frequency;
// dragging one moves that band's own gain by the same number of dB. The edit
// is reported on release so the preset file is written once per gesture.
// The band under the pointer (or being dragged) is exposed as activeIndex
// and its live values as activeBand, so the panel can show them in its
// header instead of a floating label.
Item {
  id: root

  property var bands: []
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property string fontFamily: Style.font.family
  // Drawn quieter when edits would not be heard (equalizer off, bypassed).
  property bool muted: false
  // Band picked with the keyboard, or -1.
  property int cursorIndex: -1

  readonly property color dim: Qt.darker(foreground, 1.4)
  // The plot spans ±12 dB, or more when the curve goes past that. Frozen
  // while dragging so the scale does not move under the pointer.
  readonly property real fittedRange: {
    var m = 12
    for (var i = 0; i <= 48; i++) m = Math.max(m, Math.abs(Model.responseAt(liveBands, Model.xToFreq(i / 48, 1))))
    for (var j = 0; j < liveBands.length; j++) m = Math.max(m, Math.abs(Model.responseAt(liveBands, liveBands[j].frequency)))
    return Math.min(36, Math.ceil(m / 6) * 6)
  }
  property real frozenRange: 12
  readonly property real gainRange: dragIndex >= 0 ? frozenRange : fittedRange
  property real dragStartY: 0
  property real dragStartGain: 0
  readonly property real maxGain: 36
  property bool moved: false
  property int hoverIndex: -1
  // Dragging wins, then the band picked with the keyboard, then hover, so a
  // resting mouse never steals the readout while editing with keys.
  readonly property int activeIndex: dragIndex >= 0 ? dragIndex : (cursorIndex >= 0 ? cursorIndex : hoverIndex)
  readonly property var activeBand: activeIndex >= 0 && activeIndex < liveBands.length ? liveBands[activeIndex] : null

  signal edited(var bands)

  property var liveBands: bands
  property int dragIndex: -1
  readonly property real plotTop: Style.space(8)
  readonly property real plotBottom: height - Style.space(18)
  readonly property real plotHeight: Math.max(1, plotBottom - plotTop)

  onBandsChanged: if (dragIndex < 0) liveBands = bands
  onLiveBandsChanged: canvas.requestPaint()
  // Repaint when the theme or state changes: the Canvas is the one part of
  // the panel not drawn by bindings.
  onForegroundChanged: canvas.requestPaint()
  onAccentChanged: canvas.requestPaint()
  onMutedChanged: canvas.requestPaint()
  onActiveIndexChanged: canvas.requestPaint()
  onWidthChanged: canvas.requestPaint()
  onHeightChanged: canvas.requestPaint()

  function handleX(band) { return Model.freqToX(band.frequency, width) }
  function handleY(band) { return plotTop + Model.gainToY(Model.responseAt(liveBands, band.frequency), plotHeight, gainRange) }

  function copyBands() {
    return liveBands.map(function(b) { return { type: b.type, frequency: b.frequency, gain: b.gain, q: b.q } })
  }

  function nudge(index, delta) {
    if (index < 0 || index >= liveBands.length) return
    var next = copyBands()
    next[index].gain = Math.max(-maxGain, Math.min(maxGain, Model.roundGain(next[index].gain + delta)))
    liveBands = next
    root.edited(next)
  }

  Canvas {
    id: canvas
    anchors.fill: parent

    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()
      var w = width
      var fg = root.foreground
      var ac = root.accent

      // Grid: 0 dB line plus ±6 dB, and decade lines at 100 Hz, 1 kHz, 10 kHz.
      ctx.lineWidth = 1
      ctx.strokeStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.10)
      var gains = [-6, 6]
      for (var g = 0; g < gains.length; g++) {
        var gy = root.plotTop + Model.gainToY(gains[g], root.plotHeight, root.gainRange)
        ctx.beginPath(); ctx.moveTo(0, gy); ctx.lineTo(w, gy); ctx.stroke()
      }
      var decades = [100, 1000, 10000]
      for (var d = 0; d < decades.length; d++) {
        var dx = Model.freqToX(decades[d], w)
        ctx.beginPath(); ctx.moveTo(dx, root.plotTop); ctx.lineTo(dx, root.plotBottom); ctx.stroke()
      }
      ctx.strokeStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.25)
      var zy = root.plotTop + Model.gainToY(0, root.plotHeight, root.gainRange)
      ctx.beginPath(); ctx.moveTo(0, zy); ctx.lineTo(w, zy); ctx.stroke()

      if (root.liveBands.length === 0) return

      // The active band's own contribution, thin, so its handle's effect
      // shows inside the sum.
      var active = root.activeBand
      if (active && !root.muted) {
        ctx.beginPath()
        var n = Math.max(64, Math.round(w / 3))
        for (var k = 0; k <= n; k++) {
          var bx = k / n * w
          var by = root.plotTop + Model.gainToY(Model.responseAt([active], Model.xToFreq(bx, w)), root.plotHeight, root.gainRange)
          if (k === 0) ctx.moveTo(bx, by); else ctx.lineTo(bx, by)
        }
        ctx.lineWidth = 1
        ctx.strokeStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.35)
        ctx.stroke()
      }

      ctx.beginPath()
      var steps = Math.max(64, Math.round(w / 2))
      for (var i = 0; i <= steps; i++) {
        var x = i / steps * w
        var y = root.plotTop + Model.gainToY(Model.responseAt(root.liveBands, Model.xToFreq(x, w)), root.plotHeight, root.gainRange)
        if (i === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y)
      }
      ctx.lineWidth = 2
      // Muted: a quiet foreground stroke and no fill, rather than fading the
      // whole plot, so the axes stay readable in light themes.
      ctx.strokeStyle = root.muted ? Qt.rgba(fg.r, fg.g, fg.b, 0.5) : ac
      ctx.stroke()
      if (root.muted) return
      ctx.lineTo(w, zy); ctx.lineTo(0, zy); ctx.closePath()
      ctx.fillStyle = Qt.rgba(ac.r, ac.g, ac.b, 0.12)
      ctx.fill()
    }
  }

  // Frequency labels under the plot.
  Repeater {
    model: [100, 1000, 10000]
    Text {
      required property var modelData
      textFormat: Text.PlainText
      text: Model.formatFrequency(modelData, Commons.I18n.formatNumber)
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      x: Model.freqToX(modelData, root.width) - width / 2
      y: root.plotBottom + Style.space(3)
    }
  }

  Repeater {
    model: root.liveBands.length

    Item {
      id: handle
      required property int index
      readonly property var band: root.liveBands[index] || { frequency: 1000, gain: 0, q: 1 }
      readonly property bool hot: root.activeIndex === index
      width: Style.space(22)
      height: Style.space(22)
      x: root.handleX(band) - width / 2
      y: root.handleY(band) - height / 2

      Rectangle {
        anchors.centerIn: parent
        width: handle.hot ? Style.space(12) : Style.space(9)
        height: width
        radius: width / 2
        color: handle.hot ? root.accent : (root.muted ? root.dim : root.foreground)
        border.color: Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.6)
        border.width: 1
      }

      MouseArea {
        id: dragArea
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.SizeVerCursor
        preventStealing: true

        onContainsMouseChanged: {
          if (containsMouse) root.hoverIndex = handle.index
          else if (root.hoverIndex === handle.index) root.hoverIndex = -1
        }
        onPressed: function(mouse) {
          root.frozenRange = root.fittedRange
          root.dragIndex = handle.index
          root.moved = false
          root.dragStartY = mapToItem(root, mouse.x, mouse.y).y
          root.dragStartGain = handle.band.gain
        }
        onPositionChanged: function(mouse) {
          if (!pressed) return
          // The handle rides the curve; the pointer's vertical travel in dB
          // goes to this band's own gain.
          var dy = root.dragStartY - mapToItem(root, mouse.x, mouse.y).y
          var delta = dy / root.plotHeight * 2 * root.gainRange
          var gain = Math.max(-root.maxGain, Math.min(root.maxGain, Model.roundGain(root.dragStartGain + delta)))
          if (gain !== root.liveBands[handle.index].gain) {
            var next = root.copyBands()
            next[handle.index].gain = gain
            root.moved = true
            root.liveBands = next
          }
        }
        // A click without movement (to read the values) writes nothing.
        onReleased: {
          root.dragIndex = -1
          if (root.moved) root.edited(root.liveBands)
          root.moved = false
        }
        onDoubleClicked: if (handle.band.gain !== 0) root.nudge(handle.index, -handle.band.gain)
        onWheel: function(wheel) { root.nudge(handle.index, wheel.angleDelta.y > 0 ? 0.5 : -0.5) }
      }
    }
  }
}
