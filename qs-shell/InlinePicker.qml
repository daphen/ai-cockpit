import QtQuick
import QsLib

Rectangle {
  id: picker
  required property var entries
  required property int choice
  property string prefix: "/"
  property string rowIcon: "bolt-lightning"
  property int fontSize: 12
  signal picked(int index)
  width: Math.min(340, parent ? parent.width : 340)
  height: visible ? Math.min(entries.length * 32 + 8, 248) : 0
  color: Theme.bg_alt
  radius: Theme.radius !== undefined ? Theme.radius : 10
  border.color: Theme.hairline
  border.width: 1
  z: 12
  ListView {
    id: pickerList
    ScrollFeel { flick: pickerList }
    anchors.fill: parent; anchors.margins: 4; clip: true
    model: picker.entries
    currentIndex: Math.max(0, Math.min(picker.choice, picker.entries.length - 1))
    highlightFollowsCurrentItem: false
    interactive: contentHeight > height
    boundsBehavior: Flickable.StopAtBounds
    onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)
    delegate: Rectangle {
      id: pickerRow
      required property var modelData
      required property int index
      readonly property bool sel: index === pickerList.currentIndex
      readonly property bool isSkill: String(modelData).indexOf("skill:") === 0
      width: pickerList.width; height: 32
      radius: 9
      color: sel ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
           : pickerHover.hovered ? Theme.hover : "transparent"
      border.width: 1
      border.color: sel ? Theme.hairline : "transparent"
      Row {
        anchors.fill: parent; anchors.leftMargin: 10; anchors.rightMargin: 10; spacing: 9
        Item {
          width: 20; height: 20; anchors.verticalCenter: parent.verticalCenter
          Icon {
            anchors.centerIn: parent
            name: pickerRow.isSkill ? "puzzle-piece" : picker.rowIcon
            width: 14; height: 14
            color: pickerRow.sel ? Theme.fg : Theme.fg_muted
          }
        }
        Text {
          anchors.verticalCenter: parent.verticalCenter
          text: picker.prefix + modelData
          color: pickerRow.sel ? Theme.fg : Theme.fg_secondary
          font.family: Theme.fontFamily; font.pixelSize: picker.fontSize
          width: parent.width - 29; elide: Text.ElideMiddle
        }
      }
      HoverHandler { id: pickerHover }
      TapHandler { onTapped: picker.picked(pickerRow.index) }
    }
  }
}
