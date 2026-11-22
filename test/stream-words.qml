import QtQuick
import Quickshell
import "."
ShellRoot {
  id: test
  property int phase: 0
  property int sent: 0
  property bool failed: false
  property var seen: []
  readonly property string source: "Here is **a bold phrase that spans words** and then `some inline code` and a plain tail of ordinary words to finish."
  readonly property string rendered: "Here is a bold phrase that spans words and then some inline code and a plain tail of ordinary words to finish."
  AgentdState {
    id: active
    selectedSession: rail.selectedRaw
    function send(message) { return true }
  }
  FloatingWindow { visible: true; width: 600; height: 700
    Rail { id: rail; anchors.fill: parent; agentd: active; scopeMode: "personal"; instanceName: "words-test"; focused: true }
  }
  function broadcast(message) { active.onLine(JSON.stringify(message), 0) }
  function fail(message) { if (!failed) console.log("FAIL: " + message); failed = true; Qt.exit(1) }
  function prose(item) {
    if (!item || item.visible === false) return ""
    if (typeof item.getText === "function" && item.length > 0) {
      var t = item.getText(0, item.length)
      if (t.indexOf("Here") === 0) return t
    }
    for (var child of item.children || []) { var r = prose(child); if (r) return r }
    return ""
  }
  Timer {
    id: setup; interval: 150; repeat: true; running: true
    onTriggered: {
      if (test.phase === 0) test.broadcast({type:"roster",sessions:[{id:"ticket-a",name:"ticket-a",cwd:"/tmp",status:"streaming"}]})
      else if (test.phase === 1) test.broadcast({type:"response",command:"get_entries",session:"ticket-a",data:{entries:[]}})
      else if (test.phase === 2) { setup.stop(); burst.start(); sample.start() }
      test.phase++
    }
  }
  Timer {
    id: burst; interval: 30; repeat: true
    onTriggered: {
      var chunk = test.source.slice(test.sent, test.sent + 3)
      test.broadcast({type:"message_update",session:"ticket-a",assistantMessageEvent:{type:"text_delta",delta:chunk}})
      test.sent += 3
      if (test.sent < test.source.length) return
      burst.stop()
      test.broadcast({type:"message_end",session:"ticket-a",message:{role:"assistant",content:[{type:"text",text:test.source}]}})
      after.start()
    }
  }
  Timer {
    id: sample; interval: 4; repeat: true
    onTriggered: {
      var r = test.prose(rail).trim()
      if (!r.length || test.seen[test.seen.length - 1] === r) return
      test.seen.push(r)
      if (/[*`]/.test(r)) test.fail("raw markdown marker on screen mid-stream: " + JSON.stringify(r))
      else if (test.rendered.indexOf(r) !== 0) test.fail("on-screen text is not a prefix of the final text: " + JSON.stringify(r))
      else if (r.length < test.rendered.length && test.rendered[r.length] !== " ") test.fail("reveal stopped mid-word: " + JSON.stringify(r))
    }
  }
  Timer {
    id: after; interval: 2500
    onTriggered: {
      sample.stop()
      if (test.failed) return
      if (test.seen[test.seen.length - 1] !== test.rendered) test.fail("final text incomplete: " + JSON.stringify(test.seen[test.seen.length - 1]))
      else if (test.seen.length < 5) test.fail("text did not reveal progressively: " + test.seen.length + " states")
      else { console.log("PASS: streamed prose revealed whole words with balanced markdown in " + test.seen.length + " steps"); Qt.quit() }
    }
  }
}
