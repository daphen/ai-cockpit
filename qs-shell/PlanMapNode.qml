import QtQuick
import QtQuick.Shapes
import QsLib

Item {
  id: card
  property var node: ({})
  property real u: 1
  property real nodeWidth: 300
  property bool showFiles: true
  property bool expanded: false
  property bool selected: false
  signal tapped()
  signal fileTapped(string path)

  readonly property string status: String(node.status || "pending")
  readonly property bool context: node.kind === "context"
  readonly property bool active: status === "active"
  readonly property bool pending: status === "pending"
  readonly property real pad: 16 * u
  readonly property color accent: Theme.cursor
  width: nodeWidth * u
  height: body.implicitHeight + pad * 2
  opacity: context ? 0.55 : 1

  Rectangle {
    id: glow
    anchors { fill: parent; margins: -5 * card.u }
    radius: face.radius + 5 * card.u
    color: "transparent"
    border.color: card.accent
    border.width: 2 * card.u
    visible: card.active
    SequentialAnimation on opacity {
      running: card.active && card.visible
      loops: Animation.Infinite
      NumberAnimation { from: 0.15; to: 0.6; duration: 1100; easing.type: Easing.InOutSine }
      NumberAnimation { from: 0.6; to: 0.15; duration: 1100; easing.type: Easing.InOutSine }
    }
  }
  Rectangle {
    id: face
    anchors.fill: parent
    radius: 12 * card.u
    color: card.context || card.pending ? "transparent" : Theme.surface1
    border.width: card.pending ? 0 : 1
    border.color: card.active ? card.accent : node.kind === "outside" ? Theme.yellow : Theme.hairline
    Behavior on color { ColorAnimation { duration: 260 } }
  }
  Shape {
    anchors.fill: parent
    visible: card.pending
    preferredRendererType: Shape.CurveRenderer
    ShapePath {
      strokeColor: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.38)
      strokeWidth: 1.25 * card.u
      fillColor: "transparent"
      strokeStyle: ShapePath.DashLine
      dashPattern: [4, 3]
      PathRectangle { x: 0.5; y: 0.5; width: card.width - 1; height: card.height - 1; radius: face.radius }
    }
  }
  Rectangle {
    anchors { fill: parent; margins: -9 * card.u }
    radius: face.radius + 9 * card.u
    color: "transparent"
    border.width: 1.5 * card.u
    border.color: Theme.fg
    opacity: card.selected ? 0.55 : 0
    Behavior on opacity { NumberAnimation { duration: 160 } }
  }
  TapHandler { onTapped: card.tapped() }

  Column {
    id: body
    x: card.pad; y: card.pad
    width: card.width - card.pad * 2
    spacing: 8 * card.u
    Row {
      spacing: 7 * card.u
      Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        width: 8 * card.u; height: width; radius: width / 2
        color: card.status === "done" ? Theme.green : card.active ? card.accent : node.kind === "outside" ? Theme.yellow : "transparent"
        border.width: card.pending || card.context ? 1 : 0
        border.color: Theme.fg_muted
        Behavior on color { ColorAnimation { duration: 260 } }
      }
      Text {
        text: ({ done: "DONE", active: "WORKING", pending: "PLANNED", context: "ALREADY EXISTS", outside: "NOT IN THE PLAN" })[card.status] || card.status.toUpperCase()
        color: card.active ? card.accent : Theme.fg_muted
        font.family: Theme.fontFamily; font.pixelSize: Math.round(10.5 * card.u); font.letterSpacing: 0.8 * card.u; font.weight: 600
      }
    }
    Text {
      width: parent.width
      text: String(node.title || "")
      wrapMode: Text.Wrap
      color: Theme.fg
      font.family: Theme.fontFamily; font.pixelSize: Math.round((card.showFiles ? 15 : 20) * card.u); font.weight: 600
      lineHeight: 1.15
    }
    Column {
      width: parent.width
      visible: card.expanded && (node.detail || []).length > 0
      spacing: 5 * card.u
      Repeater {
        model: card.expanded ? node.detail || [] : []
        Text {
          required property string modelData
          width: parent.width
          text: "· " + modelData
          wrapMode: Text.Wrap
          color: Theme.fg_secondary
          font.family: Theme.fontFamily; font.pixelSize: Math.round(12 * card.u)
          lineHeight: 1.2
        }
      }
    }
    Rectangle {
      width: parent.width; height: 1
      color: Theme.hairlineSoft
      visible: files.visible
    }
    Column {
      id: files
      width: parent.width
      visible: card.showFiles && (node.files || []).length > 0
      spacing: 4 * card.u
      Repeater {
        model: CountModel { size: (card.node.files || []).length }
        delegate: Item {
          id: row
          required property int index
          readonly property var file: (card.node.files || [])[index] || ({ path: "", status: "pending" })
          readonly property bool label: file.status === "label"
          readonly property bool real: file.status === "done" || file.status === "touched"
          readonly property var parts: String(file.path).split("/")
          width: files.width
          height: name.implicitHeight + 4 * card.u
          Rectangle {
            id: flash
            anchors { fill: parent; leftMargin: -6 * card.u; rightMargin: -6 * card.u }
            radius: 5 * card.u
            color: card.accent
            opacity: 0
          }
          function arrive() { flashAnim.restart() }
          SequentialAnimation {
            id: flashAnim
            NumberAnimation { target: flash; property: "opacity"; to: 0.28; duration: 160 }
            NumberAnimation { target: flash; property: "opacity"; to: 0; duration: 1400; easing.type: Easing.OutCubic }
          }
          onRealChanged: if (real) arrive()
          Component.onCompleted: if (real && card.status === "active") arrive()
          Rectangle {
            id: dot
            anchors.verticalCenter: parent.verticalCenter
            width: 6 * card.u; height: width; radius: width / 2
            visible: !row.label
            color: row.real ? (row.file.status === "done" ? Theme.fg_secondary : card.accent) : "transparent"
            border.width: row.real ? 0 : 1
            border.color: Theme.fg_muted
            Behavior on color { ColorAnimation { duration: 260 } }
          }
          Text {
            id: name
            anchors { left: dot.right; leftMargin: 8 * card.u; right: parent.right; verticalCenter: parent.verticalCenter }
            text: row.label ? row.file.path
              : row.parts.length > 2 ? "…/" + row.parts.slice(-2).join("/") : String(row.file.path)
            elide: Text.ElideMiddle
            color: row.real ? Theme.fg_secondary : Theme.fg_muted
            font.family: Theme.fontFamily; font.pixelSize: Math.round(12 * card.u); font.italic: row.label
          }
          TapHandler { enabled: !row.label; onTapped: card.fileTapped(row.file.path) }
          HoverHandler { id: hover; cursorShape: row.label ? Qt.ArrowCursor : Qt.PointingHandCursor }
          ToolTipText { visible: hover.hovered && !row.label; text: row.file.path }
        }
      }
    }
  }
  component ToolTipText: Rectangle {
    property alias text: tip.text
    x: 0; y: -height - 4 * card.u
    z: 5
    width: tip.implicitWidth + 12 * card.u; height: tip.implicitHeight + 8 * card.u
    radius: 5 * card.u
    color: Theme.contrastSurface
    Text { id: tip; anchors.centerIn: parent; color: Theme.onContrast; font.family: Theme.fontFamily; font.pixelSize: Math.round(11 * card.u) }
  }
}
