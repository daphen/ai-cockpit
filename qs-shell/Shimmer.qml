import QtQuick

// Draws `content` in `base`, and sweeps a soft band of it in `peak` across while active (after OpenCode's TextShimmer).
// The content reads its colour from `tint`.
Item {
  id: root
  property Component content
  property color base: "grey"
  property color peak: "white"
  // For parts drawn brighter than the rest at rest (OpenCode's counts); the sweep draws them in `peak`.
  property color strong: base
  property bool active: false
  property real spread: 40
  readonly property int layers: 6
  property real sweep: -spread
  implicitWidth: baseLoader.implicitWidth; implicitHeight: baseLoader.implicitHeight
  Loader { id: baseLoader; property color tint: root.base; property color tintStrong: root.strong; sourceComponent: root.content }
  Item {
    id: bands
    anchors.fill: parent
    opacity: root.active ? 1 : 0
    visible: opacity > 0
    Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutQuad } }
    // Nested windows, layer k at 1/(layers-k+1), stack to an even ramp from the edge to the centre: a soft band, no shader.
    Repeater {
      model: root.layers
      Item {
        id: band
        required property int index
        readonly property real half: root.spread * (root.layers - index) / root.layers
        x: root.sweep - half; width: half * 2; height: root.height
        clip: true; opacity: 1 / (root.layers - index)
        Loader { x: -band.x; property color tint: root.peak; property color tintStrong: root.peak; sourceComponent: bands.visible ? root.content : null }
      }
    }
  }
  NumberAnimation on sweep {
    running: bands.visible; loops: Animation.Infinite
    from: -root.spread; to: root.width + root.spread; duration: 1200
  }
}
