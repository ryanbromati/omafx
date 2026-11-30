import QtQuick
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

// Equalizer response curve with one draggable handle per band. Drag a handle
// up or down to change that band's gain; the edit is reported on release so
// the preset file is written once per gesture, not on every pointer move.
Item {
  id: root

  property var bands: []
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property string fontFamily: Style.font.family
  // The plot spans ±12 dB, or more when a band already goes past that.
  readonly property real gainRange: {
    var m = 12
    for (var i = 0; i < liveBands.length; i++) m = Math.max(m, Math.abs(liveBands[i].gain))
    return Math.min(36, Math.ceil(m / 6) * 6)
  }
  readonly property real maxGain: 36
  property bool moved: false
  property int cursorIndex: -1

  signal edited(var bands)

  property var liveBands: bands
  property int dragIndex: -1
  readonly property real plotTop: Style.space(8)
  readonly property real plotBottom: height - Style.space(18)
  readonly property real plotHeight: Math.max(1, plotBottom - plotTop)

  onBandsChanged: if (dragIndex < 0) liveBands = bands
  onLiveBandsChanged: canvas.requestPaint()
  // Repaint when the theme changes: the Canvas is the one part of the panel
  // not drawn by bindings.
  onForegroundChanged: canvas.requestPaint()
  onAccentChanged: canvas.requestPaint()
  onWidthChanged: canvas.requestPaint()
  onHeightChanged: canvas.requestPaint()

  function handleX(band) { return Model.freqToX(band.frequency, width) }
  function handleY(band) { return plotTop + Model.gainToY(band.gain, plotHeight, gainRange) }

  function nudge(index, delta) {
    if (index < 0 || index >= liveBands.length) return
    var next = liveBands.map(function(b) { return { type: b.type, frequency: b.frequency, gain: b.gain, q: b.q } })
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

      // Response curve and a soft fill toward 0 dB.
      ctx.beginPath()
      var steps = Math.max(64, Math.round(w / 2))
      for (var i = 0; i <= steps; i++) {
        var x = i / steps * w
        var y = root.plotTop + Model.gainToY(Model.responseAt(root.liveBands, Model.xToFreq(x, w)), root.plotHeight, root.gainRange)
        if (i === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y)
      }
      ctx.lineWidth = 2
      ctx.strokeStyle = ac
      ctx.stroke()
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
      color: root.foreground
      opacity: 0.5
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
      readonly property bool hot: dragArea.containsMouse || dragArea.pressed || root.cursorIndex === index
      width: Style.space(22)
      height: Style.space(22)
      x: root.handleX(band) - width / 2
      y: root.handleY(band) - height / 2

      Rectangle {
        anchors.centerIn: parent
        width: handle.hot ? Style.space(12) : Style.space(9)
        height: width
        radius: width / 2
        color: handle.hot ? root.accent : root.foreground
        border.color: Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.6)
        border.width: 1
      }

      Text {
        visible: handle.hot
        textFormat: Text.PlainText
        text: Model.formatFrequency(handle.band.frequency, Commons.I18n.formatNumber) + " · "
          + Model.formatGain(handle.band.gain, Commons.I18n.formatNumber) + " dB"
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.top
      }

      MouseArea {
        id: dragArea
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.SizeVerCursor
        preventStealing: true

        onPressed: { root.dragIndex = handle.index; root.moved = false }
        onPositionChanged: function(mouse) {
          if (!pressed) return
          var py = mapToItem(root, mouse.x, mouse.y).y - root.plotTop
          var next = root.liveBands.map(function(b) { return { type: b.type, frequency: b.frequency, gain: b.gain, q: b.q } })
          next[handle.index].gain = Model.roundGain(Model.yToGain(py, root.plotHeight, root.gainRange))
          if (next[handle.index].gain !== root.liveBands[handle.index].gain) {
            root.moved = true
            root.liveBands = next
          }
        }
        // A click without movement (to read the tooltip) writes nothing.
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
