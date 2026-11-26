import QtQuick
import Quickshell
import Quickshell.Io
import "."
ShellRoot {
  id: test
  readonly property string repo: Quickshell.env("HOME") + "/repo"
  property int phase: 0
  property bool failed: false
  property real firstY: 0
  property real camAt: 0
  function fail(message) { failed = true; throw new Error(message) }
  QtObject {
    id: fake
    property int feedGen: 0
    property var feeds: ({ alpha: [], beta: [] })
    property var sessions: [{ id: "boss", name: "boss" }, { id: "alpha", name: "alpha", plan: "alpha", cwd: test.repo },
                            { id: "beta", name: "beta", plan: "beta", cwd: test.repo }, { id: "idle", name: "idle", cwd: test.repo }]
    signal sessionSettled(string sid)
    function _isCodeEdit(path) { return true }
    function isBusy(sid) { return false }
  }
  FileView { id: alpha; path: test.repo + "/.plans/alpha.progress.json"; printErrors: false }
  FileView { id: beta; path: test.repo + "/.plans/beta.progress.json"; printErrors: false }
  function plan(view, title, steps) {
    view.setText(JSON.stringify({ title: title, goal: "g", flow: steps.map((s, i) => ({ step: s, status: i ? "pending" : "active", files: ["src/" + s + ".ts"] })) }))
  }
  function titles() { return map.nodes.map(n => n.title).join(",") }
  FloatingWindow { visible: true; implicitWidth: 1200; implicitHeight: 800
    Rectangle { id: frame; anchors.fill: parent; color: "black"
      PlanMap { id: map; anchors.fill: parent; agentd: fake; sid: "boss"; orchestrator: true; focus: true }
    }
  }
  Timer { interval: 300; repeat: true; running: !test.failed
    onTriggered: {
      if (test.phase === 0) { test.plan(alpha, "Alpha", ["a1", "a2"]); test.plan(beta, "Beta", ["b1", "b2", "b3"]) }
      else if (test.phase === 4) {
        if (test.titles() !== "a1,a2") test.fail("orchestrator map should open on the first session's steps, got " + test.titles())
        test.firstY = map.nodeItem(0).mapToItem(map, 0, 0).y
        map.moveCursor(1); map.moveCursor(1)
      } else if (test.phase === 5) {
        if (test.titles() !== "b1,b2,b3") test.fail("stepping past the last node should move into the next session's map, got " + test.titles())
        var y = map.nodeItem(0).mapToItem(map, 0, 0).y
        if (!(y > test.firstY + 100)) test.fail("the second session's map should sit below the first: " + test.firstY + " vs " + y)
        map.moveCursor(-1)
      } else if (test.phase === 6) {
        if (test.titles() !== "a1,a2" || map.cursor !== 1) test.fail("stepping back should return to the first session's last node: " + test.titles() + " @" + map.cursor)
        map.zoomAt(300, 300, 1.5)
        test.camAt = map.camX
        map.visible = false
        fake.feeds = { alpha: [{ kind: "edit", path: "src/extra.ts" }], beta: [] }
        fake.feedGen++
      } else if (test.phase === 7) {
        if (test.titles() !== "a1,a2") test.fail("a hidden map should not rescan the feed: " + test.titles())
        map.visible = true
        if (test.titles() !== "a1,a2,Outside the plan") test.fail("a shown map should pick up edits made while hidden: " + test.titles())
        if (map.camX !== test.camAt || map.zoom !== 1.5) test.fail("a hidden map should keep its camera: " + map.camX + " vs " + test.camAt + " zoom " + map.zoom)
        console.log("PASS: orchestrator map stacks every session's map; hidden maps keep their view and catch up when shown")
        Qt.quit()
      }
      test.phase++
    }
  }
}
