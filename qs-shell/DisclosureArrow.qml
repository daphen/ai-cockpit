import QtQuick
import QsLib

// OpenCode's disclosure arrow: after the label, hidden until hover, turned down while open.
Icon {
  property bool open: false
  property bool hovered: false
  name: "chevron-down"
  width: 12; height: 12
  rotation: open ? 0 : -90
  opacity: open || hovered ? 1 : 0
  Behavior on rotation { NumberAnimation { duration: 150; easing.type: Easing.OutQuad } }
  Behavior on opacity { NumberAnimation { duration: 150; easing.type: Easing.OutQuad } }
}
