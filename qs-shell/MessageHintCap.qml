import QtQuick
import QsLib

Item {
  id: cap
  property string text: ""
  property color accentColor: Theme.accent
  property int fontSize: 10
  implicitWidth: Math.max(hintLetter.implicitWidth + 10, 20)
  implicitHeight: 20
  width: implicitWidth
  height: implicitHeight
  Rectangle {
    anchors.fill: parent
    radius: 6
    border.width: 1
    border.color: cap.accentColor
    gradient: Gradient {
      orientation: Gradient.Vertical
      GradientStop { position: 0; color: Theme.mode === "light" ? "#FFFFFF" : "#3B3B3B" }
      GradientStop { position: 1; color: Theme.mode === "light" ? "#D5D3CF" : "#202020" }
    }
    Rectangle {
      anchors.fill: parent
      anchors.margins: 2
      radius: 4
      gradient: Gradient {
        orientation: Gradient.Vertical
        GradientStop { position: 0; color: Theme.mode === "light" ? "#FBFAF8" : "#1A1A1A" }
        GradientStop { position: 1; color: Theme.mode === "light" ? "#F3F1ED" : "#090909" }
      }
    }
  }
  Text {
    id: hintLetter
    anchors.centerIn: parent
    text: cap.text.toUpperCase()
    color: Theme.mode === "light" ? "#242424" : "#FAFAFA"
    font.family: Theme.fontFamily
    font.pixelSize: cap.fontSize
    font.weight: 600
  }
}
