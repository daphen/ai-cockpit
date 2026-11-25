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
  readonly property real pad: 16 * u
  readonly property bool light: Theme.mode === "light"
  readonly property color muted: light ? Qt.rgba(Theme.fg_muted.r * 0.4 + Theme.fg_secondary.r * 0.6, Theme.fg_muted.g * 0.4 + Theme.fg_secondary.g * 0.6, Theme.fg_muted.b * 0.4 + Theme.fg_secondary.b * 0.6, 1) : Theme.fg_muted
  readonly property color accent: "#C4B5FD"
  readonly property color tone: card.outside ? Theme.yellow : card.active ? accent : status === "done" ? Theme.green : muted
  readonly property string statusText: card.outside ? "Outside the plan" : card.context ? "Already there"
    : ((node.number || 0) > 0 ? "Step " + node.number + " \u00b7 " : "") + (card.active ? "working" : status === "done" ? "done" : "planned")
  readonly property var changeStyle: ({ new: { text: "new", color: Theme.green }, changed: { text: "changed", color: Theme.sky },
                                        removed: { text: "removed", color: Theme.red } })[node.change || ""] || null
  width: nodeWidth * u
  height: body.implicitHeight + pad * 2

  ContrastCard {
    anchors.fill: parent
    cardRadius: Math.round(18 * card.u)
    elevated: !card.pending
    bevelWidth: card.light ? 1 : 2
    faceTop: card.light ? "#FDFDFD" : Qt.lighter(Theme.surface0, 1.25)
    faceUpper: card.light ? "#FCFCFC" : faceTop
    faceMid: card.light ? "#F8F8F9" : Qt.lighter(Theme.surface0, 1.2)
    faceBottom: card.light ? "#F3F3F4" : faceMid
    rimTop: card.light ? "#FFFFFF" : "#2B2B2B"
    rimBottom: card.light ? "#F3F3F4" : "#222222"
    outlineColor: card.light ? Qt.alpha(Theme.fg, 0.11) : "#282828"
    shadowColor: card.light ? Qt.rgba(0.12, 0.15, 0.18, 0.07) : "#101010"
    opacity: card.pending || card.context ? 0.6 : 1
  }
  LightKey {
    anchors.fill: parent
    visible: card.light
    radius: Math.round(18 * card.u)
    outline: Qt.alpha(Theme.fg, 0.16)
    opacity: card.pending || card.context ? 0.6 : 1
  }
  Rectangle {
    anchors.fill: parent
    radius: Math.round(18 * card.u)
    color: "transparent"
    border.width: Math.max(1, card.u)
    border.color: card.selected ? card.muted : card.active ? Qt.alpha(card.accent, 0.5) : Qt.alpha(Theme.fg, 0.3)
    opacity: card.selected || card.active || cardHover.hovered ? 1 : 0
    Behavior on opacity { NumberAnimation { duration: 150; easing.type: Easing.BezierSpline; easing.bezierCurve: [0.23, 1, 0.32, 1, 1, 1] } }
  }
  HoverHandler { id: cardHover }
  TapHandler { onTapped: card.tapped() }

  Column {
    id: body
    x: card.pad; y: card.pad
    width: card.width - card.pad * 2
    spacing: 10 * card.u
    opacity: card.pending || card.context ? 0.72 : 1
    Text {
      width: parent.width
      visible: (node.before || []).length > 0
      text: "Builds on " + (node.before || []).join(" \u2192 ")
      textFormat: Text.PlainText
      wrapMode: Text.Wrap
      maximumLineCount: card.expanded ? 20 : 2
      elide: Text.ElideRight
      color: card.muted
      font { family: "Inter"; pixelSize: Math.round(12 * card.u) }
      lineHeight: 1.15
    }
    Item {
      width: parent.width
      height: Math.round(22 * card.u)
      Rectangle {
        id: statusDot
        anchors.verticalCenter: parent.verticalCenter
        width: Math.round(6 * card.u); height: width; radius: width / 2
        color: card.tone
        Behavior on color { ColorAnimation { duration: 260 } }
        SequentialAnimation on opacity {
          running: card.active && card.visible
          loops: Animation.Infinite
          onRunningChanged: if (!running) statusDot.opacity = 1
          NumberAnimation { to: 0.3; duration: 900; easing.type: Easing.InOutSine }
          NumberAnimation { to: 1; duration: 900; easing.type: Easing.InOutSine }
        }
      }
      Text {
        anchors { left: parent.left; leftMargin: Math.round(15 * card.u); right: chip.left; rightMargin: 8 * card.u; verticalCenter: parent.verticalCenter }
        text: card.statusText
        textFormat: Text.PlainText
        elide: Text.ElideRight
        color: card.tone
        font { family: Theme.fontFamily; pixelSize: Math.round(13 * card.u); weight: 600 }
        Behavior on color { ColorAnimation { duration: 260 } }
      }
      Rectangle {
        id: chip
        anchors { right: parent.right; verticalCenter: parent.verticalCenter }
        visible: !!card.changeStyle && !card.outside
        width: visible ? chipLabel.implicitWidth + 16 * card.u : 0
        height: parent.height
        radius: Math.round(6 * card.u)
        color: card.changeStyle ? Qt.alpha(card.changeStyle.color, 0.10) : "transparent"
        Text {
          id: chipLabel
          anchors.centerIn: parent
          text: card.changeStyle ? card.changeStyle.text : ""
          color: card.changeStyle ? card.changeStyle.color : card.muted
          font { family: Theme.fontFamily; pixelSize: Math.round(12 * card.u) }
        }
      }
    }
    Text {
      width: parent.width
      visible: text !== "" && text !== card.statusText
      text: String(node.title || "")
      textFormat: Text.PlainText
      wrapMode: Text.Wrap
      color: Theme.fg
      font { family: Theme.fontFamily; weight: 650; pixelSize: Math.round((card.showFiles ? 16 : 21) * card.u) }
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
          text: "\u00b7 " + modelData
          textFormat: Text.PlainText
          wrapMode: Text.Wrap
          color: Theme.fg
          opacity: 0.72
          font { family: "Inter"; pixelSize: Math.round(13 * card.u) }
          lineHeight: 1.2
        }
      }
    }
    Rectangle {
      width: parent.width
      height: files.height + 16 * card.u
      visible: card.showFiles && (card.node.files || []).length > 0
      radius: Math.round(10 * card.u)
      color: Qt.alpha(Theme.fg, 0.035)
    Column {
      id: files
      x: 10 * card.u; y: 8 * card.u
      width: parent.width - 20 * card.u
      spacing: 2 * card.u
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
              color: row.real ? Theme.fg : card.muted
              font.family: Theme.fontFamily; font.pixelSize: Math.round(12 * card.u); font.italic: row.label
            }
            Text {
              anchors { left: name.right; leftMargin: 7 * card.u; right: stats.left; rightMargin: 8 * card.u; baseline: name.baseline }
              visible: !row.label && row.folder !== "" && width >= implicitWidth
              text: row.folder
              elide: Text.ElideRight
              color: card.muted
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
            color: Theme.fg
            opacity: 0.72
            textFormat: Text.PlainText
            font { family: "Inter"; pixelSize: Math.round(12 * card.u) }
            lineHeight: 1.2
          }
          Rectangle {
            z: -1
            anchors { fill: parent; leftMargin: -6 * card.u; rightMargin: -6 * card.u }
            radius: Math.round(6 * card.u)
            color: Theme.hairline
            visible: hover.hovered && !row.label
          }
          TapHandler { enabled: !row.label; onTapped: card.fileTapped(row.path) }
          HoverHandler { id: hover; cursorShape: row.label ? Qt.ArrowCursor : Qt.PointingHandCursor }
          ToolTipText { visible: hover.hovered && !row.label; text: row.path }
        }
      }
    }
    }
    Text {
      width: parent.width
      visible: (node.after || []).length > 0
      text: "Then, already there: " + (node.after || []).join(" \u2192 ")
      textFormat: Text.PlainText
      wrapMode: Text.Wrap
      maximumLineCount: card.expanded ? 20 : 2
      elide: Text.ElideRight
      color: card.muted
      font { family: "Inter"; pixelSize: Math.round(12 * card.u) }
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
