import QtQuick
import Quickshell
import Quickshell.Io
import QtTest
import "."
ShellRoot {
  id: test
  readonly property string repo: Quickshell.env("HOME") + "/repo"
  property int phase: 0
  property bool failed: false
  property point expect
  property size layout
  TestEvent { id: input }
  property real held
  function fail(message) { failed = true; throw new Error(message) }
  QtObject {
    id: fake
    property int feedGen: 0
    property var feeds: ({ worker: [] })
    property var sessions: [{ id: "worker", name: "worker", plan: "demo" }, { id: "other", name: "other", plan: "EVERY-1", status: "streaming" }, { id: "boss", name: "boss" }]
    signal sessionSettled(string sid)
    function _isCodeEdit(path) { return !/\.progress\.json$/.test(path) }
    function isBusy(sid) { return true }
  }
  FileView { id: doc; path: test.repo + "/.plans/demo.md"; printErrors: false }
  FileView { id: progress; path: test.repo + "/.plans/demo.progress.json"; printErrors: false }
  function writeProgress(statuses) {
    progress.setText(JSON.stringify({ phase: "implementing", flow: [
      { step: "Fetch unread counts", status: statuses[0], files: ["src/fetch.ts"] },
      { step: "Show a badge", status: statuses[1], files: ["src/badge.tsx", "src/style.css"] }],
      planned: [{ file: "src/fetch.ts", status: statuses[0] === "done" ? "done" : "pending" },
                { file: "src/badge.tsx", status: "pending" }, { file: "src/style.css", status: "pending" }] }))
  }
  FloatingWindow { visible: true; implicitWidth: 1200; implicitHeight: 800
    PlanMap { id: map; anchors.fill: parent; agentd: fake; sid: "worker"; cwd: test.repo; plan: test.phase > 0 ? "demo" : ""; focus: true }
  }
  property var firstSeen: null
  Timer { interval: 16; repeat: true; running: !test.failed && test.phase < 4
    onTriggered: {
      var it = map.activeIndex >= 0 ? map.nodeItem(map.activeIndex) : null, o = 1
      for (var p = it; p && p !== map; p = p.parent) o *= p.opacity
      if (!it || o < 0.01) return
      var c = it.mapToItem(map, it.width / 2, 0)
      if (!test.firstSeen) {
        test.firstSeen = c
        if (Math.abs(c.x - map.width / 2) > 8) test.fail("a new map should first appear already centered on the working step, not at " + c.x)
      } else if (Math.abs(c.x - test.firstSeen.x) + Math.abs(c.y - test.firstSeen.y) > 4) test.fail("a new map slid after it appeared: " + JSON.stringify(test.firstSeen) + " -> " + JSON.stringify(c))
    }
  }
  Timer { interval: 300; repeat: true; running: !test.failed
    onTriggered: {
      if (test.phase === 0) {
        if (!map.empty || map.mapped.map(s => s.name).join() !== "other") test.fail("an empty map should offer the sessions that have one: " + map.mapped.map(s => s.name))
        doc.setText("# demo — Unread badges\n\n## The shape\n\nToday nobody sees unread messages. Instead each channel shows a count.\n\n## The flow\n\n"
          + "1. The client connects.\n1. **◆ Fetch unread counts**\n   - ask the server once\n   _(files: fetch.ts)_\n1. **◆ Show a badge**\n   - next to the channel name\n   _(files: badge.tsx)_\n\n## Surface area\n")
        test.writeProgress(["active", "pending"])
      } else if (test.phase === 3) {
        var names = map.nodes.map(n => n.kind + ":" + n.title + ":" + n.status).join(" | ")
        if (names !== "step:Fetch unread counts:active | step:Show a badge:pending")
          test.fail("the plan's flow did not become nodes: " + names)
        if (map.nodes[0].before.join() !== "The client connects") test.fail("existing steps should fold into the next step: " + JSON.stringify(map.nodes[0].before))
        if (map.nodes[1].files.map(f => f.path).join() !== "src/badge.tsx,src/style.css")
          test.fail("a step's files should come from progress.json: " + JSON.stringify(map.nodes[1].files))
        if (map.doc.goal !== "Each channel shows a count.") test.fail("the header should show the goal, not today's background: " + map.doc.goal)
        if (map.nodes.map(n => n.number).join() !== "1,2") test.fail("planned steps should be numbered in reading order")
        fake.feeds = { worker: [{ kind: "turn", items: [{ kind: "edit", path: test.repo + "/src/fetch.ts" }] }, { kind: "edit", path: "src/surprise.ts" }] }
        fake.feedGen++
      } else if (test.phase === 4) {
        if (map.nodes[0].files[0].status !== "touched") test.fail("an edited planned file should light up on its step")
        var outside = map.nodes[map.nodes.length - 1]
        if (!map.hasOutside || map.nodeItem(map.nodes.length - 1) === map.nodeItem(map.gridCount - 1)) test.fail("outside-the-plan files should sit apart from the flow")
        if (outside.kind !== "outside" || outside.files[0].path !== "src/surprise.ts") test.fail("an unplanned edit should land outside the plan: " + JSON.stringify(outside))
        test.writeProgress(["done", "active"])
      } else if (test.phase === 7) {
        if (map.nodes[0].status !== "done" || map.nodes[1].status !== "active") test.fail("progress changes should update the map live: " + map.nodes.map(n => n.status).join())
        if (map.activeIndex !== 1 || map.cursor !== 1) test.fail("following should move the cursor to the working step")
        var y0 = map.camY, shown0 = map.nodeItem(1).mapToItem(map, 0, 0).y
        map.wheel({ angleDelta: Qt.point(0, -40), pixelDelta: Qt.point(0, -2), modifiers: 0 }, true)
        if (Math.abs(map.camY - y0 + 48) > 0.5) test.fail("trackpad scroll should follow angleDelta, not the junk pixelDelta: moved " + (map.camY - y0))
        if (map.follow) test.fail("scrolling should stop the camera following")
        var shown = map.nodeItem(1).mapToItem(map, 0, 0).y
        if (Math.abs(shown - shown0) > 1) test.fail("the view should ease after a scroll, not jump: moved " + (shown - shown0) + " in the same frame")
        test.expect = Qt.point(0, shown0 - 48)
      } else if (test.phase === 9) {
        var settled = map.nodeItem(1).mapToItem(map, 0, 0).y
        if (Math.abs(settled - test.expect.y) > 0.5) test.fail("the view should settle on the scrolled position: " + settled + " vs " + test.expect.y)
        var card = map.nodeItem(1), p = card.mapToItem(map, 0, 0)
        test.expect = Qt.point(300 + (p.x - 300) * 1.5, 200 + (p.y - 200) * 1.5)
        test.layout = Qt.size(card.width, card.height)
        map.zoomAt(300, 200, 1.5)
      } else if (test.phase === 10) {
        var c = map.nodeItem(1), q = c.mapToItem(map, 0, 0)
        if (c.width !== test.layout.width || c.height !== test.layout.height)
          test.fail("zoom should scale the map like a vector drawing, never re-lay it out: " + test.layout + " became " + c.width + "x" + c.height)
        if (Math.abs(q.x - test.expect.x) > 2 || Math.abs(q.y - test.expect.y) > 2)
          test.fail("zoom should stay anchored where it happened: expected " + test.expect + " got " + q)
        test.held = map.camX
        input.keyPress(Qt.Key_MicMute, Qt.NoModifier, 0)
      } else if (test.phase === 11) {
        if (!(map.camX < test.held - 50)) test.fail("holding the Deck stick right should keep panning the map: camX " + test.held + " -> " + map.camX)
        input.keyRelease(Qt.Key_MicMute, Qt.NoModifier, 0)
        test.held = map.camX
      } else if (test.phase === 12) {
        if (Math.abs(map.camX - test.held) > 0.5) test.fail("releasing the stick should stop the pan: moved " + (map.camX - test.held))
        test.held = map.zoom
        input.keyClick(Qt.Key_F19, Qt.ShiftModifier, 0)
      } else if (test.phase === 14) {
        if (Math.abs(map.zoom - Math.min(map.maxZoom, test.held * 1.25)) > 0.01) test.fail("RT + stick up should zoom one step: " + test.held + " -> " + map.zoom)
        input.keyClick(Qt.Key_F8, Qt.NoModifier, 0)
      } else if (test.phase === 16) {
        if (map.follow || map.zoom > 1) test.fail("L3 should show the whole map: follow " + map.follow + " zoom " + map.zoom)
        input.keyClick(Qt.Key_F8, Qt.NoModifier, 0)
      } else if (test.phase === 18) {
        if (!map.follow || Math.abs(map.zoom - 1) > 0.01) test.fail("L3 again should go back to following the working step: follow " + map.follow + " zoom " + map.zoom)
      } else if (test.phase === 19) {
        console.log("PASS: a plan becomes a live node map; edits and progress land on their steps; Deck stick, RT zoom and L3 drive it")
      }
      test.phase++
    }
  }
}
