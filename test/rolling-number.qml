import QtQuick
import Quickshell
import "."
ShellRoot {
  id: test
  property int phase: 0
  property real w1: 0
  FloatingWindow {
    visible: true; width: 200; height: 80
    RollingNumber { id: num; value: 7; font.pixelSize: 20 }
  }
  function check(value, message) { if (!value) throw new Error(message) }
  function strip(place) {
    for (var child of num.children) if (child.place === place) return child.children[0]
    return null
  }
  // Strip offset in cells; at rest a digit d sits at cell d + 10.
  function cell(place) { return -strip(place).y / num.implicitHeight }
  function between(v, a, b) { return v > Math.min(a, b) + 0.02 && v < Math.max(a, b) - 0.02 }
  function softEdge(place) {
    for (var t of strip(place).children) if (t.opacity > 0.05 && t.opacity < 0.95) return true
    return false
  }
  Timer {
    interval: 120; repeat: true; running: true
    onTriggered: {
      var p = test.phase++
      if (p === 0) {
        check(Math.abs(cell(0) - 17) < 0.02, "a new number rolled in instead of showing its value: " + cell(0))
        num.value = 9
      } else if (p === 1) {
        check(between(cell(0), 17, 19), "7 to 9 did not roll forward: " + cell(0))
        check(softEdge(0), "digits do not fade toward the edges mid-roll")
      } else if (p === 6) {
        check(Math.abs(cell(0) - 19) < 0.02, "the digit did not settle on 9: " + cell(0))
        test.w1 = num.width
        num.value = 10
      } else if (p === 7) {
        check(between(cell(0), 19, 20), "9 to 10 should roll the units forward to 0, not back through 8..1: " + cell(0))
        check(between(cell(1), 10, 11), "the new tens digit should roll in from 0: " + cell(1))
        check(between(num.width, test.w1, num.implicitWidth), "the width jumped instead of easing: " + num.width)
      } else if (p === 12) {
        check(Math.abs(cell(0) - 10) < 0.02 && Math.abs(cell(1) - 11) < 0.02 && Math.abs(num.width - num.implicitWidth) < 0.5, "10 did not settle: " + cell(0) + " " + cell(1))
        num.value = 9
      } else if (p === 13) {
        check(between(cell(0), 10, 9), "10 to 9 should roll the units back: " + cell(0))
        check(between(cell(1), 11, 10), "the leaving tens digit should roll to 0: " + cell(1))
      } else if (p === 18) {
        check(Math.abs(cell(0) - 19) < 0.02 && Math.abs(num.width - test.w1) < 0.5, "9 did not settle back to one digit")
        console.log("PASS: digits roll the way the count moved, new digits roll in, edges fade mid-roll, the width eases")
        Qt.quit()
      }
    }
  }
}
