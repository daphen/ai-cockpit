import QtQuick

// Odometer digits, after OpenCode's AnimatedNumber: each place rolls the way the count moved, a spare zero
// waits outside the width to roll in, and the width eases when the digit count changes.
Item {
  id: root
  property int value: 0
  property alias font: metrics.font
  property color color: "white"
  readonly property int shown: Math.max(0, value)
  readonly property int places: String(shown).length + 1
  property bool _ready: false
  implicitHeight: metrics.height
  implicitWidth: String(shown).length * metrics.width
  width: implicitWidth; height: implicitHeight
  clip: true
  Behavior on width { enabled: root._ready; NumberAnimation { duration: 560; easing.type: Easing.BezierSpline; easing.bezierCurve: [0.22, 1, 0.36, 1, 1, 1] } }
  Component.onCompleted: _ready = true
  TextMetrics { id: metrics; text: "0" }
  Repeater {
    // Keyed by place, so the units column keeps rolling as a tens column arrives or leaves.
    model: CountModel { size: root.places }
    Item {
      id: col
      required property int index
      readonly property int place: index
      readonly property real h: metrics.height
      // Plain values set once, not bindings: a binding would move before the change handler could roll it.
      property int digit: 0
      property int seen: 0
      property int step: 10
      Component.onCompleted: {
        digit = Math.floor(root.shown / Math.pow(10, place)) % 10; seen = root.shown; step = digit + 10
        strip.y = -step * h
      }
      onHChanged: if (!roll.running) strip.y = -step * h
      x: root.width - (place + 1) * metrics.width
      width: metrics.width; height: h
      clip: true
      Connections {
        target: root
        function onShownChanged() {
          var next = Math.floor(root.shown / Math.pow(10, col.place)) % 10
          var up = root.shown > col.seen
          col.seen = root.shown
          if (next === col.digit) return
          col.step += up ? (next - col.digit + 10) % 10 : -((col.digit - next + 10) % 10)
          col.digit = next
          roll.restart()
        }
      }
      NumberAnimation {
        id: roll
        target: strip; property: "y"; to: -col.step * col.h
        duration: 600; easing.type: Easing.BezierSpline; easing.bezierCurve: [0.22, 1, 0.36, 1, 1, 1]
        onFinished: { col.step = col.digit + 10; strip.y = -col.step * col.h }
      }
      Column {
        id: strip
        Repeater {
          model: 30
          Text {
            required property int index
            width: metrics.width; height: col.h
            horizontalAlignment: Text.AlignHCenter
            text: index % 10; font: metrics.font; color: root.color
            // Fades toward the window's edges while rolling; a digit at rest sits at full strength.
            opacity: Math.max(0, 1 - Math.abs(index * col.h + strip.y) / col.h)
          }
        }
      }
    }
  }
}
