import QtQuick
import Quickshell
import "."
ShellRoot {
  id: test
  property int phase: 0
  property var columns: []
  FloatingWindow {
    visible: true; width: 200; height: 80
    RollingNumber { id: num; value: 7; font.pixelSize: 20 }
  }
  function check(value, message) { if (!value) throw new Error(message) }
  function column(place) {
    var digits = []
    for (var child of num.children) if (child.place !== undefined) digits.push(child)
    var d = digits.find(x => x.place === place)
    return d ? d.children[0] : null
  }
  Timer {
    interval: 120; repeat: true; running: true
    onTriggered: {
      var p = test.phase++
      var h = num.implicitHeight
      if (p === 0) {
        check(column(0) && Math.abs(column(0).y + 7 * h) < 0.5, "a new number rolled in instead of showing its value: y=" + (column(0) && column(0).y))
        num.value = 9
      } else if (p === 1) {
        var y = column(0).y
        check(y < -7 * h - 0.5 && y > -9 * h + 0.5, "the digit jumped instead of rolling: y=" + y)
      } else if (p === 6) {
        check(Math.abs(column(0).y + 9 * h) < 0.5, "the digit did not settle on 9")
        test.columns = [num.width]
        num.value = 10
      } else if (p === 7) {
        check(column(0).y > -9 * h + 0.5 && column(0).y < -0.5, "the units digit did not roll from 9 to 0: y=" + column(0).y)
        check(num.width > test.columns[0] + 0.5 && num.width < num.implicitWidth - 0.5, "the width jumped instead of easing: " + num.width)
      } else if (p === 12) {
        check(Math.abs(num.width - num.implicitWidth) < 0.5 && Math.abs(column(0).y) < 0.5 && Math.abs(column(1).y + h) < 0.5, "10 did not settle")
        console.log("PASS: digits show without rolling on creation, roll on change, and the width eases when a digit is added")
        Qt.quit()
      }
    }
  }
}
