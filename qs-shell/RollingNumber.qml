import QtQuick

// Odometer digits: each place rolls to its new value; the width eases when the digit count changes.
Item {
  id: root
  property int value: 0
  property alias font: metrics.font
  property color color: "white"
  readonly property string digits: String(Math.max(0, value))
  property bool _ready: false
  implicitHeight: metrics.height
  implicitWidth: digits.length * metrics.width
  width: implicitWidth; height: implicitHeight
  clip: true
  Behavior on width { enabled: root._ready; NumberAnimation { duration: 560; easing.type: Easing.BezierSpline; easing.bezierCurve: [0.22, 1, 0.36, 1, 1, 1] } }
  Component.onCompleted: _ready = true
  TextMetrics { id: metrics; text: "0" }
  Repeater {
    model: CountModel { size: root.digits.length }
    Item {
      required property int index
      // Keyed by place, so the units column rolls 9 to 0 when 10 adds a tens column.
      readonly property int place: index
      readonly property int digit: Number(root.digits[root.digits.length - 1 - index])
      x: root.width - (place + 1) * metrics.width
      width: metrics.width; height: metrics.height
      clip: true
      Column {
        y: -parent.digit * metrics.height
        Behavior on y { enabled: root._ready; NumberAnimation { duration: 600; easing.type: Easing.BezierSpline; easing.bezierCurve: [0.22, 1, 0.36, 1, 1, 1] } }
        Repeater {
          model: 10
          Text {
            required property int index
            width: metrics.width; height: metrics.height
            horizontalAlignment: Text.AlignHCenter
            text: index; font: metrics.font; color: root.color
          }
        }
      }
    }
  }
}
