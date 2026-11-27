import QtQuick
import Quickshell
import Quickshell.Io
import "."
ShellRoot {
  id: test
  readonly property string home: Quickshell.env("HOME")
  readonly property string repo: home + "/repo"
  property int phase: 0
  property int waited: 0
  property bool failed: false
  function fail(message) { failed = true; throw new Error(message) }
  QtObject {
    id: fake
    property int feedGen: 0
    property var feeds: ({ worker: [
      { kind: "user", text: "Add unread badges" },
      { kind: "turn", items: [{ kind: "edit", path: test.repo + "/src/badge.ts" }, { kind: "text", text: "Badges done." }] },
      { kind: "user", text: "Now cache the counts" },
      { kind: "edit", path: test.repo + "/src/cache.ts" }] })
    property var sessions: [{ id: "worker", name: "worker", cwd: test.repo }]
    signal sessionSettled(string sid)
    function _isCodeEdit(path) { return true }
    function isBusy(sid) { return true }
  }
  FileView { id: reply; path: test.home + "/pi-reply"; printErrors: false }
  FileView { id: prompt; path: test.home + "/pi-prompt"; printErrors: false; watchChanges: true; onFileChanged: reload() }
  function titles() { return map ? map.nodes.map(n => n.title + ":" + n.status).join(",") : "" }
  function textItem(item, text) {
    if (item.text === text) return item
    for (var child of item.children || []) { var found = textItem(child, text); if (found) return found }
    return null
  }
  property var map: loader.item
  FloatingWindow { visible: true; implicitWidth: 1200; implicitHeight: 800
    Loader { id: loader; anchors.fill: parent; active: test.phase > 0
      sourceComponent: PlanMap { agentd: fake; sid: "worker"; cwd: test.repo; plan: ""; focus: true } }
  }
  Timer { interval: 300; repeat: true; running: !test.failed
    onTriggered: {
      if (test.phase === 0) {
        reply.setText(JSON.stringify({ tasks: [
          { title: "Old thing", goal: "g0", status: "done", blocks: [{ title: "Old block", detail: "x", status: "done", files: [] }] },
          { title: "Unread badges", goal: "Show unread counts.", status: "done", blocks: [{ title: "Counts fetched", detail: ["asks once"], status: "done", files: ["src/badge.ts", "src/ghost.ts"] }] },
          { title: "Badge cache", goal: "Keep counts between visits.", status: "active", blocks: [
            { title: "Counts cached", detail: ["builds on the fetched counts"], status: "active", files: ["src/cache.ts"] },
            { title: "Cache cleared on read", detail: [], status: "pending", files: [] }] }] }))
      } else if (test.phase === 1) {
      } else if (!map || map.tasks.length < 3) {
        if (++test.waited > 40) test.fail("the drafted task map never arrived: " + (map && map.lane ? map.lane.taskError : "no map"))
        return
      } else if (test.phase === 2) {
        var asked = prompt.text()
        if (asked.indexOf("user: Add unread badges") < 0 || asked.indexOf("edited: src/badge.ts") < 0 || asked.indexOf("agent: Badges done.") < 0)
          test.fail("the draft prompt should carry asks, repo-relative edits and replies: " + asked.slice(-300))
        if (test.titles() !== "Counts cached:active,Cache cleared on read:pending") test.fail("the map should open on the latest task's blocks: " + test.titles())
        if (!test.textItem(map, "Badge cache  ·  working") || !test.textItem(map, "drafted from the session")) test.fail("task chips and the draft note should render")
        map.switchTask(-1)
      } else if (test.phase === 3) {
        if (test.titles() !== "Counts fetched:done") test.fail("switching back should show the previous task: " + test.titles())
        var files = map.nodes[0].files.map(f => f.path).join()
        if (files !== "src/badge.ts") test.fail("files the session never edited should be dropped: " + files)
        map.switchTask(1)
        prompt.setText("")
        fake.sessionSettled("worker")
      } else if (test.phase === 7) {
        if (test.titles() !== "Counts cached:active,Cache cleared on read:pending") test.fail("switching forward should return to the latest task: " + test.titles())
        if (prompt.text() !== "") test.fail("an unchanged session should not be re-drafted")
        console.log("PASS: planless sessions map their last three tasks from the conversation, switchable at the top")
        Qt.quit()
      }
      test.phase++
    }
  }
}
