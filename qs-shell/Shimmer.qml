import QtQuick

// Draws `content` in `base`, and sweeps a soft band of it in `peak` across while active.
// The content reads its colour from `tint`.
Item {
  id: root
  property Component content
  property color base: "grey"
  property color peak: "white"
  property bool active: false
  property real sweep: -72
  implicitWidth: baseLoader.implicitWidth; implicitHeight: baseLoader.implicitHeight
  Loader { id: baseLoader; property color tint: root.base; sourceComponent: root.content }
  // A wide dim window around a narrow bright one reads as a soft band without a shader.
  Repeater {
    model: [[72, 0.45], [28, 1]]
    Item {
      id: band
      required property var modelData
      visible: root.active
      x: root.sweep + (72 - modelData[0]) / 2; width: modelData[0]; height: root.height
      clip: true; opacity: modelData[1]
      Loader { x: -band.x; property color tint: root.peak; sourceComponent: root.active ? root.content : null }
    }
  }
  NumberAnimation on sweep {
    running: root.active; loops: Animation.Infinite
    from: -72; to: root.width; duration: 1200 + root.width * 2
  }
}
