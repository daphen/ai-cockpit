import QtQuick
import Quickshell
import "."
ShellRoot {
  AgentdState { id: state; function send(message) { return true } }
  AgentdState { id: quiet; function send(message) { return true } }
  FloatingWindow {
    visible: true; implicitWidth: 900; implicitHeight: 700
    ActivityStream { id: page; anchors.fill: parent; agentd: state; sessions: state.sessions }
  }
  FloatingWindow {
    visible: true; implicitWidth: 900; implicitHeight: 700
    ActivityStream { id: quietPage; anchors.fill: parent; agentd: quiet; sessions: quiet.sessions }
  }
  function at(daysBack, h, m) { var d = new Date(); d.setHours(0, 0, 0, 0); d.setDate(d.getDate() - daysBack); return d.getTime() + (h * 60 + m) * 60000 }
  function ask(i, t) { return [{ key: "p" + i, sid: "s", at: t, kind: "prompt", from: "you", text: "Ask " + i },
                               { key: "o" + i, sid: "s", at: t + 60000, kind: "summary", text: "Did " + i }] }
  function heads(p) { return p.rows.filter(r => r.kind === "day" || r.kind === "fold").map(r => r.kind).join() }
  Timer {
    interval: 300; running: true
    onTriggered: {
      state._noteActivity([].concat(ask(1, at(5, 12, 0)), ask(2, at(1, 23, 50)), ask(3, at(0, 0, 0))))
      var cards = page.rows.filter(r => r.kind === "card").length
      if (heads(page) !== "fold,day,day" || cards !== 2) {
        console.log("Error: work running past midnight collapsed into folded days: " + heads(page) + ", " + cards + " cards shown"); Qt.exit(1); return
      }
      quiet._noteActivity([].concat(ask(1, at(5, 12, 0)), ask(2, at(1, 23, 50))))
      if (heads(quietPage) !== "fold,fold") {
        console.log("Error: a past day stays open before today has any work: " + heads(quietPage)); Qt.exit(1); return
      }
      console.log("PASS: work past midnight stays open once today has work; with none yet, past days fold")
      Qt.quit()
    }
  }
}
