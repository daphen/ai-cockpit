import QtQuick
import Quickshell
import "."
ShellRoot {
  id: test
  property int phase: 0
  property real was: 0
  FloatingWindow {
    visible: true; width: 400; height: 40
    Shimmer { id: sh; width: 300; active: true; base: "grey"; peak: "white"
      content: Text { text: "Ran 12 commands"; color: tint } }
  }
  function check(value, message) { if (!value) throw new Error(message) }
  function bands() { var out = []; for (var g of sh.children) for (var c of g.children) if (c.clip) out.push(c); return out }
  Timer {
    interval: 150; repeat: true; running: true
    onTriggered: {
      var p = test.phase++
      if (p === 0) test.was = sh.sweep
      else if (p === 1) {
        check(bands().length === 6 && bands().every(b => b.visible && b.children[0].item && Qt.colorEqual(b.children[0].item.color, "white")), "the bright band is missing while active")
        check(sh.sweep > test.was, "the band does not move: " + test.was + " -> " + sh.sweep)
        sh.active = false
      } else if (p === 2) {
        check(bands()[0].parent.visible && bands()[0].parent.opacity < 0.99, "the band should fade out, not pop off")
      } else if (p === 4) {
        check(!bands()[0].parent.visible, "the band stayed after the tool finished")
        console.log("PASS: a bright band sweeps across while active and disappears when done")
        Qt.quit()
      }
    }
  }
}
