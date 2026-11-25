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
  readonly property bool outside: node.kind === "outside" && status === "outside"
  readonly property real pad: (context ? 12 : 16) * u
  readonly property color accent: Theme.cursor
  readonly property var changeStyle: ({ new: { text: "NEW", color: Theme.green }, changed: { text: "CHANGED", color: Theme.sky },
                                        removed: { text: "REMOVED", color: Theme.red } })[node.change || ""] || null
  width: nodeWidth * u
  height: body.implicitHeight + pad * 2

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
    border.color: card.active ? card.accent : card.outside ? Theme.yellow : card.context ? Theme.hairlineSoft : Theme.hairline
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
    Text {
      width: parent.width
      visible: (node.before || []).length > 0
      text: "builds on  " + (node.before || []).join("  →  ")
      wrapMode: Text.Wrap
      maximumLineCount: card.expanded ? 20 : 2
      elide: Text.ElideRight
      color: Theme.fg_muted
      font.family: Theme.fontFamily; font.pixelSize: Math.round(11 * card.u)
      lineHeight: 1.15
    }
    Rectangle { width: parent.width; height: 1; color: Theme.hairlineSoft; visible: (node.before || []).length > 0 }
    Item {
      width: parent.width
      height: Math.max(badges.height, mark.height)
      visible: !card.context && !card.outside
      Row {
        id: badges
        spacing: 8 * card.u
        Text {
          visible: (node.number || 0) > 0
          text: String(node.number)
          color: Theme.fg_muted
          font.family: Theme.fontFamily; font.pixelSize: Math.round(11 * card.u); font.weight: 700
        }
        Text {
          visible: !!card.changeStyle && !card.outside
          text: card.changeStyle ? card.changeStyle.text : ""
          color: card.changeStyle ? card.changeStyle.color : Theme.fg_muted
          font.family: Theme.fontFamily; font.pixelSize: Math.round(10.5 * card.u); font.letterSpacing: 0.8 * card.u; font.weight: 600
        }
      }
      Text {
        id: mark
        anchors.right: parent.right
        text: card.status === "done" ? "✓" : card.active ? "working" : card.pending ? "planned" : ""
        color: card.status === "done" ? Theme.green : card.active ? card.accent : Theme.fg_muted
        font.family: Theme.fontFamily; font.pixelSize: Math.round((card.status === "done" ? 13 : 10.5) * card.u); font.weight: 600
        font.letterSpacing: card.status === "done" ? 0 : 0.6 * card.u
        Behavior on color { ColorAnimation { duration: 260 } }
      }
    }
    Text {
      width: parent.width
      text: card.context ? "already there · " + String(node.title || "") : String(node.title || "")
      wrapMode: Text.Wrap
      color: card.context ? Theme.fg_muted : card.outside ? Theme.yellow : Theme.fg
      font.family: Theme.fontFamily; font.weight: card.context ? 400 : 600
      font.pixelSize: Math.round((card.context ? 12 : card.showFiles ? 15 : 20) * card.u)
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
          readonly property string path: String(file.path)
          readonly property string base: path.slice(path.lastIndexOf("/") + 1)
          readonly property string folder: { var parts = path.split("/"); return parts.length > 1 ? parts[parts.length - 2] + "/" : "" }
          readonly property var change: file.change || null
          width: files.width
          height: line.height + (why.visible ? why.height + 3 * card.u : 0) + 4 * card.u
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
          Item {
            id: line
            y: 2 * card.u
            width: parent.width
            height: name.implicitHeight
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
              x: row.label ? 0 : dot.width + 8 * card.u
              width: Math.min(implicitWidth, line.width - x - stats.width - 8 * card.u)
              text: row.label ? row.path : row.base
              elide: Text.ElideMiddle
              color: row.real ? Theme.fg : Theme.fg_muted
              font.family: Theme.fontFamily; font.pixelSize: Math.round(12 * card.u); font.italic: row.label
            }
            Text {
              anchors { left: name.right; leftMargin: 7 * card.u; right: stats.left; rightMargin: 8 * card.u; baseline: name.baseline }
              visible: !row.label && row.folder !== "" && width >= implicitWidth
              text: row.folder
              elide: Text.ElideRight
              color: Theme.fg_muted
              font.family: Theme.fontFamily; font.pixelSize: Math.round(11 * card.u)
            }
            Row {
              id: stats
              anchors { right: parent.right; verticalCenter: name.verticalCenter }
              spacing: 5 * card.u
              visible: !!row.change
              Text {
                visible: !!row.change && row.change.add > 0
                text: "+" + (row.change ? row.change.add : 0)
                color: Theme.green
                font.family: Theme.fontFamily; font.pixelSize: Math.round(11 * card.u)
              }
              Text {
                visible: !!row.change && row.change.remove > 0
                text: "−" + (row.change ? row.change.remove : 0)
                color: Theme.red
                font.family: Theme.fontFamily; font.pixelSize: Math.round(11 * card.u)
              }
              Text {
                visible: !!row.change && row.change.kind === "D"
                text: "deleted"
                color: Theme.red
                font.family: Theme.fontFamily; font.pixelSize: Math.round(11 * card.u)
              }
            }
          }
          Text {
            id: why
            anchors { top: line.bottom; topMargin: 3 * card.u; left: parent.left; leftMargin: dot.width + 8 * card.u; right: parent.right }
            visible: !!row.file.why
            text: String(row.file.why || "").replace(/^\w+ [0-9a-f]+-[0-9a-f]+:\s*/, "")
            wrapMode: Text.Wrap
            maximumLineCount: card.expanded ? 12 : 3
            elide: Text.ElideRight
            color: Theme.fg_secondary
            font.family: Theme.fontFamily; font.pixelSize: Math.round(11.5 * card.u)
            lineHeight: 1.2
          }
          TapHandler { enabled: !row.label; onTapped: card.fileTapped(row.path) }
          HoverHandler { id: hover; cursorShape: row.label ? Qt.ArrowCursor : Qt.PointingHandCursor }
          ToolTipText { visible: hover.hovered && !row.label; text: row.path }
        }
      }
    }
    Rectangle { width: parent.width; height: 1; color: Theme.hairlineSoft; visible: (node.after || []).length > 0 }
    Text {
      width: parent.width
      visible: (node.after || []).length > 0
      text: "then, already there  " + (node.after || []).join("  →  ")
      wrapMode: Text.Wrap
      maximumLineCount: card.expanded ? 20 : 2
      elide: Text.ElideRight
      color: Theme.fg_muted
      font.family: Theme.fontFamily; font.pixelSize: Math.round(11 * card.u)
      lineHeight: 1.15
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
